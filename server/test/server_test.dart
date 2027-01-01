import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:remoto_protocol/pairing.dart';
import 'package:remoto_protocol/remoto_protocol.dart';
import 'package:remoto_server/server.dart';
import 'package:test/test.dart';

const _local = '127.0.0.1';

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
  Future<void> start([
    ServerConfig c = const ServerConfig(listenAddress: _local, port: 0),
  ]) async {
    server = await RemotoServer.start(c);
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
    await start(
      const ServerConfig(listenAddress: _local, port: 0, joinsPerMinute: 3),
    );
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
    await start(
      ServerConfig(listenAddress: _local, port: 0, webRoot: '${dir.path}/web'),
    );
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

    // Secuencia UTF-8 inválida en la ruta: debe responder 400 (y no 500).
    final raw = await Socket.connect('127.0.0.1', server.port);
    raw.write(
      'GET /%C0%AF HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
    );
    final rawResp = await utf8.decodeStream(raw);
    await raw.close();
    expect(rawResp.split('\r\n').first, contains('400'));

    final req = await http.get('127.0.0.1', server.port, '/');
    final resp = await req.close();
    await resp.drain<void>();
    expect(resp.headers.value('content-security-policy'), contains("default-src 'self'"));
    expect(resp.headers.value('referrer-policy'), 'no-referrer');
  });

  test('credenciales TURN temporales (2h) y diferidas hasta autenticar', () async {
    final c = ServerConfig.fromEnv({
      'TURN_URLS': 'turn:t.example:3478',
      'TURN_SECRET': 's',
    });
    final turn = c.iceServers(DateTime.fromMillisecondsSinceEpoch(0)).last;
    expect(turn['username'], startsWith('7200:remoto-'));
    expect(turn['credential'], isNotEmpty);
    expect(
      () => ServerConfig.fromEnv({'TURN_URLS': 'turn:x'}),
      throwsArgumentError,
    );

    await start(
      const ServerConfig(
        listenAddress: _local,
        port: 0,
        turnUrls: ['turn:t.example:3478'],
        turnSecret: 'secreto-turn',
      ),
    );
    final anon = Client(
      await WebSocket.connect('ws://127.0.0.1:${server.port}/ws'),
    );
    final initialIce = await anon.next();
    expect(initialIce['t'], 'ice');
    expect(
      (initialIce['servers'] as List).any(
        (s) => (s as Map).containsKey('credential'),
      ),
      isFalse,
      reason: 'un cliente anónimo no debe recibir credenciales TURN',
    );
    anon.send({'t': 'host', 'secret': randomHex(32)});
    expect((await anon.next())['t'], 'registered');
    final authIce = await anon.next();
    expect(authIce['t'], 'ice');
    expect(
      (authIce['servers'] as List).any(
        (s) => (s as Map).containsKey('credential'),
      ),
      isTrue,
    );
  });

  test('registro firmado protege por llave pública incluso si otro ocupa el ID', () async {
    await start();
    final realSigner = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
    final attacker = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
    const id = '123456789';

    Future<(Client, String)> openWithNonce() async {
      final c = Client(
        await WebSocket.connect('ws://127.0.0.1:${server.port}/ws'),
      );
      final ice = await c.next();
      return (c, ice['nonce'] as String);
    }

    // Un atacante se adelanta al ID tras un reinicio.
    final (bad, nBad) = await openWithNonce();
    bad.send({
      't': 'host',
      'id': id,
      'pub': attacker.publicKey,
      'sig': await attacker.sign(hostRegisterTranscript(id, nBad)),
    });
    expect(await bad.next(), {'t': 'registered', 'id': id});

    // El host real registra su llave Ed25519 y queda disponible por hostKey.
    final (h1, n1) = await openWithNonce();
    h1.send({
      't': 'host',
      'id': id,
      'pub': realSigner.publicKey,
      'sig': await realSigner.sign(hostRegisterTranscript(id, n1)),
    });
    expect(await h1.next(), {'t': 'registered', 'id': id});

    // Un visor emparejado que busca por hostKey llega al host real, no al atacante.
    final v = await Client.open(server.port);
    v.send({'t': 'join', 'id': id, 'hostKey': realSigner.publicKey});
    final joined = await v.next();
    expect(joined['t'], 'joined');
    expect(await h1.next(), {'t': 'peer', 'sid': joined['sid']});

    // El host real puede reconectar y reemplazar solo su propia conexión.
    final (h2, n2) = await openWithNonce();
    h2.send({
      't': 'host',
      'id': id,
      'pub': realSigner.publicKey,
      'sig': await realSigner.sign(hostRegisterTranscript(id, n2)),
    });
    expect(await h2.next(), {'t': 'registered', 'id': id});
    await expectLater(h1.next(), throwsStateError);
    expect(h1.ws.closeCode, 4001);
  });

  test('doble registro o desconexión durante verificación no deja hosts fantasma', () async {
    await start();
    final signer = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
    const id = '987654321';
    final c = Client(
      await WebSocket.connect('ws://127.0.0.1:${server.port}/ws'),
    );
    final nonce = (await c.next())['nonce'] as String;
    final msg = {
      't': 'host',
      'id': id,
      'pub': signer.publicKey,
      'sig': await signer.sign(hostRegisterTranscript(id, nonce)),
    };
    c.send(msg);
    c.send(msg);
    await c.ws.close();
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final v = await Client.open(server.port);
    v.send({'t': 'join', 'id': id, 'hostKey': signer.publicKey});
    expect((await v.next())['code'], 'offline');
  });

  test('limita las sesiones simultáneas por IP en un mismo host', () async {
    await start(
      const ServerConfig(
        listenAddress: _local,
        port: 0,
        maxSessionsPerIpPerHost: 2,
      ),
    );
    final (_, id) = await host();
    final v1 = await Client.open(server.port);
    final v2 = await Client.open(server.port);
    final v3 = await Client.open(server.port);
    v1.send({'t': 'join', 'id': id});
    expect((await v1.next())['t'], 'joined');
    v2.send({'t': 'join', 'id': id});
    expect((await v2.next())['t'], 'joined');
    v3.send({'t': 'join', 'id': id});
    expect((await v3.next())['code'], 'busy');
  });

  group('LISTEN_ADDRESS', () {
    Matcher fails(String text) => throwsA(
      isA<ServerStartException>().having(
        (e) => e.message,
        'message',
        contains(text),
      ),
    );
    ServerConfig env(String? address) =>
        ServerConfig.fromEnv({'PORT': '0', 'LISTEN_ADDRESS': ?address});

    test('sin ella, o vacía, escucha en todas como antes', () async {
      for (final a in [null, '', ' ']) {
        await start(env(a));
        expect(server.address, InternetAddress.anyIPv4);
      }
    });

    test('escucha solo en la dirección elegida', () async {
      await start(env('127.0.0.1'));
      expect(server.address.address, '127.0.0.1');
      await Client.open(server.port);
      // Otra dirección del mismo equipo.
      await expectLater(
        Socket.connect('127.0.0.2', server.port),
        throwsA(isA<SocketException>()),
      );
    }, testOn: 'linux');

    test('acepta IPv6', () => expect(env('::1').listenAddress, '::1'));

    test('si no es una IP, lo dice', () {
      expect(() => env('mi-pc'), fails('debe ser una dirección IP'));
    });

    test('si el equipo aún no la tiene, lo dice', () async {
      // Reservada para documentación: ningún equipo la usa.
      await expectLater(start(env('203.0.113.7')), fails('203.0.113.7'));
      await expectLater(start(env('203.0.113.7')), fails('esté conectada'));
    });

    test('puerto ocupado', () async {
      await start(env('127.0.0.1'));
      await expectLater(
        start(ServerConfig(listenAddress: _local, port: server.port)),
        fails('puerto ${server.port}'),
      );
    });

    test('el programa termina con error y sin volcado', () async {
      final r = await Process.run(
        Platform.resolvedExecutable,
        ['bin/server.dart'],
        environment: {'PORT': '0', 'LISTEN_ADDRESS': '203.0.113.7'},
      );
      expect(r.exitCode, 1);
      expect(r.stderr, contains('no tiene la dirección 203.0.113.7'));
      expect(r.stderr, isNot(contains('#0')));
    });
  });
}
