import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show EngineOptions;
import 'package:bao_remote/guard.dart' show GuardRegistry;
import 'package:bao_remote/src/guard/guard_session.dart' show GuardSession;
import 'package:flutter_test/flutter_test.dart';

/// A guard session's API client is rebuilt from fresh launch options when the
/// GUI reopens it: a provider's local proxy endpoint changes every GUI run,
/// and a resumed session must not keep calling the dead old port.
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

    session.refreshOptions(options('http://127.0.0.1:2/live'));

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

    session.refreshOptions(options('http://127.0.0.1:2/live'));
    await session.rebuild();

    expect(session.currentBaseUrl, 'http://127.0.0.1:2/live');
  });
}
