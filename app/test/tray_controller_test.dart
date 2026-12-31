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
  Completer<void>? writeGate;
  @override
  Future<String?> read(String key) async => _data[key];
  @override
  Future<void> write(String key, String value) async {
    await writeGate?.future;
    _data[key] = value;
  }

  @override
  Future<void> delete(String key) async => _data.remove(key);
}

class _FakeWindow implements WindowDriver {
  _FakeWindow({this.log});

  final List<String>? log;
  bool hideOnClose = false;
  int showCalls = 0;
  int exitCalls = 0;

  @override
  Future<void> setHideOnClose(bool hide) async {
    hideOnClose = hide;
    log?.add('hideOnClose:$hide');
  }

  @override
  Future<void> showWindow() async {
    showCalls++;
    log?.add('show');
  }

  @override
  Future<void> exitApp() async {
    exitCalls++;
    log?.add('exit');
  }
}

class _FakeTray implements TrayDriver {
  _FakeTray({required this.available, this.log});

  final bool available;
  final List<String>? log;
  ValueChanged<bool>? onAvailable;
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
    required ValueChanged<bool> onAvailable,
  }) async {
    this.onAvailable = onAvailable;
    this.onOpen = onOpen;
    this.onDisconnect = onDisconnect;
    this.onQuit = onQuit;
    return available;
  }

  @override
  Future<void> update(TrayState state) async => updates.add(state);

  @override
  Future<void> dispose() async {
    disposeCalls++;
    log?.add('tray.dispose');
  }
}

class _TestHostService extends HostService {
  _TestHostService(super.settings, {this.log}) : super(audioReady: () => true);

  final List<String>? log;
  String? fakeViewer;
  int disconnectCalls = 0;
  int shutdownCalls = 0;
  Completer<void>? shutdownGate;
  bool failShutdown = false;

  @override
  String? get connectedTo => fakeViewer;

  @override
  void disconnectViewer() {
    disconnectCalls++;
    fakeViewer = null;
    notifyListeners();
  }

  @override
  Future<void> shutdown() async {
    shutdownCalls++;
    log?.add('host.shutdown:start');
    if (failShutdown) throw StateError('fallo al cerrar');
    await shutdownGate?.future;
    await super.shutdown();
    log?.add('host.shutdown:done');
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

  test(
    'Con hosting activo y bandeja disponible, cerrar oculta la ventana',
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

      await controller.dispose();
      host.dispose();
    },
  );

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

    host.dispose();
  });

  test(
    'Sin soporte de bandeja en el escritorio, cerrar nunca oculta la app',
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

      host.dispose();
    },
  );

  test(
    'Salir desde el menú termina de verdad aunque hosting esté activo',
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
    },
  );

  test(
    'Una solicitud entrante o de emparejamiento vuelve a mostrar la ventana',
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
    },
  );

  test('El ícono ARGB de Linux cambia cuando hay control activo', () {
    final idle = buildTrayIconArgb(active: false);
    final active = buildTrayIconArgb(active: true);
    expect(idle.length, 22 * 22 * 4);
    expect(active.length, 22 * 22 * 4);
    expect(active, isNot(equals(idle)));
  });

  test(
    'Salir espera a cerrar sesiones y guardar ajustes antes de terminar',
    () async {
      SharedPreferences.setMockInitialValues({'hosting': true});
      final store = _MemStore();
      final settings = await Settings.load(store: store);
      final log = <String>[];
      final host = _TestHostService(settings, log: log)
        ..shutdownGate = Completer<void>();
      final window = _FakeWindow(log: log);
      final tray = _FakeTray(available: true, log: log);
      final controller = TrayController(
        settings: settings,
        host: host,
        window: window,
        tray: tray,
      );

      await controller.start();
      log.clear();

      store.writeGate = Completer<void>();
      final writing = settings.writePortalToken('tok-nuevo');
      final quitting = controller.quit();
      await pumpEventQueue();

      expect(host.shutdownCalls, 1);
      expect(tray.disposeCalls, 0);
      expect(window.exitCalls, 0);

      host.shutdownGate!.complete();
      await pumpEventQueue();
      expect(tray.disposeCalls, 0);
      expect(window.exitCalls, 0);

      store.writeGate!.complete();
      await Future.wait([writing, quitting]);

      expect(store._data['portal_token'], 'tok-nuevo');
      expect(window.hideOnClose, isFalse);
      expect(tray.disposeCalls, 1);
      expect(window.exitCalls, 1);
      expect(log, [
        'host.shutdown:start',
        'host.shutdown:done',
        'hideOnClose:false',
        'tray.dispose',
        'exit',
      ]);

      host.dispose();
    },
  );

  test('Salir termina la app aunque falle el cierre de sesiones', () async {
    final (settings, host) = await createDeps(hosting: true);
    host.failShutdown = true;
    final window = _FakeWindow();
    final tray = _FakeTray(available: true);
    final controller = TrayController(
      settings: settings,
      host: host,
      window: window,
      tray: tray,
    );

    await controller.start();
    await controller.quit();

    expect(host.shutdownCalls, 1);
    expect(window.hideOnClose, isFalse);
    expect(tray.disposeCalls, 1);
    expect(window.exitCalls, 1);

    host.dispose();
  });

  test('si la bandeja aparece después, cerrar pasa a ocultar', () async {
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
    expect(window.hideOnClose, isFalse);
    expect(tray.updates, isEmpty);

    tray.onAvailable!(true);
    await pumpEventQueue();
    expect(window.hideOnClose, isTrue);
    expect(tray.updates, hasLength(1));

    // Reiniciada: el ícono nuevo recibe el estado otra vez.
    tray.onAvailable!(true);
    await pumpEventQueue();
    expect(tray.updates, hasLength(2));

    tray.onAvailable!(false);
    await pumpEventQueue();
    expect(window.hideOnClose, isFalse);

    await controller.dispose();
    host.dispose();
  });
}
