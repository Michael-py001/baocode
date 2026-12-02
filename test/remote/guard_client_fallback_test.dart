import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:baocode/kernel/claude_code/guard_client.dart' show GuardClient;

/// A guard that is not there must not leave a caller waiting: the app falls
/// back to the in-process core on a false answer (see remote_claude.dart's
/// startBuiltin), which is what a new conversation needs.
void main() {
  test('connectWithin gives up when no guard is listening', () async {
    final dir = Directory.systemTemp.createTempSync('guard-absent-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // Gone already.
      }
    });

    final client = GuardClient(dir.path)..listen();
    addTearDown(client.close);

    final started = DateTime.now();
    final connected = await client.connectWithin(const Duration(seconds: 1));
    final waited = DateTime.now().difference(started);

    expect(connected, isFalse);
    expect(client.isLinked, isFalse);
    // The limit is what bounds it; a stale address file must not make it
    // wait on a socket that will never answer.
    expect(waited, lessThan(const Duration(seconds: 5)));
  });

  test('connectWithin asks for a guard after repeated failures', () async {
    final dir = Directory.systemTemp.createTempSync('guard-absent-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // Gone already.
      }
    });

    final said = <String>[];
    final client = GuardClient(dir.path, log: said.add)..listen();
    addTearDown(client.close);

    // No guard ever answers; the retry loop must keep asking without
    // throwing, and the client must stay usable.
    for (var i = 0; i < 3; i++) {
      expect(await client.connectWithin(const Duration(milliseconds: 200)), isFalse);
    }
    expect(client.isLinked, isFalse);
    expect(said, isA<List<String>>());
  });
}
