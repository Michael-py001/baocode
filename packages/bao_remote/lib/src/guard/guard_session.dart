// One session owned by the guard. It holds an AgentEngine in the guard's own
// process (not a GUI isolate), so the engine survives the GUI, and it rebuilds
// the engine with `resume` if a turn fails — then nudges the model with a
// continue message instead of replaying the whole user prompt.
import 'dart:async';

import 'package:bao_agent/bao_agent.dart'
    show AgentEngine, ApiConfig, EngineOptions, ModelClient;

import 'guard_protocol.dart';
import 'guard_registry.dart';

/// The nudge sent to a rebuilt engine: carry on from the transcript rather
/// than replaying the user's last prompt.
const _continuePrompt =
    'The usage limit has reset. Continue where you left off.';

/// How long a `can_use_tool` request waits for the host before the guard
/// denies it itself, so a detached turn cannot hang forever.
const _permissionWait = Duration(minutes: 2);

/// Stop rebuilding after this many failures (e.g. no API key): an engine that
/// dies on start every time must not spin forever.
const _maxRebuilds = 5;

class GuardSession {
  GuardSession({
    required this.options,
    required this.send,
    required this.registry,
    required this.log,
    this.clientFactory,
  }) : sessionId = options.sessionId ?? options.resume ?? '' {
    _open();
  }

  /// Lets tests observe the ApiConfig the engine builds (production uses the
  /// real AnthropicClient).
  final ModelClient Function(ApiConfig config)? clientFactory;

  final EngineOptions options;

  /// The latest launch options. Replaced by [refreshOptions] when the GUI
  /// reopens the session with a fresh proxy endpoint; rebuilds and the
  /// persisted record use this, so a dead port never comes back after a
  /// failed turn rebuilds the engine.
  late EngineOptions _currentOptions = options;

  /// Where this session's engine output goes. Mutable so a reconnected GUI
  /// can reattach without rebuilding the engine.
  void Function(Map<String, Object?> message) send;
  final GuardRegistry registry;
  final void Function(String message) log;
  final String sessionId;

  AgentEngine? _engine;
  int _rebuilds = 0;
  bool _closed = false;
  bool _rebuilding = false;

  /// Whether [_currentOptions] has been used by an engine yet: the first
  /// engine opens on it as it came, every later one resumes from it.
  bool _resumed = false;

  /// Control requests the engine asked the host to answer, by request id.
  final _pendingRequests = <String, _PendingRequest>{};

  void _open({bool continueTurn = false}) {
    final engine = AgentEngine(
      _resumed ? _resumeOptions() : _currentOptions,
      send: _onEngineMessage,
      clientFactory: clientFactory,
    );
    _resumed = true;
    _engine = engine;
    unawaited(
      engine.done.then((_) {
        if (_closed || _rebuilding || !identical(_engine, engine)) return;
        // The engine ended while the session is still meant to be alive: a
        // turn failed. Rebuild with resume and nudge it to carry on.
        log('session $sessionId engine ended unexpectedly; rebuilding');
        unawaited(rebuild());
      }),
    );
    if (continueTurn) {
      // A fresh engine after a failed turn: resume from the last complete
      // message and ask the model to carry on, without replaying the prompt.
      engine.receive({
        'type': 'user',
        'message': {'role': 'user', 'content': _continuePrompt},
      });
    }
    unawaited(
      registry.put(
        GuardSessionRecord(
          id: sessionId,
          options: _currentOptions.toJson(),
          status: GuardSessionStatus.running,
          lastBeat: DateTime.now().toUtc(),
          interrupted: _rebuilds > 0,
        ),
      ),
    );
  }

  EngineOptions _resumeOptions() {
    // Resume the same conversation; the transcript is already on disk and
    // SessionStore repairs dangling tool calls on load.
    final base = _currentOptions;
    return EngineOptions(
      cwd: base.cwd,
      resume: sessionId,
      sessionId: sessionId,
      model: base.model,
      permissionMode: base.permissionMode,
      effort: base.effort,
      thinkingDisplay: base.thinkingDisplay,
      autocompact: base.autocompact,
      persist: base.persist,
      directories: base.directories,
      flagSettings: base.flagSettings,
      sdkServers: base.sdkServers,
      appendSystemPrompt: base.appendSystemPrompt,
      promptSuggestions: base.promptSuggestions,
      environment: base.environment,
      rootCertificates: base.rootCertificates,
      configDir: base.configDir,
      productName: base.productName,
      systemPrompt: base.systemPrompt,
      coreSystemPrompt: base.coreSystemPrompt,
      tools: base.tools,
      maxTurns: base.maxTurns,
      strictMcpConfig: base.strictMcpConfig,
      slashCommands: base.slashCommands,
      canAsk: base.canAsk,
    );
  }

  void _onEngineMessage(Map<String, Object?> message) {
    final type = message['type'];
    if (type == 'control_request') {
      final requestId = message['request_id'];
      final request = message['request'];
      if (requestId is String && request is Map) {
        final timer = Timer(_permissionWait, () {
          if (_pendingRequests.remove(requestId) == null) return;
          // Timed out with no host attached: deny, so the turn can finish.
          _engine?.receive({
            'type': 'control_response',
            'response': {
              'subtype': 'success',
              'request_id': requestId,
              'response': {
                'behavior': 'deny',
                'message': 'No host answered the permission request in time.',
              },
            },
          });
        });
        _pendingRequests[requestId] = _PendingRequest(timer, message);
      }
    }
    send({...message, 'sessionId': sessionId});
  }

  /// The app answered a control request (or timed out and denied it).
  void answerControl(String requestId, Map<String, Object?>? response) {
    final pending = _pendingRequests.remove(requestId);
    pending?.timer.cancel();
    _engine?.receive({
      'type': 'control_response',
      'response': {
        'subtype': 'success',
        'request_id': requestId,
        'response': response ?? const {'behavior': 'deny'},
      },
    });
  }

  /// Replays requests the app has not answered yet after it reconnects, so a
  /// permission question asked while detached is not silently lost.
  void replayPending() {
    for (final entry in _pendingRequests.entries) {
      send({...entry.value.message, 'sessionId': sessionId});
    }
  }

  /// The GUI reconnected: route this session's engine output to the new
  /// connection and replay permission questions asked while it was away.
  /// Returns true when a live engine was reattached, false when the caller
  /// must create a fresh session (no engine, or closed).
  bool reattach(void Function(Map<String, Object?> message) newSend) {
    final engine = _engine;
    if (_closed || engine == null) return false;
    send = newSend;
    replayPending();
    // A GUI that arrives while a turn runs has no way of knowing: the
    // engine's next message may be half a minute away, and until then the
    // stop button and the thread list show nothing happening.
    if (engine.busy) {
      send({
        'type': 'system',
        'subtype': 'session_state_changed',
        'state': 'running',
        'sessionId': sessionId,
      });
    }
    return true;
  }

  /// The GUI reopened this session with fresh launch options. The env of a
  /// GUI run (ANTHROPIC_BASE_URL and its token) may be stale after a
  /// restart, though the proxy now takes the same port and token it had.
  ///
  /// The settings are laid over the live engine and its cached client
  /// dropped, so the next request resolves the current proxy, and a turn
  /// already running keeps running. Only an endpoint that really changed
  /// costs the turn: a turn waiting on a port nothing answers on would
  /// never finish, so the engine is reopened on the new one.
  Future<void> refreshOptions(EngineOptions fresh) async {
    final engine = _engine;
    if (_closed || engine == null) {
      log(
        'session $sessionId refresh skipped: '
        '${_closed ? 'closed' : 'no engine'}',
      );
      return;
    }
    _currentOptions = fresh;
    final env = fresh.flagSettings['env'];
    if (env is! Map) {
      log('session $sessionId refresh: no env in the new options');
      return;
    }
    final before = engine.session.apiConfig().baseUrl;
    final after = '${env['ANTHROPIC_BASE_URL'] ?? ''}';
    engine.session.settings.applyFlag({'env': env});
    engine.session.reloadSettings();
    engine.session.resetClient();
    log('session $sessionId refreshed to $after (was $before)');
    if (after.isNotEmpty && after != before) {
      // A turn waiting on the old endpoint will never hear back from it.
      await reopen();
      log('session $sessionId reopened for the new endpoint');
    }
  }

  /// The base URL the live engine would use on its next request. Exposed for
  /// tests of [refreshOptions] (and useful in diagnostics).
  String? get currentBaseUrl => _engine?.session.apiConfig().baseUrl;

  /// Feeds a stream-json message from the app to the engine.
  void receive(Map<String, Object?> message) => _engine?.receive(message);

  /// Rebuilds the engine after a failed turn. Called by the daemon when the
  /// engine ends unexpectedly while a turn was in flight.
  Future<void> rebuild() => _restart(continueTurn: true);

  /// Closes the engine and opens one over the same transcript, re-reading
  /// the settings in [_currentOptions] (a fresh proxy endpoint). The turn
  /// in flight is dropped with the old engine; no nudge is sent, so a
  /// conversation resumed after a GUI restart carries on from the user's
  /// own next message.
  Future<void> reopen() => _restart(continueTurn: false);

  Future<void> _restart({required bool continueTurn}) async {
    if (_closed) return;
    // Only a failed turn spends the budget: a GUI restart reopening the
    // session is not a failure, however many times it happens.
    if (continueTurn && _rebuilds >= _maxRebuilds) {
      log('session $sessionId gave up after $_maxRebuilds rebuilds');
      await registry.update(
        sessionId,
        status: GuardSessionStatus.interrupted,
        interrupted: true,
      );
      return;
    }
    _rebuilding = true;
    final old = _engine;
    _engine = null;
    if (continueTurn) _rebuilds++;
    for (final pending in _pendingRequests.values) {
      pending.timer.cancel();
    }
    _pendingRequests.clear();
    if (old != null) await old.close().catchError((Object _) {});
    _rebuilding = false;
    _open(continueTurn: continueTurn);
    // What was running was dropped with the old engine, and the new one is
    // idle until the user (or the nudge) gives it something: said at once,
    // so a GUI that reopened the session does not wait on its next message
    // to find the turn gone.
    send({
      'type': 'system',
      'subtype': 'session_state_changed',
      'state': 'idle',
      'sessionId': sessionId,
    });
    log(
      'session $sessionId ${continueTurn ? 'rebuilt' : 'reopened'} '
      '(attempt $_rebuilds)',
    );
  }

  /// Ends the session for good.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final pending in _pendingRequests.values) {
      pending.timer.cancel();
    }
    _pendingRequests.clear();
    await _engine?.close().catchError((Object _) {});
    _engine = null;
    await registry.update(sessionId, status: GuardSessionStatus.closed);
  }
}

class _PendingRequest {
  const _PendingRequest(this.timer, this.message);

  final Timer timer;
  final Map<String, Object?> message;
}
