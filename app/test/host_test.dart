@TestOn('vm')
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/core/settings.dart';
import 'package:remoto/core/signaling.dart';
import 'package:remoto/host/host_service.dart';
import 'package:remoto/host/host_session.dart';
import 'package:remoto_protocol/pairing.dart';
import 'package:remoto_server/server.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'input_test.dart' show FakeInjector;
import 'settings_test.dart' show FakeStore;

const _sdp = 'v=0\r\na=fingerprint:sha-256 AA\r\n';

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

void main() {
  late RemotoServer server;
  late Settings settings;
  late HostService host;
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
      ),
    );
    url = 'ws://127.0.0.1:${server.port}/ws';
    SharedPreferences.setMockInitialValues({'server': url, 'hosting': true});
    settings = await Settings.load(store: FakeStore());
    host = HostService(
      settings,
      audioReady: () => true,
      injector: FakeInjector(),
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
}
