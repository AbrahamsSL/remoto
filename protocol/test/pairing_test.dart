import 'package:remoto_protocol/pairing.dart';
import 'package:remoto_protocol/remoto_protocol.dart';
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

  AuthError? commit(HostChallenge c, PairingInvite? i, {String? secret}) =>
      c.acceptCommit(viewer(c).commitMessage(secret ?? i!.secret), invite: i);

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
      expect(
        c.acceptCommit(v.commitMessage(code.secret), invite: invite),
        null,
      );
      final r = await c.verifyPair(await v.pairMessage(c.pairNonce));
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
      expect(commit(c, invite), AuthError.invite);
    });

    test('QR reutilizado', () {
      final invite = PairingInvite();
      expect(commit(challenge(), invite), null);
      expect(commit(challenge(), invite), AuthError.invite);
    });

    test('secreto equivocado no gasta el QR; sin QR o cancelado falla', () {
      final invite = PairingInvite();
      expect(
        commit(challenge(), invite, secret: PairingInvite().secret),
        AuthError.invite,
      );
      expect(invite.valid, isTrue);
      expect(
        commit(challenge(), null, secret: invite.secret),
        AuthError.invite,
      );
      invite.cancel();
      expect(commit(challenge(), invite), AuthError.invite);
    });

    test('compromiso alterado, mal formado o de otra sesión', () {
      final invite = PairingInvite();
      final m = viewer(challenge()).commitMessage(invite.secret);
      expect(challenge().acceptCommit(m, invite: invite), AuthError.invite);
      for (final bad in [null, 5, '', 'a' * 63]) {
        expect(
          challenge().acceptCommit({...m, 'commit': bad}, invite: invite),
          AuthError.signature,
        );
      }
      expect(invite.valid, isTrue);
    });

    test('llave, nonce o nombre cambiados por el servidor', () async {
      final other = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
      for (final change in [
        {'pub': other.publicKey},
        {'nonce': 'ab' * 16},
        {'name': 'Otro'},
      ]) {
        final invite = PairingInvite();
        final c = challenge(), v = viewer(c);
        c.acceptCommit(v.commitMessage(invite.secret), invite: invite);
        final m = await v.pairMessage(c.pairNonce);
        final r = await c.verifyPair({...m, ...change});
        expect(r.error, AuthError.signature);
      }
    });

    test('no se revela sin compromiso, ni dos veces', () async {
      final invite = PairingInvite();
      final c = challenge(), v = viewer(c);
      final early = await viewer(c).pairMessage(c.pairNonce);
      expect((await c.verifyPair(early)).error, AuthError.replay);
      c.acceptCommit(v.commitMessage(invite.secret), invite: invite);
      final m = await v.pairMessage(c.pairNonce);
      expect((await c.verifyPair(m)).error, isNull);
      expect((await c.verifyPair(m)).error, AuthError.replay);
      await expectLater(v.pairMessage('cd' * 16), throwsStateError);
    });

    // Quien leyó el QR y controla el servidor queda entre ambos equipos. Quiere
    // que el computador muestre, para la llave suya, el número del celular.
    test('con el QR y el servidor no se puede forzar el número', () async {
      final attacker = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
      final invite = PairingInvite();
      final c = challenge();

      // El celular legítimo se compromete y revela, así que el atacante conoce
      // el número que debe conseguir. Es el orden que más lo favorece.
      final victim = viewer(c)..commitMessage(invite.secret);
      await victim.pairMessage('ab' * 16);
      final target = victim.comparison;

      // Con el protocolo anterior bastaba con probar nonces propios. Ahora
      // tiene que fijar uno antes de recibir el nonce del computador...
      final evil = viewer(c, as: attacker);
      expect(
        c.acceptCommit(evil.commitMessage(invite.secret), invite: invite),
        null,
      );
      // ...y con ese nonce sí encuentra uno que da el número buscado,
      String? forged;
      for (var i = 0; forged == null && i < 20000000; i++) {
        final n = i.toRadixString(16).padLeft(32, '0');
        final code = comparisonCode(
          hostKey: pc.publicKey,
          viewerKey: attacker.publicKey,
          viewerNonce: n,
          hostNonce: c.pairNonce,
        );
        if (code == target) forged = n;
      }
      expect(forged, isNotNull);
      // pero no es el comprometido: aun bien firmado, se rechaza.
      final text = transcript(
        purpose: Purpose.pair,
        role: Role.viewer,
        deviceId: id,
        hostKey: pc.publicKey,
        viewerKey: attacker.publicKey,
        hostNonce: c.pairNonce,
        viewerNonce: forged!,
        name: 'Mi celular',
      );
      final r = await c.verifyPair({
        'pub': attacker.publicKey,
        'nonce': forged,
        'name': 'Mi celular',
        'sig': await attacker.sign(text),
      });
      expect(r.error, AuthError.signature);

      // Tampoco puede abrir sesiones hasta tener suerte: el QR ya se gastó.
      final again = challenge();
      expect(
        again.acceptCommit(
          viewer(again, as: attacker).commitMessage(invite.secret),
          invite: invite,
        ),
        AuthError.invite,
      );
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('el número depende de ambos lados', () {
      String code({String v = 'a', String h = 'b'}) => comparisonCode(
        hostKey: 'k',
        viewerKey: 'w',
        viewerNonce: v,
        hostNonce: h,
      );
      expect(code(), matches(r'^\d{3} \d{3}$'));
      expect({code(), code(v: 'c'), code(h: 'c')}, hasLength(3));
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
        good.replaceFirst('v=2', 'v=1'),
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
      final m = await viewer(c).pairMessage(c.nonce);
      expect((await connect(c, {...m, 'sdp': sdp})).error, AuthError.signature);
    });
  });
}
