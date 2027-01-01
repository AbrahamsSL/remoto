@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/core/settings.dart';
import 'package:remoto/core/signaling.dart';
import 'package:remoto/host/host_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'input_test.dart' show FakeInjector;
import 'settings_test.dart' show FakeStore;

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

  test('al caer la conexión silenciosamente se puede reconectar al mismo puerto',
      () async {
    var muteCurrent = true;
    var connections = 0;
    final server = await ServerSocket.bind('127.0.0.1', 0);
    addTearDown(server.close);

    server.listen((socket) async {
      addTearDown(socket.destroy);
      connections++;
      final isMuted = muteCurrent;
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
        if (!isMuted && data.first == 0x89) socket.add([0x8a, 0]);
      }, onError: (_) {});
    });

    final url = 'ws://127.0.0.1:${server.port}/ws';

    // Primera conexión queda muda: debe cerrarse sola por falta de pong.
    final first = await Signaling.connect(url, pingInterval: ping);
    await first.messages.drain<void>().timeout(const Duration(seconds: 8));
    expect(connections, 1);

    // Al volver el servidor a responder, una nueva conexión se mantiene viva.
    muteCurrent = false;
    final second = await Signaling.connect(url, pingInterval: ping);
    var ended = false;
    second.messages.listen(null, onDone: () => ended = true);
    await Future<void>.delayed(ping * 6);
    expect(connections, 2);
    expect(ended, isFalse);
    second.close();
  });

  test('HostService reconecta tras corte del servidor y vuelve a online',
      () async {
    final server = await ServerSocket.bind('127.0.0.1', 0);
    addTearDown(server.close);
    var registrations = 0;

    server.listen((socket) async {
      addTearDown(socket.destroy);
      final requests = socket.asBroadcastStream();
      final request = String.fromCharCodes(await requests.first);
      final key = RegExp(
        r'sec-websocket-key: (.*)\r',
        caseSensitive: false,
      ).firstMatch(request)![1]!;
      const hello = '{"t":"ice","servers":[]}';
      const registered = '{"t":"registered","id":"123456789"}';
      socket
        ..write(
          'HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n'
          'Connection: Upgrade\r\n'
          'Sec-WebSocket-Accept: ${WebSocketChannel.signKey(key)}\r\n\r\n',
        )
        ..add([0x81, hello.length, ...hello.codeUnits]);

      requests.listen((data) {
        if (data.first == 0x81) {
          registrations++;
          socket.add([0x81, registered.length, ...registered.codeUnits]);
          // La primera conexión se corta abruptamente para forzar reconexión.
          if (registrations == 1) {
            unawaited(
              Future<void>.delayed(
                const Duration(milliseconds: 80),
                socket.destroy,
              ),
            );
          }
        }
      }, onError: (_) {});
    });

    final url = 'ws://127.0.0.1:${server.port}/ws';
    SharedPreferences.setMockInitialValues({'server': url, 'hosting': true});
    final settings = await Settings.load(store: FakeStore());
    final host = HostService(
      settings,
      audioReady: () => true,
      injector: FakeInjector(),
    );
    addTearDown(host.dispose);

    for (var i = 0; registrations < 2 || host.status != HostStatus.online; i++) {
      if (i > 250) fail('HostService no reconectó a tiempo');
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }

    expect(registrations, greaterThanOrEqualTo(2));
    expect(host.status, HostStatus.online);
  });
}
