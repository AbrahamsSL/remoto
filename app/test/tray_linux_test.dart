@TestOn('linux')
library;

import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/core/tray_controller.dart';
import 'package:remoto/core/tray_linux.dart';

/// Bandeja simulada: anota quién se registra.
class FakeWatcher extends DBusObject {
  FakeWatcher({required this.hasHost})
    : super(DBusObjectPath('/StatusNotifierWatcher'));
  bool hasHost;
  String? item;

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async =>
      DBusGetPropertyResponse(DBusBoolean(hasHost));

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    item = call.sender;
    return DBusMethodSuccessResponse();
  }
}

void main() {
  late DBusClient desktop;
  late DBusAddress address;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('bandeja');
    final server = DBusServer();
    address = await server.listenAddress(
      DBusAddress.unix(path: '${dir.path}/bus'),
    );
    desktop = DBusClient(address);
    addTearDown(() async {
      await desktop.close();
      await server.close();
      await dir.delete(recursive: true);
    });
  });

  Future<FakeWatcher> watcher({bool hasHost = true}) async {
    final w = FakeWatcher(hasHost: hasHost);
    await desktop.registerObject(w);
    await desktop.requestName('org.kde.StatusNotifierWatcher');
    return w;
  }

  Future<(LinuxTrayDriver, bool)> tray(List<String> log) async {
    final bus = DBusClient(address);
    final t = LinuxTrayDriver(bus: bus);
    final ok = await t.init(
      onOpen: () => log.add('abrir'),
      onDisconnect: () => log.add('desconectar'),
      onQuit: () => log.add('salir'),
      onAvailable: (v) => log.add('bandeja:$v'),
    );
    addTearDown(() async {
      await t.dispose();
      await bus.close();
    });
    return (t, ok);
  }

  test('sin bandeja, o sin quien la muestre, lo informa', () async {
    expect((await tray([])).$2, isFalse);
    await watcher(hasHost: false);
    expect((await tray([])).$2, isFalse);
  });

  test('el escritorio puede leer el menú y usar cada opción', () async {
    final log = <String>[];
    final w = await watcher();
    final (t, ok) = await tray(log);
    expect(ok, isTrue);
    final menu = DBusRemoteObject(
      desktop,
      name: w.item!,
      path: DBusObjectPath('/MenuBar'),
    );
    const iface = 'com.canonical.dbusmenu';

    // Como lo lee KDE: cada opción es un variant con (ia{sv}av) adentro.
    Future<Map<String, int>> options() async {
      final r = await menu.callMethod(iface, 'GetLayout', [
        const DBusInt32(0),
        const DBusInt32(-1),
        DBusArray.string(const []),
      ], replySignature: DBusSignature('u(ia{sv}av)'));
      return {
        for (final child in r.values[1].asStruct()[2].asVariantArray())
          child.asStruct()[1].asStringVariantDict()['label']!.asString(): child
              .asStruct()[0]
              .asInt32(),
      };
    }

    expect((await options()).keys, ['Abrir Remoto', 'Salir']);
    await t.update(const TrayState(tooltip: 'x', hasViewer: true));
    final all = await options();
    expect(all.keys, ['Abrir Remoto', 'Desconectar', 'Salir']);
    for (final id in all.values) {
      await menu.callMethod(iface, 'Event', [
        DBusInt32(id),
        const DBusString('clicked'),
        const DBusVariant(DBusString('')),
        const DBusUint32(0),
      ]);
    }
    expect(log, ['abrir', 'desconectar', 'salir']);
  });

  Future<void> until(bool Function() ready) async {
    for (var i = 0; !ready(); i++) {
      if (i > 150) fail('no ocurrió a tiempo');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test('se registra si la bandeja aparece después que la app', () async {
    final log = <String>[];
    expect((await tray(log)).$2, isFalse);
    final w = await watcher(hasHost: false);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(w.item, isNull);
    // Al iniciar sesión, quien muestra los íconos llega al último.
    w.hasHost = true;
    await w.emitSignal(
      'org.kde.StatusNotifierWatcher',
      'StatusNotifierHostRegistered',
    );
    await until(() => w.item != null && log.isNotEmpty);
    expect(log, ['bandeja:true']);
  });

  test('se vuelve a registrar si la bandeja se reinicia', () async {
    final log = <String>[];
    final w = await watcher();
    expect((await tray(log)).$2, isTrue);
    expect(w.item, isNotNull);
    w.item = null;
    await desktop.releaseName('org.kde.StatusNotifierWatcher');
    await until(() => log.isNotEmpty);
    expect(log, ['bandeja:false']);
    await desktop.requestName('org.kde.StatusNotifierWatcher');
    await until(() => w.item != null && log.length > 1);
    expect(log, ['bandeja:false', 'bandeja:true']);
  });
}
