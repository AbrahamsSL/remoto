import 'package:remoto_protocol/pairing.dart';
import 'package:test/test.dart';

const id = '123456789';
const sdp = 'v=0\r\na=fingerprint:sha-256 AA:BB\r\n';

void main() {
  late Ed25519Signer pc, phone;
  final paired = <String>{};

  setUp(() async {
    pc = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
    phone = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
    paired
      ..clear()
      ..add(phone.publicKey);
  });

  HostChallenge challenge() =>
      HostChallenge(deviceId: id, hostKey: pc.publicKey);
  ViewerAuth viewer(HostChallenge c, {Ed25519Signer? as, String? hostKey}) =>
      ViewerAuth(
        signer: as ?? phone,
        deviceId: id,
        hostKey: hostKey ?? pc.publicKey,
        hostNonce: c.nonce,
        name: 'Mi celular',
      );
  Future<AuthResult> connect(HostChallenge c, Map<String, dynamic> m) =>
      c.verifyConnect(m, isPaired: paired.contains);

  test('Ed25519 coincide con el vector 1 de RFC 8032', () async {
    final s = await Ed25519Signer.fromSeed(
      'nWGxne_9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A',
    );
    expect(s.publicKey, '11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo');
    expect(
      await s.sign(''),
      '5VZDAMNgrHKQhuLMgG6CioSHfx645dl02HPgZSJJAVVfuIIVkKM7rMYeOXAc'
      '-bRr0lv18FlbviRlUUFDjnoQCw',
    );
  });

  group('emparejamiento', () {
    test('correcto, y ambos lados se verifican', () async {
      final invite = PairingInvite();
      final code = PairingCode.parse(
        PairingCode(
          server: 'wss://remoto.cl/ws',
          deviceId: id,
          hostKey: pc.publicKey,
          secret: invite.secret,
        ).encode(),
      )!;
      final c = challenge();
      final v = viewer(c, hostKey: code.hostKey);
      final m = await v.pairMessage(code.secret);
      final r = await c.verifyPair(m, invite: invite);
      expect(r, (viewerKey: phone.publicKey, error: null));
      final reply = await c.signReply(
        pc,
        purpose: Purpose.pair,
        viewerKey: r.viewerKey!,
        viewerNonce: v.nonce,
        name: 'PC',
      );
      expect(
        await v.verifyReply(reply, purpose: Purpose.pair, hostName: 'PC'),
        isTrue,
      );
      // El nombre también va firmado, y sirve solo para emparejar.
      expect(
        await v.verifyReply(reply, purpose: Purpose.pair, hostName: 'Otro'),
        isFalse,
      );
      expect(
        await v.verifyReply(reply, purpose: Purpose.connect, hostName: 'PC'),
        isFalse,
      );
    });

    test('QR vencido', () async {
      var now = DateTime(2027);
      final invite = PairingInvite(now: () => now);
      now = now.add(const Duration(minutes: 2));
      final c = challenge();
      final m = await viewer(c).pairMessage(invite.secret);
      expect((await c.verifyPair(m, invite: invite)).error, AuthError.invite);
    });

    test('QR reutilizado, también en paralelo', () async {
      final invite = PairingInvite();
      final a = challenge(), b = challenge();
      final ma = await viewer(a).pairMessage(invite.secret);
      final other = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
      final mb = await viewer(b, as: other).pairMessage(invite.secret);
      final r = await Future.wait([
        a.verifyPair(ma, invite: invite),
        b.verifyPair(mb, invite: invite),
      ]);
      expect(r.map((e) => e.error), [null, AuthError.invite]);
    });

    test(
      'secreto equivocado no gasta el QR; sin QR o cancelado falla',
      () async {
        final invite = PairingInvite();
        var c = challenge();
        var m = await viewer(c).pairMessage(PairingInvite().secret);
        expect((await c.verifyPair(m, invite: invite)).error, AuthError.invite);
        expect(invite.valid, isTrue);
        c = challenge();
        m = await viewer(c).pairMessage(invite.secret);
        expect((await c.verifyPair(m, invite: null)).error, AuthError.invite);
        invite.cancel();
        c = challenge();
        m = await viewer(c).pairMessage(invite.secret);
        expect((await c.verifyPair(m, invite: invite)).error, AuthError.invite);
      },
    );

    test('llave o nombre cambiados por el servidor', () async {
      final other = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
      for (final change in [
        {'pub': other.publicKey},
        {'name': 'Otro'},
      ]) {
        final invite = PairingInvite();
        final c = challenge();
        final m = await viewer(c).pairMessage(invite.secret);
        final r = await c.verifyPair({...m, ...change}, invite: invite);
        expect(r.error, AuthError.invite);
      }
    });

    test('códigos QR mal formados', () {
      final good = PairingCode(
        server: 'ws://192.168.1.5:8080/ws',
        deviceId: id,
        hostKey: pc.publicKey,
        secret: PairingInvite().secret,
      ).encode();
      expect(PairingCode.parse(good), isNotNull);
      for (final bad in [
        '',
        'https://remoto.cl',
        good.replaceFirst('remoto:', 'http:'),
        good.replaceFirst('v=1', 'v=2'),
        good.replaceFirst('i=1', 'i='),
        good.substring(0, good.length - 3),
        good.replaceFirst('ws%3A', 'ftp%3A'),
        '$good%ff%',
        'x' * 5000,
      ]) {
        expect(PairingCode.parse(bad), isNull, reason: bad);
      }
    });
  });

  group('conexión', () {
    test('correcta en ambos sentidos', () async {
      final c = challenge();
      final v = viewer(c);
      final r = await connect(c, await v.connectMessage(sdp));
      expect(r, (viewerKey: phone.publicKey, error: null));
      final reply = await c.signReply(
        pc,
        purpose: Purpose.connect,
        viewerKey: phone.publicKey,
        viewerNonce: v.nonce,
        name: 'PC',
        sdp: sdp,
      );
      Future<bool> ok(String s) => v.verifyReply(
        reply,
        purpose: Purpose.connect,
        hostName: 'PC',
        sdp: s,
      );
      expect(await ok(sdp), isTrue);
      expect(await ok(sdp.replaceFirst('AA', 'CC')), isFalse);
    });

    test('un computador falso no puede responder', () async {
      final fake = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
      final c = challenge();
      final v = viewer(c);
      final reply = await c.signReply(
        fake,
        purpose: Purpose.connect,
        viewerKey: phone.publicKey,
        viewerNonce: v.nonce,
        name: 'PC',
        sdp: sdp,
      );
      expect(
        await v.verifyReply(
          reply,
          purpose: Purpose.connect,
          hostName: 'PC',
          sdp: sdp,
        ),
        isFalse,
      );
    });

    test('firma inválida', () async {
      final other = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
      final c0 = challenge();
      final foreign = await viewer(c0, as: other).connectMessage(sdp);
      for (final sig in [foreign['sig'], '', 'AAAA', null, 5]) {
        final c = challenge();
        final m = await viewer(c).connectMessage(sdp);
        expect(
          (await connect(c, {...m, 'sig': sig})).error,
          AuthError.signature,
        );
      }
    });

    test('desafío repetido', () async {
      final c = challenge();
      final m = await viewer(c).connectMessage(sdp);
      expect((await connect(c, m)).error, isNull);
      // En la misma sesión y grabado para otra.
      expect((await connect(c, m)).error, AuthError.replay);
      expect((await connect(challenge(), m)).error, AuthError.signature);
    });

    test('SDP alterado o sin huella DTLS', () async {
      for (final evil in [sdp.replaceFirst('AA', 'CC'), 'v=0\r\n']) {
        final c = challenge();
        final m = await viewer(c).connectMessage(sdp);
        expect(
          (await connect(c, {...m, 'sdp': evil})).error,
          AuthError.signature,
        );
      }
    });

    test('dispositivo no emparejado', () async {
      final other = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
      final c = challenge();
      final m = await viewer(c, as: other).connectMessage(sdp);
      expect((await connect(c, m)).error, AuthError.unpaired);
    });

    test('dispositivo revocado, incluso durante la verificación', () async {
      var c = challenge();
      var m = await viewer(c).connectMessage(sdp);
      final pending = connect(c, m);
      paired.clear();
      expect((await pending).error, AuthError.unpaired);
      c = challenge();
      m = await viewer(c).connectMessage(sdp);
      expect((await connect(c, m)).error, AuthError.unpaired);
    });

    test('una firma de emparejamiento no sirve para conectar', () async {
      final c = challenge();
      final m = await viewer(c).pairMessage(PairingInvite().secret);
      expect((await connect(c, {...m, 'sdp': sdp})).error, AuthError.signature);
    });
  });
}
