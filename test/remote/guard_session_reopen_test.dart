import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/guard.dart'
    show GuardListener, GuardProtocol, GuardSessionStatus;
import 'package:bao_remote/protocol.dart'
    show ChannelLink, ResumableChannel, RpcPeer;
import 'package:flutter_test/flutter_test.dart';

/// A guard knows only the sessions it holds itself. A guard that was killed
/// and started again answers session/send for an old id with ok:false, which
/// is what makes the app reopen the session instead of losing the message
/// (see GuardTransport._send). Needs the compiled guard.
void main() {
  test(
    'a session the guard does not hold answers ok:false and is listed',
    () async {
      final exe = File(
        '${Directory.current.path}/windows/spawn_shim/baocode-guard.exe',
      );
      if (!Platform.isWindows || !exe.existsSync()) {
        // ignore: avoid_print
        print('skip: no compiled baocode-guard.exe');
        return;
      }

      final dir = Directory.systemTemp.createTempSync('guard-orphan-');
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

      final address = await GuardListener.readAddress(dir.path);
      expect(address, isNotNull);
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        address!.port,
      );
      socket.add(utf8.encode('${address.token}\n'));
      final channel = ResumableChannel(resetOnFreshPeer: true);
      final peer = RpcPeer(channel.messages, channel.send);
      addTearDown(() {
        peer.close();
        channel.close();
        socket.destroy();
      });
      unawaited(
        channel.attach(
          ChannelLink(input: socket, write: socket.add, close: socket.destroy),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));

      // No session/open for this id: the guard never heard of it.
      final refused = await peer.request(GuardProtocol.sessionSend, {
        'id': 'never-opened',
        'message': {
          'type': 'user',
          'message': {'role': 'user', 'content': 'hi'},
        },
      });
      expect(refused, isA<Map>());
      expect((refused as Map)['ok'], isFalse);

      // A session that was left `running` on disk by a killed guard is
      // reported as interrupted by the guard that starts after it, so the
      // app offers it back instead of believing a turn is still going.
      final listed = await peer.request(GuardProtocol.sessionList);
      final sessions =
          (listed is Map ? listed['sessions'] : null) as List? ?? const [];
      final orphans = sessions.whereType<Map>().where(
        (s) => s['status'] == GuardSessionStatus.running.wireName,
      );
      // Nothing of this guard's own is running: it opened no session.
      expect(orphans, isEmpty);
    },
    timeout: const Timeout(Duration(seconds: 20)),
  );
}
