import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/core/secrets/secret_store.dart';
import 'package:remoto/core/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeStore implements SecretStore {
  final data = <String, String>{};
  bool working = true;

  void _check() {
    if (!working) throw StateError('cerrado');
  }

  @override
  Future<String?> read(String key) async {
    _check();
    return data[key];
  }

  @override
  Future<void> write(String key, String value) async {
    _check();
    data[key] = value;
  }
}

void main() {
  late FakeStore store;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = FakeStore();
  });
  Future<Settings> load() => Settings.load(store: store);
  Future<Iterable<String>> plain() async =>
      (await SharedPreferences.getInstance()).getKeys().where(
        (k) => k.startsWith('plain_'),
      );

  test(
    'la identidad persiste y la llave privada no queda en texto plano',
    () async {
      final a = await load(), b = await load();
      expect(b.signer.publicKey, a.signer.publicKey);
      expect(await plain(), isEmpty);
      expect(a.allowAccessKey, isFalse);
    },
  );

  test('emparejar, recargar y revocar', () async {
    final s = await load();
    await s.addPaired(
      PairedDevice(publicKey: 'k1', name: 'Uno', since: DateTime(2027)),
    );
    await s.addPaired(
      PairedDevice(publicKey: 'k2', name: 'Dos', since: DateTime(2027)),
    );
    expect((await load()).isPaired('k1'), isTrue);
    final saving = s.revoke('k1');
    expect(s.isPaired('k1'), isFalse, reason: 'rige antes de guardar');
    await saving;
    final again = await load();
    expect(again.isPaired('k1'), isFalse);
    expect(again.isPaired('k2'), isTrue);
  });

  test('una revocación no se pierde aunque el almacén falle', () async {
    final s = await load();
    final d = PairedDevice(publicKey: 'k', name: 'X', since: DateTime(2027));
    await s.addPaired(d);
    store.working = false;
    await s.revoke('k');
    store.working = true;
    final again = await load();
    expect(again.isPaired('k'), isFalse);
    await again.addPaired(d);
    expect(
      (await load()).isPaired('k'),
      isTrue,
      reason: 'se puede reemparejar',
    );
  });

  test('si no se puede guardar, no queda autorizado', () async {
    final s = await load();
    store.working = false;
    await expectLater(
      s.addPaired(
        PairedDevice(publicKey: 'k', name: 'X', since: DateTime(2027)),
      ),
      throwsStateError,
    );
    expect(s.isPaired('k'), isFalse);
  });

  test('sin almacén seguro funciona, avisa y migra cuando aparece', () async {
    store.working = false;
    final a = await load();
    expect(a.secureStorageWorks, isFalse);
    expect(await plain(), isNotEmpty);
    store.working = true;
    final b = await load();
    expect(b.signer.publicKey, a.signer.publicKey);
    expect(b.secureStorageWorks, isTrue);
    expect(await plain(), isEmpty);
  });

  test('con el almacén bloqueado no inventa otra identidad', () async {
    final a = await load();
    store.working = false;
    await expectLater(load(), throwsA(isA<SecretsUnavailable>()));
    store.working = true;
    expect((await load()).signer.publicKey, a.signer.publicKey);
  });

  test('conserva equipos guardados por la versión anterior', () async {
    store.data['devices'] = '[{"id":"123456789","name":"PC","key":"ABC"}]';
    final d = (await load()).devices.single;
    expect((d.accessKey, d.hostKey, d.server), ('ABC', null, null));
  });
}
