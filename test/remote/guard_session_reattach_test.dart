import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/guard.dart'
    show GuardListener, GuardProtocol, GuardSessionStatus;
import 'package:bao_remote/protocol.dart'
    show ChannelLink, ResumableChannel, RpcPeer;
import 'package:flutter_test/flutter_test.dart';

/// A reconnecting GUI reuses the live engine instead of rebuilding it: the
/// daemon answers session/open with reused:true and the engine does not emit
/// a fresh system/init (which a rebuilt engine would). Needs the compiled
/// guard beside the spawn service.
void main() {
  test(
    'reopening a live session reattaches without rebuilding the engine',
    () async {
      final exe = File(
        '${Directory.current.path}/windows/spawn_shim/baocode-guard.exe',
      );
      if (!Platform.isWindows || !exe.existsSync()) {
        // ignore: avoid_print
        print('skip: no compiled baocode-guard.exe');
        return;
      }

      final dir = Directory.systemTemp.createTempSync('guard-reattach-');
      final guard = await Process.start(exe.path, ['--data', dir.path]);
      addTearDown(() {
        guard.kill();
        try {
          dir.deleteSync(recursive: true);
        } on FileSystemException {
          // Gone already.
        }
      });
      await Future<void>.delayed(const Duration(seconds: 2));

      // Each link gets its OWN ResumableChannel + RpcPeer, just like a real
      // GUI restart: the new process knows nothing about the old channel's
      // counters. The guard must resync (resetOnFreshPeer) instead of ending
      // with a handshake mismatch.
      Future<(Socket, ResumableChannel, RpcPeer)> link() async {
        final address = await GuardListener.readAddress(dir.path);
        expect(address, isNotNull);
        final socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          address!.port,
        );
        socket.add(utf8.encode('${address.token}\n'));
        await Future<void>.delayed(const Duration(milliseconds: 200));
        // A fast heartbeat makes the client ACK the guard's reply before the
        // simulated crash, advancing the guard's _acked past zero — the exact
        // state that made a fresh H0 client end in mismatch before the fix.
        final channel = ResumableChannel(
          heartbeat: const Duration(milliseconds: 100),
          resetOnFreshPeer: true,
        );
        final peer = RpcPeer(channel.messages, channel.send);
        unawaited(
          channel.attach(
            ChannelLink(
              input: socket,
              write: socket.add,
              close: socket.destroy,
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return (socket, channel, peer);
      }

      Future<Map<String, Object?>> openSession(RpcPeer peer, String id) => peer
          .request(GuardProtocol.sessionOpen, {
            'options': {
              'cwd': Directory.current.path,
              'sessionId': id,
              'model': 'probe',
              'persist': true,
              'canAsk': false,
            },
          })
          .then((a) => a is Map ? a.cast<String, Object?>() : const {});

      var (socket, channel, peer) = await link();
      const id = 'reattach-probe';
      final first = await openSession(peer, id);
      expect(first['reused'], false);
      // Let a heartbeat ACK flow so the guard's counters advance.
      await Future<void>.delayed(const Duration(milliseconds: 350));

      // The first open constructs a fresh engine (reused:false). The engine
      // may need credentials to emit messages, so identity is proven below
      // via the reused flag and the interrupted marker, not via init counts.

      // Simulate a GUI crash: drop the socket, no session/close.
      socket.destroy();
      channel.close();
      peer.close();
      await Future<void>.delayed(const Duration(seconds: 1));

      // A brand-new GUI: fresh channel/peer, reconnect and reopen the id.
      (socket, channel, peer) = await link();
      final second = await openSession(peer, id);
      expect(second['reused'], true);

      // Session state is still running, not interrupted: the rebuild path
      // (GuardSession.rebuild/_open with _rebuilds>0) would set interrupted.
      final listed = await peer.request(GuardProtocol.sessionList);
      final sessions =
          (listed is Map ? listed['sessions'] : null) as List? ?? [];
      final record = sessions.firstWhere(
        (s) => s is Map && s['id'] == id,
        orElse: () => <String, Object?>{},
      ) as Map;
      expect(record['status'], GuardSessionStatus.running.wireName);
      expect(record['interrupted'], false);

      // The guard survived the fresh-channel handshake (did not mismatch and
      // end cleanly, which would have removed its address file).
      expect(await GuardListener.isListening(dir.path), isTrue);

      peer.close();
      channel.close();
      socket.destroy();
    },
    timeout: const Timeout(Duration(seconds: 25)),
  );
}
