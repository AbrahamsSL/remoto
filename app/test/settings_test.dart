import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/core/secrets/secret_store.dart';
import 'package:remoto/core/settings.dart';
import 'package:remoto_protocol/pairing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeStore implements SecretStore {
  final data = <String, String>{};
  bool working = true;

  /// Si está, cada escritura espera a que se complete.
  Completer<void>? gate;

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
    await gate?.future;
    _check();
    data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _check();
    data.remove(key);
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

  group('revocar mientras se guarda otro emparejamiento', () {
    PairedDevice device(String k) =>
        PairedDevice(publicKey: k, name: k, since: DateTime(2027));
    late Settings s;
    setUp(() async {
      s = await load();
      await s.addPaired(device('viejo'));
      store.gate = Completer();
    });

    test('si el alta falla, el revocado no vuelve', () async {
      final adding = s.addPaired(device('nuevo'));
      final failed = expectLater(adding, throwsStateError);
      await pumpEventQueue();
      final revoking = s.revoke('viejo');
      store.working = false;
      store.gate!.complete();
      await Future.wait([failed, revoking]);
      expect(s.paired, isEmpty);
      store.working = true;
      expect((await load()).paired, isEmpty);
    });

    test('si el alta resulta, tampoco vuelve al reiniciar', () async {
      final first = store.gate!;
      final adding = s.addPaired(device('nuevo'));
      await pumpEventQueue();
      final revoking = s.revoke('viejo');
      // Guarda la lista del alta, que aún incluye al revocado, y luego falla.
      final second = store.gate = Completer();
      first.complete();
      await adding;
      await pumpEventQueue();
      store.working = false;
      second.complete();
      await revoking;
      store.working = true;
      store.gate = null;
      expect(store.data['paired'], contains('viejo'));
      final again = await load();
      expect(again.isPaired('viejo'), isFalse);
      expect(again.isPaired('nuevo'), isTrue);
    });

    test('revocar al que se está agregando', () async {
      final adding = s.addPaired(device('nuevo'));
      await pumpEventQueue();
      final revoking = s.revoke('nuevo');
      store.gate!.complete();
      await Future.wait([adding, revoking]);
      expect(s.isPaired('nuevo'), isFalse);
      expect((await load()).isPaired('nuevo'), isFalse);
      expect((await load()).isPaired('viejo'), isTrue);
    });

    test('un alta fallida no queda guardada por la siguiente', () async {
      store.gate = null;
      store.working = false;
      final bad = expectLater(s.addPaired(device('malo')), throwsStateError);
      final good = s.addPaired(device('bueno'));
      await bad;
      store.working = true;
      await good.catchError((_) {});
      expect((await load()).isPaired('malo'), isFalse);
    });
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

  group('permiso del escritorio', () {
    test('se guarda como secreto y se borra al apagar el control', () async {
      final s = await load();
      await s.setHosting(true);
      await s.writePortalToken('p1');
      expect(store.data['portal_token'], 'p1');
      final again = await load();
      expect(again.hasPortalToken, isTrue);
      expect(await again.readPortalToken(), 'p1');
      await s.setHosting(false);
      expect(store.data, isNot(contains('portal_token')));
      expect(await s.readPortalToken(), isNull);
    });

    test('si no se puede borrar, no se vuelve a usar', () async {
      final s = await load();
      await s.setHosting(true);
      await s.writePortalToken('p1');
      store.working = false;
      await s.setHosting(false);
      store.working = true;
      final again = await load();
      expect(await again.readPortalToken(), isNull);
      await again.setHosting(false);
      expect(store.data, isNot(contains('portal_token')), reason: 'reintenta');
    });

    test('no se guarda con el control apagado ni sin almacén seguro', () async {
      final s = await load();
      await s.writePortalToken('p1');
      expect(store.data, isNot(contains('portal_token')));

      SharedPreferences.setMockInitialValues({'hosting': true});
      store = FakeStore()..working = false;
      final plainStore = await load();
      await plainStore.writePortalToken('p1');
      expect(plainStore.hasPortalToken, isFalse);
      expect(await plain(), isNot(contains('plain_portal_token')));
    });

    test('flush espera escrituras en curso y tolera fallos', () async {
      final s = await load();
      await s.setHosting(true);
      store.gate = Completer();
      final saving = s.writePortalToken('p2');
      var flushed = false;
      final waiting = s.flush().then((_) => flushed = true);
      await pumpEventQueue();
      expect(flushed, isFalse);
      store.gate!.complete();
      await Future.wait([saving, waiting]);
      expect(flushed, isTrue);
      expect(store.data['portal_token'], 'p2');

      store.gate = Completer();
      store.working = false;
      final failing = expectLater(
        s.addPaired(
          PairedDevice(publicKey: 'k', name: 'X', since: DateTime(2027)),
        ),
        throwsStateError,
      );
      await pumpEventQueue();
      final waitingAfterError = s.flush();
      store.gate!.complete();
      await Future.wait([failing, waitingAfterError]);
    });
  });

  test(
    'el bloqueo y las credenciales persisten; quitarlas desbloquea',
    () async {
      final s = await load();
      final d = PairedDevice(publicKey: 'k', name: 'X', since: DateTime(2027));
      await s.addPaired(d);
      await s.setLogin(
        LoginCredentials.create((
          user: 'Ana',
          password: 'correcta-1',
          deviceId: s.deviceId,
        )),
      );
      await s.lockDevice('k');
      var again = await load();
      expect(again.login!.user, 'Ana');
      expect(again.isLocked('k'), isTrue);
      expect(await plain(), isEmpty);

      // Volver a emparejar exige estar frente al equipo.
      await again.addPaired(d);
      expect((await load()).isLocked('k'), isFalse);

      await again.lockDevice('k');
      await again.setLogin(null);
      again = await load();
      expect(again.login, isNull);
      expect(again.isLocked('k'), isFalse);
    },
  );

  test('credenciales dañadas no impiden abrir ni desbloquean', () async {
    final s = await load();
    await s.lockDevice('k');
    store.data['login'] = '{"user":"a"}';
    final again = await load();
    expect(again.login, isNull);
    expect(again.isLocked('k'), isTrue);
  });
}
