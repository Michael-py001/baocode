import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show EngineOptions;
import 'package:bao_remote/guard.dart' show GuardRegistry;
import 'package:bao_remote/src/guard/guard_session.dart' show GuardSession;
import 'package:flutter_test/flutter_test.dart';

/// A guard session follows the GUI's fresh launch options when it is
/// reopened: a provider's local proxy endpoint changes every GUI run, and a
/// resumed session must not keep calling the dead old port. A turn already
/// waiting on the old endpoint can only finish if the engine is rebuilt, so
/// a changed endpoint rebuilds it.
void main() {
  late Directory dir;
  late GuardRegistry registry;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('guard-refresh-');
    registry = GuardRegistry(dir.path);
  });

  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Gone already.
    }
  });

  EngineOptions options(String baseUrl) => EngineOptions(
    cwd: dir.path,
    sessionId: 'refresh-test',
    model: 'test',
    flagSettings: {
      'env': {
        'ANTHROPIC_BASE_URL': baseUrl,
        'ANTHROPIC_AUTH_TOKEN': 'token',
        'ANTHROPIC_MODEL': 'test',
      },
    },
  );

  test('refreshOptions points the live engine at the new base URL', () async {
    final session = GuardSession(
      options: options('http://127.0.0.1:1/dead'),
      send: (_) {},
      registry: registry,
      log: (_) {},
    );
    addTearDown(() => session.close());

    expect(session.currentBaseUrl, 'http://127.0.0.1:1/dead');

    await session.refreshOptions(options('http://127.0.0.1:2/live'));

    expect(session.currentBaseUrl, 'http://127.0.0.1:2/live');
  });

  test('a rebuild after refresh does not resurrect the old base URL', () async {
    final session = GuardSession(
      options: options('http://127.0.0.1:1/dead'),
      send: (_) {},
      registry: registry,
      log: (_) {},
    );
    addTearDown(() => session.close());

    await session.refreshOptions(options('http://127.0.0.1:2/live'));
    await session.rebuild();

    expect(session.currentBaseUrl, 'http://127.0.0.1:2/live');
  });

  test('the same endpoint is not rebuilt', () async {
    final said = <String>[];
    final session = GuardSession(
      options: options('http://127.0.0.1:1/same'),
      send: (_) {},
      registry: registry,
      log: said.add,
    );
    addTearDown(() => session.close());

    await session.refreshOptions(options('http://127.0.0.1:1/same'));

    // Nothing to rebuild for: the endpoint a live turn is using is unchanged.
    expect(said.where((line) => line.contains('rebuilt')), isEmpty);
    expect(session.currentBaseUrl, 'http://127.0.0.1:1/same');
  });

  test('reopening for a new endpoint resumes instead of rebuilding', () async {
    final said = <String>[];
    final session = GuardSession(
      options: options('http://127.0.0.1:1/dead'),
      send: (_) {},
      registry: registry,
      log: said.add,
    );
    addTearDown(() => session.close());

    await session.refreshOptions(options('http://127.0.0.1:2/live'));

    // A GUI restart is not a failed turn: the session resumes from the
    // transcript and waits for the user's next message, and no attempt of
    // the rebuild budget is spent on it.
    expect(said.where((line) => line.contains('rebuilt (attempt')), isEmpty);
    expect(session.currentBaseUrl, 'http://127.0.0.1:2/live');
  });
}
