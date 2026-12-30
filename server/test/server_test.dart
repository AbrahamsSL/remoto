import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:remoto_protocol/remoto_protocol.dart';
import 'package:remoto_server/server.dart';
import 'package:test/test.dart';

class Client {
  Client(this.ws) {
    ws.listen(
      (d) => _in.add(jsonDecode(d as String) as Map),
      onDone: _in.close,
    );
  }
  final WebSocket ws;
  final _in = StreamController<Map>();
  late final _it = StreamIterator(_in.stream);

  static Future<Client> open(int port) async {
    final c = Client(await WebSocket.connect('ws://127.0.0.1:$port/ws'));
    expect((await c.next())['t'], 'ice');
    return c;
  }

  void send(Map m) => ws.add(jsonEncode(m));
  Future<Map> next() async {
    final ok = await _it.moveNext().timeout(const Duration(seconds: 3));
    if (!ok) throw StateError('cerrado');
    return _it.current;
  }
}

void main() {
  late RemotoServer server;
  Future<void> start([ServerConfig c = const ServerConfig(port: 0)]) async {
    server = await RemotoServer.start(c, address: InternetAddress.loopbackIPv4);
    addTearDown(server.stop);
  }

  Future<(Client, String)> host([String? secret]) async {
    final c = await Client.open(server.port);
    c.send({'t': 'host', 'secret': secret ?? randomHex(32)});
    return (c, (await c.next())['id'] as String);
  }

  test('presenta a los dos equipos y retransmite en ambos sentidos', () async {
    await start();
    final (h, id) = await host();
    final v = await Client.open(server.port);
    v.send({'t': 'join', 'id': id});
    final sid = (await v.next())['sid'];
    expect(await h.next(), {'t': 'peer', 'sid': sid});
    v.send({
      't': 'signal',
      'sid': sid,
      'data': {'a': 1},
    });
    expect((await h.next())['data'], {'a': 1});
    h.send({
      't': 'signal',
      'sid': sid,
      'data': {'b': 2},
    });
    expect((await v.next())['data'], {'b': 2});
    await v.ws.close();
    expect(await h.next(), {'t': 'end', 'sid': sid});
  });

  test('un tercero no puede inyectar en una sesión ajena', () async {
    await start();
    final (h, id) = await host();
    final v = await Client.open(server.port);
    v.send({'t': 'join', 'id': id});
    final sid = (await v.next())['sid'];
    await h.next();
    final x = await Client.open(server.port);
    x.send({
      't': 'signal',
      'sid': sid,
      'data': {'mal': 1},
    });
    x.send({'t': 'end', 'sid': sid});
    v.send({
      't': 'signal',
      'sid': sid,
      'data': {'ok': 1},
    });
    expect((await h.next())['data'], {'ok': 1});
  });

  test('equipo desconectado', () async {
    await start();
    final v = await Client.open(server.port);
    v.send({'t': 'join', 'id': '123456789'});
    expect((await v.next())['code'], 'offline');
  });

  test('al reconectar, el registro nuevo reemplaza al anterior', () async {
    await start();
    final secret = randomHex(32);
    final (a, id) = await host(secret);
    final (b, id2) = await host(secret);
    expect(id2, id);
    await expectLater(a.next(), throwsStateError);
    expect(a.ws.closeCode, 4001);
    final v = await Client.open(server.port);
    v.send({'t': 'join', 'id': id});
    expect((await v.next())['t'], 'joined');
    expect((await b.next())['t'], 'peer');
  });

  test('limita los intentos por IP', () async {
    await start(const ServerConfig(port: 0, joinsPerMinute: 3));
    final v = await Client.open(server.port);
    final codes = [];
    for (var i = 0; i < 4; i++) {
      v.send({'t': 'join', 'id': '123456789'});
      codes.add((await v.next())['code']);
    }
    expect(codes, ['offline', 'offline', 'offline', 'rate']);
  });

  test('mensajes inválidos o enormes no botan el servidor', () async {
    await start();
    for (final bad in ['{', 'x' * 70000]) {
      final c = await Client.open(server.port);
      c.ws.add(bad);
      await expectLater(c.next(), throwsStateError);
    }
    final (_, id) = await host();
    expect(id, hasLength(9));
  });

  test('sirve la web sin salirse de su carpeta', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/secreto').writeAsStringSync('no');
    Directory('${dir.path}/web').createSync();
    File('${dir.path}/web/index.html').writeAsStringSync('hola');
    await start(ServerConfig(port: 0, webRoot: '${dir.path}/web'));
    final http = HttpClient();
    addTearDown(http.close);
    Future<(int, String)> get(String path) async {
      final q = await http.get('127.0.0.1', server.port, path);
      final r = await q.close();
      return (r.statusCode, await utf8.decodeStream(r));
    }

    expect(await get('/'), (200, 'hola'));
    expect((await get('/%2e%2e/secreto')).$1, 404);
    expect((await get('/..%2fsecreto')).$1, 404);
    expect((await get('/nada')).$1, 404);
  });

  test('credenciales TURN temporales', () {
    final c = ServerConfig.fromEnv({
      'TURN_URLS': 'turn:t.example:3478',
      'TURN_SECRET': 's',
    });
    final turn = c.iceServers(DateTime.fromMillisecondsSinceEpoch(0)).last;
    expect(turn['username'], '43200:remoto');
    expect(turn['credential'], isNotEmpty);
    expect(
      () => ServerConfig.fromEnv({'TURN_URLS': 'turn:x'}),
      throwsArgumentError,
    );
  });
}
