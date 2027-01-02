@TestOn('vm')
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/core/settings.dart';
import 'package:remoto/core/signaling.dart';
import 'package:remoto/host/capture.dart';
import 'package:remoto/host/host_awake.dart';
import 'package:remoto/host/host_service.dart';
import 'package:remoto/host/host_session.dart';
import 'package:remoto_protocol/pairing.dart';
import 'package:remoto_server/server.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'input_test.dart' show FakeInjector;
import 'settings_test.dart' show FakeStore;

const _sdp = 'v=0\r\na=fingerprint:sha-256 AA\r\n';

/// Llega hasta pedir la pantalla, que en las pruebas no existe.
class NoScreen extends FakeInjector {
  @override
  Future<ScreenShare> openScreens({required Future<void> cancelled}) async =>
      throw const CaptureException('sin pantalla');
}

/// Un celular mínimo que habla con el computador a través del servidor real.
class Phone {
  Phone(this.settings, this.url, this.signer);
  final Settings settings;
  final String url;
  final DeviceSigner signer;

  late Signaling ws;
  late StreamIterator<Json> _in;
  late String sid;
  late ViewerAuth auth;

  Future<Json> next() async {
    while (await _in.moveNext().timeout(const Duration(seconds: 5))) {
      final data = _in.current['data'];
      if (data is Json) return data;
      if (_in.current['t'] == 'joined') sid = _in.current['sid'] as String;
      if (_in.current['t'] == 'end') return {'k': 'end'};
    }
    throw StateError('cerrado');
  }

  Future<void> join() async {
    ws = await Signaling.connect(url);
    _in = StreamIterator(ws.messages);
    ws.send({'t': 'join', 'id': settings.deviceId});
    auth = ViewerAuth(
      signer: signer,
      deviceId: settings.deviceId,
      hostKey: settings.signer.publicKey,
      hostNonce: (await next())['nonce'] as String,
      name: 'Celu\u0007lar',
    );
    addTearDown(ws.close);
  }

  /// Se compromete y, si el computador lo acepta, revela.
  Future<Json?> pair(String secret) async {
    send('commit', auth.commitMessage(secret));
    final r = await next();
    if (r['k'] != 'reveal') return r;
    send('pair', await auth.pairMessage(r['nonce'] as String));
    return null;
  }

  void send(String kind, Json m) => ws.signal(sid, {'k': kind, ...m});
}

class FakeAwake implements HostAwake {
  int acquires = 0, releases = 0;
  bool active = false;
  @override
  void acquire() {
    acquires++;
    active = true;
  }

  @override
  void release() {
    releases++;
    active = false;
  }
}

void main() {
  late RemotoServer server;
  late Settings settings;
  late HostService host;
  late FakeAwake awake;
  late Ed25519Signer key;
  late String url;

  Future<void> until(bool Function() ready) async {
    for (var i = 0; !ready(); i++) {
      if (i > 250) fail('no ocurrió a tiempo');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  setUp(() async {
    server = await RemotoServer.start(
      const ServerConfig(
        listenAddress: '127.0.0.1',
        port: 0,
        joinsPerMinute: 100,
        maxSessionsPerIpPerHost: 5,
      ),
    );
    url = 'ws://127.0.0.1:${server.port}/ws';
    SharedPreferences.setMockInitialValues({'server': url, 'hosting': true});
    settings = await Settings.load(store: FakeStore());
    awake = FakeAwake();
    host = HostService(
      settings,
      audioReady: () => true,
      injector: NoScreen(),
      awake: awake,
    );
    key = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
    await until(() => host.status == HostStatus.online);
  });

  tearDown(() async {
    host.dispose();
    await server.stop();
  });

  Future<Phone> phone([DeviceSigner? signer]) async {
    final p = Phone(settings, url, signer ?? key);
    await p.join();
    return p;
  }

  Future<void> trust() => settings.addPaired(
    PairedDevice(publicKey: key.publicKey, name: 'X', since: DateTime(2027)),
  );

  Future<Object?> tryConnect() async {
    final p = await phone();
    p.send('offer', await p.auth.connectMessage(_sdp));
    final r = await p.next();
    return r['code'] ?? r['k'];
  }

  test('empareja solo tras aceptar, con el mismo número en ambos', () async {
    final invite = host.newInvite();
    final p = await phone();
    await p.pair(invite.secret);
    expect((await p.next())['k'], 'wait');
    expect(settings.paired, isEmpty);
    expect(host.pending!.name, 'Celu lar');
    expect(host.pending!.pairingCode, p.auth.comparison);
    host.pending!.answer(true);
    final r = await p.next();
    expect(r['k'], 'paired');
    expect(
      await p.auth.verifyReply(
        r['sig'],
        purpose: Purpose.pair,
        hostName: r['name'] as String,
      ),
      isTrue,
    );
    expect(settings.isPaired(key.publicKey), isTrue);
    expect(await tryConnect(), 'wait');
  });

  test('rechazar gasta el QR y no autoriza', () async {
    final invite = host.newInvite();
    var p = await phone();
    await p.pair(invite.secret);
    await p.next();
    host.pending!.answer(false);
    expect((await p.next())['code'], 'denied');
    p = await phone();
    expect((await p.pair(invite.secret))!['code'], 'invite');
    expect(settings.paired, isEmpty);
  });

  test('emparejar siempre pregunta, aun con entrada directa', () async {
    await settings.setUnattended(true);
    final p = await phone();
    await p.pair(host.newInvite().secret);
    expect((await p.next())['k'], 'wait');
    expect(host.pending, isNotNull);
  });

  test('no emparejado, y revocado después de emparejar', () async {
    expect(await tryConnect(), 'unpaired');
    await trust();
    expect(await tryConnect(), 'wait');
    await until(() => host.pending != null);
    await settings.revoke(key.publicKey);
    await until(() => host.pending == null);
    expect(await tryConnect(), 'unpaired');
  });

  test('revocar corta la sesión en curso', () async {
    await trust();
    final p = await phone();
    p.send('offer', await p.auth.connectMessage(_sdp));
    expect((await p.next())['k'], 'wait');
    await settings.revoke(key.publicKey);
    expect((await p.next())['k'], 'end');
  });

  test(
    'desactivar el control cierra sin errores ni avisos pendientes',
    () async {
      await trust();
      final p = await phone();
      p.send('offer', await p.auth.connectMessage(_sdp));
      expect((await p.next())['k'], 'wait');
      await settings.setHosting(false);
      await until(() => host.pending == null);
      expect(host.status, HostStatus.off);
      expect((await p.next())['k'], 'end');
    },
  );

  test(
    'tras un corte, el mismo celular reemplaza su sesión; otro no',
    () async {
      await settings.setUnattended(true);
      final ws = await Signaling.connect(url);
      addTearDown(ws.close);
      HostSession session(String viewer) =>
          HostSession(service: host, signaling: ws, sid: 's')
            ..viewerKey = viewer;
      final old = session('a')..connected = true;
      host.activate(old);
      expect(await host.authorize(session('b')), isFalse);
      expect(old.connected, isTrue);
      expect(await host.authorize(session('a')), isTrue);
      expect(old.connected, isFalse);
    },
  );

  test('un mensaje grabado no sirve en otra sesión', () async {
    await trust();
    final a = await phone();
    final recorded = await a.auth.connectMessage(_sdp);
    final b = await phone();
    b.send('offer', recorded);
    expect((await b.next())['code'], 'signature');
  });

  test('ID y clave están desactivados por defecto', () async {
    final legacy = {
      'sdp': _sdp,
      'name': 'X',
      'nonce': 'a' * 32,
      'mac': 'b' * 64,
    };
    var p = await phone();
    p.send('offer', legacy);
    expect((await p.next())['code'], 'unpaired');
    await settings.setAllowAccessKey(true);
    p = await phone();
    p.send('offer', legacy);
    expect((await p.next())['code'], 'key');
  });

  // ---- Reposo, corte y contraseña ----

  Future<void> createLogin() async => settings.setLogin(
    LoginCredentials.create((
      user: 'Ana',
      password: 'correcta-1',
      deviceId: settings.deviceId,
    )),
  );

  /// Contesta una petición de contraseña y devuelve lo que sigue.
  Future<Json> login(Phone p, Json request, String password) async {
    expect(request['k'], 'login');
    expect(await p.auth.verifyLoginRequest(request), isTrue);
    final key = deriveLoginKey((
      user: 'ana',
      password: password,
      deviceId: settings.deviceId,
      salt: request['salt'] as String,
    ));
    p.send('login', await p.auth.loginMessage(request, key));
    return p.next();
  }

  Future<(Phone, Json)> offer() async {
    final p = await phone();
    p.send('offer', await p.auth.connectMessage(_sdp));
    return (p, await p.next());
  }

  /// Una sesión ya conectada del celular emparejado.
  Future<HostSession> connected() async {
    final ws = await Signaling.connect(url);
    addTearDown(ws.close);
    final s = HostSession(service: host, signaling: ws, sid: 's')
      ..viewerKey = key.publicKey
      ..viewerName = 'Celular'
      ..verified = true
      ..connected = true;
    host.activate(s);
    return s;
  }

  test('cortar exige usuario y contraseña, y con ellos basta', () async {
    await trust();
    await createLogin();
    final s = await connected();
    s.onControl({'t': 'leave', 'mode': 'lock'});
    await until(() => settings.isLocked(key.publicKey));
    // Cierra sola si el celular no alcanza a hacerlo.
    await until(() => host.connectedTo == null);

    var (p, r) = await offer();
    r = await login(p, r, 'incorrecta');
    expect(r['wrong'], isTrue);
    expect(settings.isLocked(key.publicKey), isTrue);
    r = await login(p, r, 'correcta-1');
    // Sin pasar por "wait": nadie tiene que aceptar además.
    expect(r['code'], 'capture');
    // La pantalla falló después de dar la contraseña: reintentar no pregunta.
    expect(await tryConnect(), 'capture');
    expect(host.pending, isNull);
    expect(settings.isLocked(key.publicKey), isFalse);
  });

  test('tres errores terminan el intento y sigue bloqueado', () async {
    await trust();
    await createLogin();
    await settings.lockDevice(key.publicKey);
    var (p, r) = await offer();
    for (var i = 0; i < 3; i++) {
      r = await login(p, r, 'mala-$i-xxxx');
    }
    expect(r['code'], 'login');
    expect(settings.isLocked(key.publicKey), isTrue);
    // Al quinto error seguido hay que esperar, también con la correcta.
    (p, r) = await offer();
    r = await login(p, r, 'mala-3-xxxx');
    r = await login(p, r, 'mala-4-xxxx');
    expect(r['code'], 'login_rate');
    expect(await tryConnect(), 'login_rate');
  });

  test('varias conexiones a la vez no dan más intentos', () async {
    await trust();
    await createLogin();
    await settings.lockDevice(key.publicKey);
    final open = [for (var i = 0; i < 5; i++) await offer()];
    final codes = [
      for (final (p, r) in open) (await login(p, r, 'mala-xxxxxx'))['code'],
    ];
    expect(codes, [null, null, null, null, 'login_rate']);
    final (p, _) = open.first;
    p.send('login', {'eph': 'x', 'proof': 'y'});
    expect((await p.next())['code'], 'login_rate');
  });

  test(
    'no se salta la contraseña con otro mensaje ni sin credenciales',
    () async {
      await trust();
      await createLogin();
      await settings.setUnattended(true);
      await settings.lockDevice(key.publicKey);
      final (p, r) = await offer();
      expect(r['k'], 'login');
      p.send('offer', await p.auth.connectMessage(_sdp));
      p.send('login', {'eph': 'x', 'proof': 'y'});
      expect((await p.next())['wrong'], isTrue);
      expect(settings.isLocked(key.publicKey), isTrue);
    },
  );

  test('bloqueado y sin credenciales no entra; emparejar lo arregla', () async {
    await trust();
    await settings.lockDevice(key.publicKey);
    expect(await tryConnect(), 'login_missing');
    await trust();
    expect(await tryConnect(), 'wait');
  });

  test('en reposo vuelve sin que nadie acepte; sin reposo, pregunta', () async {
    await trust();
    final s = await connected();
    s.onControl({'t': 'leave', 'mode': 'rest'});
    await until(() => host.connectedTo == null);
    expect(host.resting.single.name, 'Celular');
    final again = await connected();
    expect(host.willAsk(again), isFalse, reason: 'también si se corta la red');
    host.now = () => DateTime.now().add(const Duration(hours: 8, minutes: 1));
    expect(host.willAsk(again), isTrue, reason: 'venció');
    host.now = DateTime.now;
    host.endRest(key.publicKey);
    expect(host.willAsk(again), isTrue);
    host.rest(again);
    await settings.revoke(key.publicKey);
    expect(host.resting, isEmpty);
    await again.close();

    await trust();
    final third = await connected();
    host.rest(third);
    host.disconnectViewer();
    expect(host.resting, isEmpty, reason: 'lo sacaron desde el computador');
    host.rest(third);
    await settings.setHosting(false);
    expect(host.resting, isEmpty);
  });

  test('cortar sin credenciales creadas no bloquea a nadie', () async {
    await trust();
    final s = await connected();
    s.onControl({'t': 'leave', 'mode': 'lock'});
    await pumpEventQueue();
    expect(settings.isLocked(key.publicKey), isFalse);
    expect(s.leaving, isFalse);
    await s.close();
  });

  test('salir espera a una sesión que ya se estaba cerrando', () async {
    final gate = Completer<void>();
    host.trackClosing(gate.future);
    var done = false;
    final shutdown = host.shutdown().then((_) => done = true);
    await pumpEventQueue();
    expect(done, isFalse);
    gate.complete();
    await shutdown;
    expect(done, isTrue);
  });

  test(
    'corte involuntario da 2 min de gracia; Desconectar exige aceptación',
    () async {
      await trust();
      final s1 = await connected();
      expect(awake.active, isTrue);
      // Corte involuntario (sin manual=true): otorga gracia de 2 minutos.
      await s1.close(reason: 'drop');
      expect(awake.active, isFalse);
      expect(host.disconnectLog.last.reason, 'drop');

      final probe = HostSession(service: host, signaling: s1.signaling, sid: 'p')
        ..viewerKey = key.publicKey;
      expect(host.willAsk(probe), isFalse, reason: 'dentro de la gracia');

      // Pasados 2 minutos la gracia expira.
      host.now = () => DateTime.now().add(const Duration(minutes: 2, seconds: 1));
      expect(host.willAsk(probe), isTrue, reason: 'gracia vencida');
      host.now = DateTime.now;

      // Desconectar manualmente desde el PC nunca da gracia.
      await connected();
      host.disconnectViewer();
      await until(() => host.connectedTo == null);
      expect(host.disconnectLog.last.reason, 'manual');
      expect(host.willAsk(probe), isTrue, reason: 'Desconectar exige aceptar');

      // Fin de captura desde el escritorio tampoco da gracia.
      final s3 = await connected();
      await s3.close(manual: true, reason: 'capture_ended');
      expect(host.willAsk(probe), isTrue, reason: 'fin de captura sin gracia');

      // Cierre limpio del DataChannel desde el visor tampoco da gracia.
      final s4 = await connected();
      await s4.close(reason: 'channel_closed');
      expect(host.willAsk(probe), isTrue, reason: 'channel_closed sin gracia');

      // Aviso explícito `bye: drop` del visor sí otorga gracia de 2 min.
      final s4b = await connected();
      s4b.onControl({'t': 'bye', 'reason': 'drop'});
      await until(() => host.connectedTo == null);
      expect(host.willAsk(probe), isFalse, reason: 'bye: drop otorga gracia');
      host.endRest(key.publicKey);

      // Terminar reposo también borra cualquier gracia vigente.
      final s5 = await connected();
      await s5.close(reason: 'drop');
      expect(host.willAsk(probe), isFalse);
      host.endRest(key.publicKey);
      expect(host.willAsk(probe), isTrue, reason: 'endRest borra gracia');
    },
  );

  test('intentos fallidos de contraseña persisten al reiniciar HostService', () async {
    await trust();
    for (var i = 0; i < 5; i++) {
      host.countLoginTry(key.publicKey);
    }
    expect(host.loginBlocked(key.publicKey), isTrue);
    await pumpEventQueue();

    final host2 = HostService(
      settings,
      audioReady: () => true,
      injector: NoScreen(),
      awake: FakeAwake(),
    );
    addTearDown(host2.dispose);
    expect(
      host2.loginBlocked(key.publicKey),
      isTrue,
      reason: 'el bloqueo debe sobrevivir reinicios',
    );
  });

  test('isInsecureServerUrl detecta ws:// fuera de Tailscale y localhost', () {
    expect(isInsecureServerUrl('ws://192.168.1.10:8080/ws'), isTrue);
    expect(isInsecureServerUrl('ws://ejemplo.cl:8080/ws'), isTrue);
    expect(isInsecureServerUrl('ws://100.80.12.34:8080/ws'), isFalse);
    expect(isInsecureServerUrl('ws://mi-pc.tailnet.ts.net:8080/ws'), isFalse);
    expect(isInsecureServerUrl('ws://[fd7a:115c:a1e0::1]:8080/ws'), isFalse);
    expect(isInsecureServerUrl('ws://localhost:8080/ws'), isFalse);
    expect(isInsecureServerUrl('ws://127.0.0.1:8080/ws'), isFalse);
    expect(isInsecureServerUrl('wss://remoto.ejemplo.cl/ws'), isFalse);
  });
}
