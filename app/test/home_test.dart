@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/core/settings.dart';
import 'package:remoto/host/host_service.dart';
import 'package:remoto/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'input_test.dart' show FakeInjector;
import 'settings_test.dart' show FakeStore;

void main() {
  testWidgets('olvidar un equipo pide confirmación', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load(store: FakeStore());
    await settings.saveDevice(
      const SavedDevice(id: '123456789', name: 'Mi PC', hostKey: 'k'),
    );
    final host = HostService(settings, injector: FakeInjector());
    addTearDown(host.dispose);
    await tester.pumpWidget(RemotoApp(settings: settings, host: host));

    Future<void> answer(String button) async {
      await tester.tap(find.byTooltip('Olvidar Mi PC'));
      await tester.pumpAndSettle();
      expect(settings.devices, hasLength(1));
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
    }

    await answer('Cancelar');
    expect(settings.devices, hasLength(1));
    await answer('Olvidar');
    expect(settings.devices, isEmpty);
    expect(find.text('Mi PC'), findsNothing);
  });

  testWidgets(
      'olvidar muestra el nombre, conserva otros equipos y no borra al descartar',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load(store: FakeStore());
    await settings.saveDevice(
      const SavedDevice(id: '111111111', name: 'PC Oficina', accessKey: 'AAAA1111BBBB'),
    );
    await settings.saveDevice(
      const SavedDevice(id: '222222222', name: 'PC Casa', hostKey: 'k2'),
    );
    final host = HostService(settings, injector: FakeInjector());
    addTearDown(host.dispose);
    await tester.pumpWidget(RemotoApp(settings: settings, host: host));

    // Abrir diálogo y descartarlo tocando fuera no debe olvidar nada.
    await tester.tap(find.byTooltip('Olvidar PC Oficina'));
    await tester.pumpAndSettle();
    expect(find.textContaining('PC Oficina'), findsWidgets);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(settings.devices, hasLength(2));

    // Confirmar solo sobre "PC Oficina" mantiene intacto "PC Casa".
    await tester.tap(find.byTooltip('Olvidar PC Oficina'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Olvidar'));
    await tester.pumpAndSettle();

    expect(settings.devices, hasLength(1));
    expect(settings.devices.single.name, 'PC Casa');
    expect(find.text('PC Casa'), findsOneWidget);
    expect(find.text('PC Oficina'), findsNothing);
  });

  testWidgets('registro de conexiones muestra desconexiones y permite limpiar', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'hosting': true});
    final settings = await Settings.load(store: FakeStore());
    final host = HostService(settings, injector: FakeInjector());
    addTearDown(host.dispose);
    host.recordDisconnect('Celular', 'drop');
    host.recordDisconnect('Tablet', 'manual');

    await tester.pumpWidget(RemotoApp(settings: settings, host: host));
    await tester.pumpAndSettle();

    final btn = find.text('Registro de conexiones (2)');
    expect(btn, findsOneWidget);
    await tester.ensureVisible(btn);
    await tester.tap(btn);
    await tester.pumpAndSettle();

    expect(find.text('Corte de red'), findsOneWidget);
    expect(find.text('Desconectado desde este equipo'), findsOneWidget);

    await tester.tap(find.text('Limpiar'));
    await tester.pumpAndSettle();
    expect(host.disconnectLog, isEmpty);
    expect(find.textContaining('Registro de conexiones'), findsNothing);
  });
}
