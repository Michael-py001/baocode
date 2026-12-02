// A ClaudeCodeTransport backed by a session in the resident guard instead of
// an in-process isolate. The engine runs in the guard process, so the GUI can
// die and restart without losing the turn; this transport just relays the
// stream-json messages over the guard's IPC.
import 'dart:async';

import 'package:bao_remote/guard.dart' show GuardProtocol;

import 'claude_code_transport.dart'
    show ClaudeCodeTransport, ClaudeExit, ClaudeLaunch;
import 'guard_client.dart' show GuardClient;
import 'guard_options.dart' show guardEngineOptions;

class GuardTransport implements ClaudeCodeTransport {
  GuardTransport._(this._client, this.sessionId, this._options, this.log);

  final GuardClient _client;
  final String sessionId;
  late final StreamSubscription<Map<String, Object?>> _subscription;

  final _messages = StreamController<Map<String, Object?>>.broadcast();
  final _exited = Completer<void>();

  static Future<ClaudeCodeTransport> start(
    GuardClient client,
    ClaudeLaunch launch, {
    void Function(String message)? log,
  }) async {
    final options = await guardEngineOptions(launch);
    final answer = await client.openSession(options);
    final id = '${answer['id'] ?? ''}';
    final transport = GuardTransport._(client, id, options, log ?? ((_) {}));
    transport._subscription = client.messages
        .where((message) => message['sessionId'] == id)
        .listen(
          transport._onMessage,
          onError: transport._finish,
          onDone: transport._finish,
        );
    return transport;
  }

  void _onMessage(Map<String, Object?> message) {
    if (message['type'] == GuardProtocol.controlRequest) {
      // The engine asked the host (us) for a permission decision; relay it
      // to the kernel as an ordinary control_request and let it answer via
      // write(). The guard holds the request until it sees the response.
      _messages.add({
        'type': 'control_request',
        'request_id': message['requestId'],
        'request': message['request'],
      });
      return;
    }
    _messages.add(message);
  }

  void _finish([Object? _]) {
    if (!_messages.isClosed) {
      _messages.add(ClaudeExit.message(0, '', executable: 'bao-guard'));
      _messages.close();
    }
    if (!_exited.isCompleted) _exited.complete();
  }

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  @override
  void write(Map<String, Object?> message) {
    if (message['type'] == 'control_response') {
      final response = _asMap(message['response']);
      final requestId = '${response['request_id']}';
      unawaited(
        _client.answerControl(
          sessionId,
          requestId,
          response.cast<String, Object?>(),
        ),
      );
      return;
    }
    unawaited(_send(message));
  }

  /// Sends to the guard's session, reopening it first when the guard no
  /// longer has one: a guard that was killed and started again knows nothing
  /// of the sessions the last one held, and would drop the message without a
  /// word, leaving the turn spinning.
  Future<void> _send(Map<String, Object?> message) async {
    final accepted = await _client.send(sessionId, message);
    if (accepted) return;
    log('session $sessionId is gone from the guard; reopening it');
    try {
      await _client.openSession(_options);
      await _client.send(sessionId, message);
    } on Object catch (error) {
      log('could not reopen session $sessionId: $error');
    }
  }

  final void Function(String message) log;
  final Map<String, Object?> _options;

  @override
  void close() {
    unawaited(_client.closeSession(sessionId));
    _subscription.cancel();
    _finish();
  }

  @override
  Future<void> get exited => _exited.future;
}

Map<String, Object?> _asMap(Object? value) =>
    value is Map ? value.cast<String, Object?>() : const {};
