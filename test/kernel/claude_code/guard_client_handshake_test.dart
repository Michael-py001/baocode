import 'dart:async';
import 'dart:io';

import 'package:bao_remote/guard.dart'
    show GuardAddress, GuardListener, GuardProtocol;
import 'package:bao_remote/protocol.dart'
    show ChannelLink, ResumableChannel, RpcPeer;
import 'package:bao_remote/src/guard/guard_ipc.dart' show guardAfterToken;
import 'package:flutter_test/flutter_test.dart';

import 'package:baocode/kernel/claude_code/guard_client.dart' show GuardClient;

/// The GUI's GuardClient must present the token before ResumableChannel's
/// handshake bytes. This drives the real GuardClient._dial against a
/// token-gated listener and asserts the *first line on the wire* is the token:
/// `socket.write()` goes through the string encoder's buffer while the H frame
/// uses `add()` on raw bytes, so an H-first line is exactly the refused case
/// the guard reported. Checking the raw line is deterministic; waiting for a
/// refused RPC on this fast loopback would be timing-dependent.
void main() {
  test('GuardClient presents the token before the channel handshake', () async {
    final dir = await Directory.systemTemp.createTemp('guard-handshake-');
    GuardClient? client;
    GuardListener? listener;

    addTearDown(() async {
      await client?.close();
      await listener?.socket.close();
      await listener?.deleteAddress();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    listener = await GuardListener.bind(dir.path);
    final token = listener.token;

    // The first line the server ever sees. GuardDaemon gates on exactly this
    // line (guardAfterToken) and refuses anything that is not the token.
    final firstLine = Completer<String>();
    listener.socket.listen((socket) {
      // One listener on the raw socket, broadcast to both the first-line
      // observer and guardAfterToken (Dart sockets allow only one listener).
      final raw = StreamController<List<int>>.broadcast(sync: true);
      socket.listen(raw.add, onError: raw.addError, onDone: raw.close);
      final bytes = <int>[];
      var firstLineDone = false;
      raw.stream.listen((chunk) {
        bytes.addAll(chunk);
        if (!firstLineDone) {
          final nl = bytes.indexOf(0x0A);
          if (nl >= 0) {
            firstLineDone = true;
            if (!firstLine.isCompleted) {
              firstLine.complete(
                String.fromCharCodes(bytes.sublist(0, nl)).trim(),
              );
            }
          }
        }
      });
      () async {
        Future<Stream<List<int>>?> input = token == null
            ? Future.value(raw.stream)
            : guardAfterToken(raw.stream, token);
        final stream = await input;
        if (stream == null) {
          socket.destroy();
          return;
        }
        final serverChannel = ResumableChannel();
        final serverPeer = RpcPeer(serverChannel.messages, serverChannel.send);
        serverPeer.handlers[GuardProtocol.sessionList] = (params, call) async {
          return {'sessions': <Object?>[]};
        };
        unawaited(
          serverChannel.attach(
            ChannelLink(
              input: stream,
              write: socket.add,
              close: socket.destroy,
            ),
          ),
        );
      }();
    });

    client = GuardClient(dir.path);
    client.listen();
    await client.connect();

    // The first line must be the token, not H<n> (which the guard would
    // refuse as "a connection without the token").
    final line = await firstLine.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () => throw StateError('client never sent a first line'),
    );
    expect(
      line,
      token,
      reason: 'the guard gates on the first line being the token',
    );

    // And the handshake really completes: a session/list RPC gets an answer.
    final sessions = await client.listSessions().timeout(
      const Duration(seconds: 10),
      onTimeout: () => throw StateError(
        'session/list never answered: token handshake was refused',
      ),
    );
    expect(sessions, isEmpty);

    expect(File(GuardAddress.portPath(dir.path)).existsSync(), isTrue);
  }, timeout: const Timeout(Duration(seconds: 20)));
}
