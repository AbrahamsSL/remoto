import 'dart:convert';

import 'package:remoto_protocol/pairing.dart';
import 'package:test/test.dart';

const _id = '123456789';

void main() {
  late Ed25519Signer pc, phone;
  late LoginCredentials saved;
  late HostChallenge host;
  late ViewerAuth viewer;

  setUp(() async {
    pc = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
    phone = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
    saved = LoginCredentials.create((
      user: 'Ana',
      password: 'correcta-1',
      deviceId: _id,
    ));
    host = HostChallenge(deviceId: _id, hostKey: pc.publicKey);
    viewer = ViewerAuth(
      signer: phone,
      deviceId: _id,
      hostKey: pc.publicKey,
      hostNonce: host.nonce,
      name: 'Celular',
    );
  });

  Future<LoginChallenge> ask([DeviceSigner? signer]) => LoginChallenge.create(
    host: host,
    signer: signer ?? pc,
    credentials: saved,
    viewerKey: phone.publicKey,
    viewerNonce: viewer.nonce,
  );

  Future<Map<String, dynamic>> answer(
    LoginChallenge c,
    String user,
    String password,
  ) => viewer.loginMessage(
    c.message,
    deriveLoginKey((
      user: user,
      password: password,
      deviceId: _id,
      salt: c.message['salt'] as String,
    )),
  );

  test(
    'acepta los datos correctos, sin importar mayúsculas del usuario',
    () async {
      final c = await ask();
      expect(await viewer.verifyLoginRequest(c.message), isTrue);
      expect(await c.verify(await answer(c, ' ana ', 'correcta-1')), isTrue);
    },
  );

  test('rechaza usuario o contraseña incorrectos', () async {
    var c = await ask();
    expect(await c.verify(await answer(c, 'ana', 'Correcta-1')), isFalse);
    c = await ask();
    expect(await c.verify(await answer(c, 'eva', 'correcta-1')), isFalse);
  });

  test('cada petición admite una respuesta, y no sirve en otra', () async {
    final a = await ask(), b = await ask();
    final good = await answer(a, 'ana', 'correcta-1');
    expect(await b.verify(good), isFalse);
    expect(await a.verify(good), isTrue);
    expect(await a.verify(good), isFalse);
  });

  test('ignora respuestas mal formadas', () async {
    for (final m in <Map<String, dynamic>>[
      {},
      {'eph': 3, 'proof': 'x'},
      {'eph': 'corto', 'proof': null},
    ]) {
      expect(await (await ask()).verify(m), isFalse);
    }
  });

  test(
    'el celular no contesta a quien se hace pasar por el computador',
    () async {
      final fake = await Ed25519Signer.fromSeed(Ed25519Signer.newSeed());
      expect(
        await viewer.verifyLoginRequest((await ask(fake)).message),
        isFalse,
      );
      final real = (await ask()).message;
      final other = (await ask()).message;
      expect(
        await viewer.verifyLoginRequest({...real, 'eph': other['eph']}),
        isFalse,
      );
      expect(await viewer.verifyLoginRequest({}), isFalse);
    },
  );

  test('lo guardado no contiene la contraseña y se puede recuperar', () async {
    final text = jsonEncode(saved.toJson());
    expect(text, isNot(contains('correcta-1')));
    saved = LoginCredentials.fromJson(jsonDecode(text) as Map<String, dynamic>);
    expect(saved.user, 'Ana');
    final c = await ask();
    expect(await c.verify(await answer(c, 'ana', 'correcta-1')), isTrue);
    expect(
      () => LoginCredentials.fromJson({'user': 'a', 'salt': 'x', 'key': 'y'}),
      throwsFormatException,
    );
  });
}
