import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/core/secrets/secret_store.dart';
import 'package:remoto/core/settings.dart';
import 'package:remoto/core/tray_controller.dart';
import 'package:remoto/core/tray_linux.dart';
import 'package:remoto/host/host_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemStore implements SecretStore {
  final _data = <String, String>{};
  @override
  Future<String?> read(String key) async => _data[key];
  @override
  Future<void> write(String key, String value) async => _data[key] = value;
  @override
  Future<void> delete(String key) async => _data.remove(key);
}

class _FakeWindow implements WindowDriver {
  bool hideOnClose = false;
  int showCalls = 0;
  int hideCalls = 0;
  int exitCalls = 0;

  @override
  Future<void> setHideOnClose(bool hide) async => hideOnClose = hide;

  @override
  Future<void> showWindow() async => showCalls++;

  @override
  Future<void> hideWindow() async => hideCalls++;

  @override
  Future<void> exitApp() async => exitCalls++;
}

class _FakeTray implements TrayDriver {
  _FakeTray({required this.available});

  final bool available;
  VoidCallback? onOpen;
  VoidCallback? onDisconnect;
  VoidCallback? onQuit;
  final updates = <TrayState>[];
  int disposeCalls = 0;

  @override
  Future<bool> init({
    required VoidCallback onOpen,
    required VoidCallback onDisconnect,
    required VoidCallback onQuit,
  }) async {
    this.onOpen = onOpen;
    this.onDisconnect = onDisconnect;
    this.onQuit = onQuit;
    return available;
  }

  @override
  Future<void> update(TrayState state) async => updates.add(state);

  @override
  Future<void> dispose() async => disposeCalls++;
}

class _TestHostService extends HostService {
  _TestHostService(super.settings) : super(audioReady: () => true);

  String? fakeViewer;
  int disconnectCalls = 0;

  @override
  String? get connectedTo => fakeViewer;

  @override
  void disconnectViewer() {
    disconnectCalls++;
    fakeViewer = null;
    notifyListeners();
  }

  void setViewer(String? name) {
    fakeViewer = name;
    notifyListeners();
  }

  void setPendingRequest(PendingRequest? req) {
    pending = req;
    notifyListeners();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(Settings, _TestHostService)> createDeps({
    bool hosting = false,
  }) async {
    SharedPreferences.setMockInitialValues({'hosting': hosting});
    final settings = await Settings.load(store: _MemStore());
    final host = _TestHostService(settings);
    return (settings, host);
  }

  test('Con hosting activo y bandeja disponible, cerrar oculta la ventana',
      () async {
    final (settings, host) = await createDeps(hosting: true);
    final window = _FakeWindow();
    final tray = _FakeTray(available: true);
    final controller = TrayController(
      settings: settings,
      host: host,
      window: window,
      tray: tray,
    );

    await controller.start();
    expect(controller.shouldHideOnClose, isTrue);
    expect(window.hideOnClose, isTrue);

    await controller.handleCloseRequest();
    expect(window.hideCalls, 1);
    expect(window.exitCalls, 0);

    await controller.dispose();
    host.dispose();
  });

  test('Con hosting apagado, cerrar termina la app', () async {
    final (settings, host) = await createDeps(hosting: false);
    final window = _FakeWindow();
    final tray = _FakeTray(available: true);
    final controller = TrayController(
      settings: settings,
      host: host,
      window: window,
      tray: tray,
    );

    await controller.start();
    expect(controller.shouldHideOnClose, isFalse);
    expect(window.hideOnClose, isFalse);

    await controller.handleCloseRequest();
    expect(window.hideCalls, 0);
    expect(window.exitCalls, 1);
    expect(tray.disposeCalls, 1);

    host.dispose();
  });

  test('Sin soporte de bandeja en el escritorio, cerrar nunca oculta la app',
      () async {
    final (settings, host) = await createDeps(hosting: true);
    final window = _FakeWindow();
    final tray = _FakeTray(available: false);
    final controller = TrayController(
      settings: settings,
      host: host,
      window: window,
      tray: tray,
    );

    await controller.start();
    expect(controller.trayAvailable, isFalse);
    expect(controller.shouldHideOnClose, isFalse);
    expect(window.hideOnClose, isFalse);

    await controller.handleCloseRequest();
    expect(window.hideCalls, 0);
    expect(window.exitCalls, 1);

    host.dispose();
  });

  test('Salir desde el menú termina de verdad aunque hosting esté activo',
      () async {
    final (settings, host) = await createDeps(hosting: true);
    final window = _FakeWindow();
    final tray = _FakeTray(available: true);
    final controller = TrayController(
      settings: settings,
      host: host,
      window: window,
      tray: tray,
    );

    await controller.start();
    host.setViewer('Honor 600 Pro');
    await Future<void>.delayed(Duration.zero);

    expect(tray.updates.last.hasViewer, isTrue);
    expect(tray.updates.last.tooltip, contains('Honor 600 Pro'));

    // Abrir desde el menú muestra la ventana.
    tray.onOpen!.call();
    await Future<void>.delayed(Duration.zero);
    expect(window.showCalls, 1);

    // Desconectar desde el menú corta al viewer y actualiza el estado.
    tray.onDisconnect!.call();
    await Future<void>.delayed(Duration.zero);
    expect(host.disconnectCalls, 1);
    expect(tray.updates.last.hasViewer, isFalse);

    // Salir desactiva hideOnClose, limpia bandeja y termina.
    tray.onQuit!.call();
    await Future<void>.delayed(Duration.zero);
    expect(window.hideOnClose, isFalse);
    expect(tray.disposeCalls, 1);
    expect(window.exitCalls, 1);

    host.dispose();
  });

  test('Una solicitud entrante o de emparejamiento vuelve a mostrar la ventana',
      () async {
    final (settings, host) = await createDeps(hosting: true);
    final window = _FakeWindow();
    final tray = _FakeTray(available: true);
    final controller = TrayController(
      settings: settings,
      host: host,
      window: window,
      tray: tray,
    );

    await controller.start();
    expect(window.showCalls, 0);

    final c = Completer<bool>();
    host.setPendingRequest(
      PendingRequest('Honor 600 Pro', c, pairingCode: '123456'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(window.showCalls, 1);

    host.setPendingRequest(null);
    await Future<void>.delayed(Duration.zero);
    expect(window.showCalls, 1);

    await controller.dispose();
    host.dispose();
  });

  test('El ícono ARGB de Linux cambia cuando hay control activo', () {
    final idle = buildTrayIconArgb(active: false);
    final active = buildTrayIconArgb(active: true);
    expect(idle.length, 22 * 22 * 4);
    expect(active.length, 22 * 22 * 4);
    expect(active, isNot(equals(idle)));
  });
}
