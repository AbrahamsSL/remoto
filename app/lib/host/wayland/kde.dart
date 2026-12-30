import 'dart:async';

import 'package:dbus/dbus.dart';

/// Lo que KDE Plasma no informa por el portal.
class KdeDesktop {
  KdeDesktop._(this.wheelUnit);

  /// Cuánto equivale un paso de rueda. Hasta Plasma 6.7 el portal de KDE toma
  /// los pasos como píxeles, y un paso de rueda son 15.
  final int wheelUnit;

  /// Distribución de teclado activa, según el orden en que se configuraron.
  int layout = 0;
  StreamSubscription<DBusSignal>? _changes;

  /// `null` si el escritorio no es KDE.
  static Future<KdeDesktop?> connect(DBusClient bus) async {
    final String info;
    try {
      final r = await DBusRemoteObject(
        bus,
        name: 'org.kde.KWin',
        path: DBusObjectPath('/KWin'),
      ).callMethod('org.kde.KWin', 'supportInformation', []);
      info = r.values.first.asString();
    } on Exception {
      return null;
    }
    final kde = KdeDesktop._(wheelUnitFor(info));
    final layouts = DBusRemoteObject(
      bus,
      name: 'org.kde.keyboard',
      path: DBusObjectPath('/Layouts'),
    );
    const interface = 'org.kde.KeyboardLayouts';
    kde._changes = DBusRemoteObjectSignalStream(
      object: layouts,
      interface: interface,
      name: 'layoutChanged',
    ).listen((s) => kde.layout = s.values.first.asUint32());
    try {
      final r = await layouts.callMethod(interface, 'getLayout', []);
      kde.layout = r.values.first.asUint32();
    } on Exception {
      // Con una sola distribución el servicio puede no existir.
    }
    return kde;
  }

  static int wheelUnitFor(String supportInformation) {
    final v = RegExp(r'KWin version: (\d+)\.(\d+)\.(\d+)')
        .firstMatch(supportInformation);
    if (v == null) return 1;
    final [major, minor, patch] = [
      for (var i = 1; i <= 3; i++) int.parse(v[i]!),
    ];
    // Los 6.7.80 en adelante son versiones previas de 6.8.
    final fixed = (major, minor) == (6, 7)
        ? patch >= 80
        : major > 6 || major == 6 && minor >= 8;
    return fixed ? 1 : 15;
  }

  Future<void> close() async => _changes?.cancel();
}
