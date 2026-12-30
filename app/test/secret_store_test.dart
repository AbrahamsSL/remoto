import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/core/secrets/secret_store.dart';
import 'package:remoto/main.dart';

void main() {
  testWidgets('en Android un error de lectura no borra los datos', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final calls = <MethodCall>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      throw PlatformException(code: 'Exception', message: 'BadPadding');
    });
    final store = SecretStore.platform();
    await expectLater(
      store.read('identity'),
      throwsA(isA<PlatformException>()),
    );
    await expectLater(
      store.write('identity', 'x'),
      throwsA(isA<PlatformException>()),
    );
    expect(calls.map((c) => c.method), ['read', 'write']);
    for (final c in calls) {
      expect(((c.arguments as Map)['options'] as Map)['resetOnError'], 'false');
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('el aviso dice qué hacer en cada sistema', (t) async {
    for (final (platform, text) in [
      (TargetPlatform.android, 'borra los datos de Remoto'),
      (TargetPlatform.iOS, 'Reinicia el dispositivo'),
      (TargetPlatform.linux, 'Desbloquéalo'),
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      await t.pumpWidget(LockedApp(key: UniqueKey()));
      expect(find.textContaining(text), findsOneWidget);
      expect(find.text('Reintentar'), findsOneWidget);
    }
    debugDefaultTargetPlatformOverride = null;
  });
}
