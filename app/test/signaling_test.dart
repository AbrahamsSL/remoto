@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/core/signaling.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Un servidor que saluda y, si [mute], no vuelve a responder ni a los pings,
/// como cuando se corta la red sin aviso.
Future<String> _server({required bool mute}) async {
  final server = await ServerSocket.bind('127.0.0.1', 0);
  addTearDown(server.close);
  server.listen((socket) async {
    addTearDown(socket.destroy);
    final requests = socket.asBroadcastStream();
    final request = String.fromCharCodes(await requests.first);
    final key = RegExp(
      r'sec-websocket-key: (.*)\r',
      caseSensitive: false,
    ).firstMatch(request)![1]!;
    const hello = '{"t":"ice","servers":[]}';
    socket
      ..write(
        'HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n'
        'Connection: Upgrade\r\n'
        'Sec-WebSocket-Accept: ${WebSocketChannel.signKey(key)}\r\n\r\n',
      )
      ..add([0x81, hello.length, ...hello.codeUnits]);
    requests.listen((data) {
      // Un ping vacío trae 6 bytes; se contesta con un pong vacío.
      if (!mute && data.first == 0x89) socket.add([0x8a, 0]);
    }, onError: (_) {});
  });
  return 'ws://127.0.0.1:${server.port}/ws';
}

void main() {
  const ping = Duration(milliseconds: 200);

  test('si el servidor deja de responder, la conexión termina', () async {
    final s = await Signaling.connect(
      await _server(mute: true),
      pingInterval: ping,
    );
    await s.messages.drain<void>().timeout(const Duration(seconds: 8));
  });

  test('si responde, sigue abierta', () async {
    final s = await Signaling.connect(
      await _server(mute: false),
      pingInterval: ping,
    );
    var ended = false;
    s.messages.listen(null, onDone: () => ended = true);
    await Future<void>.delayed(ping * 8);
    expect(ended, isFalse);
    s.close();
  });
}
