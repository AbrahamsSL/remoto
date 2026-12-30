@TestOn('linux')
library;

import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/core/tray_controller.dart';
import 'package:remoto/core/tray_linux.dart';

/// Bandeja simulada: anota quién se registra.
class FakeWatcher extends DBusObject {
  FakeWatcher({this.hasHost = true})
    : super(DBusObjectPath('/StatusNotifierWatcher'));
  final bool hasHost;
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
}
