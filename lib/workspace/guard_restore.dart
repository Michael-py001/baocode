part of 'workspace.dart';

// Guard session restore, split out of workspace.dart so an upstream sync
// only has to merge a one-line call there. GuardSessionStatus and
// GuardConnection are imported by the parent library.
extension _GuardRestore on Workspace {
  /// Reopens conversations the guard still has alive (or interrupted), so a
  /// GUI that crashed and restarted picks their streams back up instead of
  /// showing them idle.
  Future<void> _restoreGuardSessions() async {
    final client = GuardConnection.instance;
    if (client == null) return;
    await client.connect();
    final List<Map<String, Object?>> live;
    try {
      live = await client.listSessions();
    } on Object {
      // No guard listening yet: nothing to restore; it may attach later.
      return;
    }
    for (final record in live) {
      final status = GuardSessionStatus.fromWire('${record['status']}');
      if (status != GuardSessionStatus.running &&
          status != GuardSessionStatus.interrupted) {
        continue;
      }
      final id = record['id'];
      if (id is! String) continue;
      final thread = _threads.where((t) => t.record?.id == id).firstOrNull;
      if (thread == null || _disposed) continue;
      // Selecting opens the session lazily; startClaude routes the built-in
      // core to the guard, which resumes the same conversation there.
      select(thread);
    }
  }
}
