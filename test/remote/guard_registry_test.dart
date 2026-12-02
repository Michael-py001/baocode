import 'dart:io';

import 'package:bao_remote/guard.dart';
import 'package:flutter_test/flutter_test.dart';

/// The guard's session table survives a restart: a killed guard leaves a
/// whole file behind, and the app reads it at launch to reopen a conversation
/// that was running.
void main() {
  late Directory dir;
  late GuardRegistry registry;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('guard-registry-');
    registry = GuardRegistry(dir.path);
  });

  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Gone already.
    }
  });

  GuardSessionRecord record(String id, GuardSessionStatus status) =>
      GuardSessionRecord(
        id: id,
        options: {'cwd': dir.path, 'model': 'test'},
        status: status,
        lastBeat: DateTime.utc(2026, 11, 27),
      );

  test('round-trips through disk', () async {
    await registry.put(record('abc', GuardSessionStatus.running));
    final fresh = GuardRegistry(dir.path);
    await fresh.load();
    expect(fresh['abc']?.status, GuardSessionStatus.running);
    expect(fresh['abc']?.options['model'], 'test');
    expect(fresh['abc']?.lastBeat, DateTime.utc(2026, 11, 27));
  });

  test('updates status and interrupted flag', () async {
    await registry.put(record('abc', GuardSessionStatus.running));
    await registry.update(
      'abc',
      status: GuardSessionStatus.interrupted,
      interrupted: true,
    );
    final fresh = GuardRegistry(dir.path);
    await fresh.load();
    expect(fresh['abc']?.status, GuardSessionStatus.interrupted);
    expect(fresh['abc']?.interrupted, isTrue);
  });

  test('removes a session', () async {
    await registry.put(record('abc', GuardSessionStatus.idle));
    await registry.put(record('def', GuardSessionStatus.idle));
    await registry.remove('abc');
    final fresh = GuardRegistry(dir.path);
    await fresh.load();
    expect(fresh.records.keys, ['def']);
  });

  test('a malformed file starts empty', () async {
    final file = File(GuardAddress.sessionsPath(dir.path));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('not json');
    final fresh = GuardRegistry(dir.path);
    expect(await fresh.load(), isEmpty);
  });

  test('a guard starting again marks what the last one left', () async {
    await registry.put(record('was-running', GuardSessionStatus.running));
    await registry.put(record('was-closed', GuardSessionStatus.closed));
    await registry.put(record('was-idle', GuardSessionStatus.idle));

    final restarted = GuardRegistry(dir.path);
    await restarted.load();
    expect(await restarted.markOrphansInterrupted(), 1);

    expect(restarted['was-running']?.status, GuardSessionStatus.interrupted);
    expect(restarted['was-running']?.interrupted, isTrue);
    // Nothing running is left to count as a live turn.
    expect(
      restarted.records.values.where(
        (r) => r.status == GuardSessionStatus.running,
      ),
      isEmpty,
    );
    // The others are left as they were.
    expect(restarted['was-closed']?.status, GuardSessionStatus.closed);
    expect(restarted['was-idle']?.status, GuardSessionStatus.idle);

    // And it is on disk, for the app reading the file at launch.
    final onDisk = GuardRegistry(dir.path);
    await onDisk.load();
    expect(onDisk['was-running']?.status, GuardSessionStatus.interrupted);
  });

  test('marking orphans twice changes nothing the second time', () async {
    await registry.put(record('abc', GuardSessionStatus.running));
    final first = GuardRegistry(dir.path);
    await first.load();
    expect(await first.markOrphansInterrupted(), 1);

    final second = GuardRegistry(dir.path);
    await second.load();
    // Already interrupted: kept, not counted again.
    expect(await second.markOrphansInterrupted(), 1);
    expect(second['abc']?.status, GuardSessionStatus.interrupted);
  });
}
