import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

import 'tray_controller.dart';

/// Ícono de bandeja nativo en Linux mediante D-Bus (StatusNotifierItem +
/// DBusMenu), sin dependencias nativas extra. Compatible con KDE Wayland.
class LinuxTrayDriver implements TrayDriver {
  LinuxTrayDriver({DBusClient? bus}) : _customBus = bus;

  final DBusClient? _customBus;
  DBusClient? _bus;
  bool _ownsBus = false;

  _RemotoStatusNotifierItem? _item;
  _RemotoDBusMenu? _menu;
  bool _registered = false;
  bool _disposed = false;
  final _subscriptions = <StreamSubscription<Object?>>[];

  static const _watcherName = 'org.kde.StatusNotifierWatcher';
  static const _watcherPath = '/StatusNotifierWatcher';
  static const _watcherIface = 'org.kde.StatusNotifierWatcher';
  static const _itemPath = '/StatusNotifierItem';

  @override
  Future<bool> init({
    required VoidCallback onOpen,
    required VoidCallback onDisconnect,
    required VoidCallback onQuit,
    required ValueChanged<bool> onAvailable,
  }) async {
    final bus = _customBus ?? DBusClient.session();
    _bus = bus;
    _ownsBus = _customBus == null;
    try {
      _menu = _RemotoDBusMenu(
        onOpen: onOpen,
        onDisconnect: onDisconnect,
        onQuit: onQuit,
      );
      _item = _RemotoStatusNotifierItem(onActivate: onOpen);
      await bus.registerObject(_menu!);
      await bus.registerObject(_item!);
    } catch (_) {
      await dispose();
      return false;
    }

    // La bandeja puede aparecer después que la app, o reiniciarse y olvidar
    // los íconos. Se escucha antes de mirar, para no perder el cambio.
    var initialized = false;
    Future<void> check() async {
      final before = _registered;
      final now = await _inTurn(_register);
      if (initialized && !_disposed && (now || before)) onAvailable(now);
    }

    _subscriptions
      ..add(
        bus.nameOwnerChanged.where((e) => e.name == _watcherName).listen((e) {
          _generation++;
          unawaited(check());
        }, onError: (Object _) {}),
      )
      ..add(
        DBusSignalStream(
          bus,
          interface: _watcherIface,
          name: 'StatusNotifierHostRegistered',
        ).listen((_) {
          if (!_registered) unawaited(check());
        }, onError: (Object _) {}),
      );
    final ok = await _inTurn(_register);
    initialized = true;
    return ok;
  }

  /// Aumenta cada vez que la bandeja cambia de dueño.
  int _generation = 0;
  int? _registeredWith;
  Future<bool> _turn = Future.value(false);

  Future<bool> _inTurn(Future<bool> Function() action) =>
      _turn = _turn.then((_) => action(), onError: (Object _) => action());

  /// Se anuncia ante la bandeja, si hay una con quien la muestre.
  Future<bool> _register() async {
    final bus = _bus;
    if (bus == null || _disposed) return _registered = false;
    final generation = _generation;
    if (_registered && _registeredWith == generation) return true;
    final watcher = DBusRemoteObject(
      bus,
      name: _watcherName,
      path: DBusObjectPath(_watcherPath),
    );
    try {
      final hasHost = await watcher.getProperty(
        _watcherIface,
        'IsStatusNotifierHostRegistered',
      );
      if (hasHost is! DBusBoolean || !hasHost.value) {
        return _registered = false;
      }
      await watcher.callMethod(_watcherIface, 'RegisterStatusNotifierItem', [
        const DBusString(_itemPath),
      ]);
      _registeredWith = generation;
      return _registered = true;
    } catch (_) {
      return _registered = false;
    }
  }

  @override
  Future<void> update(TrayState state) async {
    // También sin bandeja: así el ícono aparece con el estado al día.
    _item?.updateState(state);
    _menu?.updateHasViewer(state.hasViewer);
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _registered = false;
    for (final s in _subscriptions) {
      await s.cancel();
    }
    _subscriptions.clear();
    final bus = _bus;
    _bus = null;
    if (bus != null) {
      try {
        if (_item != null) await bus.unregisterObject(_item!);
      } catch (_) {}
      try {
        if (_menu != null) await bus.unregisterObject(_menu!);
      } catch (_) {}
      if (_ownsBus) {
        try {
          await bus.close();
        } catch (_) {}
      }
    }
    _item = null;
    _menu = null;
  }
}

/// Genera un ícono ARGB32 (big-endian) de 22×22 con el color base `#0B6E6E`.
/// Si [active] es `true`, dibuja un indicador brillante en la esquina inferior
/// derecha para señalar que alguien está controlando el equipo.
Uint8List buildTrayIconArgb({required bool active, int size = 22}) {
  final data = Uint8List(size * size * 4);
  void setPx(int x, int y, int a, int r, int g, int b) {
    if (x < 0 || y < 0 || x >= size || y >= size) return;
    final i = (y * size + x) * 4;
    data[i] = a;
    data[i + 1] = r;
    data[i + 2] = g;
    data[i + 3] = b;
  }

  final cx = (size - 1) / 2.0;
  final cy = (size - 1) / 2.0;
  final radius = size / 2.0 - 1.0;

  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final dx = x - cx;
      final dy = y - cy;
      if (dx * dx + dy * dy <= radius * radius) {
        // Fondo circular #0B6E6E
        setPx(x, y, 255, 0x0B, 0x6E, 0x6E);
      }
    }
  }

  // Pantalla estilizada en blanco al centro.
  for (var y = 6; y <= 13; y++) {
    for (var x = 5; x <= 16; x++) {
      final border = y == 6 || y == 13 || x == 5 || x == 16;
      if (border) setPx(x, y, 255, 255, 255, 255);
    }
  }
  // Base del monitor.
  for (var x = 8; x <= 13; x++) {
    setPx(x, 15, 255, 255, 255, 255);
  }
  setPx(10, 14, 255, 255, 255, 255);
  setPx(11, 14, 255, 255, 255, 255);

  if (active) {
    // Punto indicador verde brillante cuando hay alguien conectado.
    for (var y = 13; y <= 20; y++) {
      for (var x = 13; x <= 20; x++) {
        final dx = x - 16.5;
        final dy = y - 16.5;
        final d2 = dx * dx + dy * dy;
        if (d2 <= 6.25) {
          setPx(x, y, 255, 0x22, 0xC5, 0x5E);
        } else if (d2 <= 10.5) {
          setPx(x, y, 255, 0x06, 0x3A, 0x3A);
        }
      }
    }
  }

  return data;
}

class _RemotoStatusNotifierItem extends DBusObject {
  _RemotoStatusNotifierItem({required this.onActivate})
    : super(DBusObjectPath('/StatusNotifierItem'));

  static const _iface = 'org.kde.StatusNotifierItem';

  final VoidCallback onActivate;
  TrayState _state = const TrayState(tooltip: 'Remoto', hasViewer: false);
  late final Uint8List _idleIcon = buildTrayIconArgb(active: false);
  late final Uint8List _activeIcon = buildTrayIconArgb(active: true);

  void updateState(TrayState next) {
    final prev = _state;
    _state = next;
    if (prev.tooltip != next.tooltip) {
      emitSignal(_iface, 'NewTitle');
      emitSignal(_iface, 'NewToolTip');
    }
    if (prev.hasViewer != next.hasViewer) {
      emitSignal(_iface, 'NewIcon');
      emitSignal(_iface, 'NewStatus', [
        DBusString(next.hasViewer ? 'NeedsAttention' : 'Active'),
      ]);
    }
  }

  DBusValue _pixmapValue(Uint8List argb) => DBusArray(DBusSignature('(iiay)'), [
    DBusStruct([
      const DBusInt32(22),
      const DBusInt32(22),
      DBusArray.byte(argb),
    ]),
  ]);

  DBusValue _tooltipValue() => DBusStruct([
    const DBusString(''),
    DBusArray(DBusSignature('(iiay)'), const []),
    DBusString(_state.tooltip),
    DBusString(
      _state.hasViewer
          ? 'Haz clic para abrir Remoto o usa el menú para desconectar.'
          : 'Control remoto',
    ),
  ]);

  Map<String, DBusValue> _allProps() => {
    'Category': const DBusString('ApplicationStatus'),
    'Id': const DBusString('cl.remoto.remoto'),
    'Title': DBusString(_state.tooltip),
    'Status': DBusString(_state.hasViewer ? 'NeedsAttention' : 'Active'),
    'WindowId': const DBusUint32(0),
    'IconName': const DBusString(''),
    'IconPixmap': _pixmapValue(_state.hasViewer ? _activeIcon : _idleIcon),
    'OverlayIconName': const DBusString(''),
    'OverlayIconPixmap': DBusArray(DBusSignature('(iiay)'), const []),
    'AttentionIconName': const DBusString(''),
    'AttentionIconPixmap': _pixmapValue(_activeIcon),
    'AttentionMovieName': const DBusString(''),
    'ToolTip': _tooltipValue(),
    'ItemIsMenu': const DBusBoolean(false),
    'Menu': DBusObjectPath('/MenuBar'),
  };

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    if (interface != _iface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    final value = _allProps()[name];
    if (value == null) return DBusMethodErrorResponse.unknownProperty();
    return DBusGetPropertyResponse(value);
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async {
    if (interface != _iface) return DBusGetAllPropertiesResponse({});
    return DBusGetAllPropertiesResponse(_allProps());
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) async {
    if (methodCall.interface != _iface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    switch (methodCall.name) {
      case 'Activate':
      case 'SecondaryActivate':
        onActivate();
        return DBusMethodSuccessResponse();
      case 'ContextMenu':
      case 'Scroll':
        return DBusMethodSuccessResponse();
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
  }
}

class _RemotoDBusMenu extends DBusObject {
  _RemotoDBusMenu({
    required this.onOpen,
    required this.onDisconnect,
    required this.onQuit,
  }) : super(DBusObjectPath('/MenuBar'));

  static const _iface = 'com.canonical.dbusmenu';
  static const _idOpen = 1;
  static const _idDisconnect = 2;
  static const _idQuit = 3;

  final VoidCallback onOpen;
  final VoidCallback onDisconnect;
  final VoidCallback onQuit;

  bool _hasViewer = false;
  int _revision = 1;

  void updateHasViewer(bool hasViewer) {
    if (_hasViewer == hasViewer) return;
    _hasViewer = hasViewer;
    _revision++;
    emitSignal(_iface, 'LayoutUpdated', [
      DBusUint32(_revision),
      const DBusInt32(0),
    ]);
  }

  // Sin DBusVariant: DBusArray.variant ya envuelve cada opción.
  DBusStruct _item(int id, String label) => DBusStruct([
    DBusInt32(id),
    DBusDict.stringVariant({
      'label': DBusString(label),
      'enabled': const DBusBoolean(true),
      'visible': const DBusBoolean(true),
    }),
    DBusArray.variant(const []),
  ]);

  DBusStruct _layout(int parentId) {
    if (parentId != 0) {
      return DBusStruct([
        DBusInt32(parentId),
        DBusDict.stringVariant(const {}),
        DBusArray.variant(const []),
      ]);
    }
    final children = <DBusValue>[
      _item(_idOpen, 'Abrir Remoto'),
      if (_hasViewer) _item(_idDisconnect, 'Desconectar'),
      _item(_idQuit, 'Salir'),
    ];
    return DBusStruct([
      const DBusInt32(0),
      DBusDict.stringVariant(const {'children-display': DBusString('submenu')}),
      DBusArray.variant(children),
    ]);
  }

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    if (interface != _iface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    return switch (name) {
      'Version' => DBusGetPropertyResponse(const DBusUint32(3)),
      'TextDirection' => DBusGetPropertyResponse(const DBusString('ltr')),
      'Status' => DBusGetPropertyResponse(const DBusString('normal')),
      'IconThemePath' => DBusGetPropertyResponse(DBusArray.string(const [])),
      _ => DBusMethodErrorResponse.unknownProperty(),
    };
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async {
    if (interface != _iface) return DBusGetAllPropertiesResponse({});
    return DBusGetAllPropertiesResponse({
      'Version': const DBusUint32(3),
      'TextDirection': const DBusString('ltr'),
      'Status': const DBusString('normal'),
      'IconThemePath': DBusArray.string(const []),
    });
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) async {
    if (methodCall.interface != _iface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    switch (methodCall.name) {
      case 'GetLayout':
        final parentId = methodCall.values.isNotEmpty
            ? (methodCall.values.first as DBusInt32).value
            : 0;
        return DBusMethodSuccessResponse([
          DBusUint32(_revision),
          _layout(parentId),
        ]);
      case 'GetGroupProperties':
        final ids = methodCall.values.isNotEmpty
            ? (methodCall.values.first as DBusArray).children
                  .map((e) => (e as DBusInt32).value)
                  .toList()
            : <int>[];
        final entries = <DBusValue>[];
        for (final id in ids) {
          final label = switch (id) {
            _idOpen => 'Abrir Remoto',
            _idDisconnect when _hasViewer => 'Desconectar',
            _idQuit => 'Salir',
            _ => null,
          };
          if (label != null) {
            entries.add(
              DBusStruct([
                DBusInt32(id),
                DBusDict.stringVariant({
                  'label': DBusString(label),
                  'enabled': const DBusBoolean(true),
                  'visible': const DBusBoolean(true),
                }),
              ]),
            );
          }
        }
        return DBusMethodSuccessResponse([
          DBusArray(DBusSignature('(ia{sv})'), entries),
        ]);
      case 'AboutToShow':
        return DBusMethodSuccessResponse([const DBusBoolean(false)]);
      case 'Event':
        if (methodCall.values.length >= 2) {
          final id = (methodCall.values[0] as DBusInt32).value;
          final eventId = (methodCall.values[1] as DBusString).value;
          if (eventId == 'clicked') {
            switch (id) {
              case _idOpen:
                onOpen();
              case _idDisconnect:
                onDisconnect();
              case _idQuit:
                onQuit();
            }
          }
        }
        return DBusMethodSuccessResponse();
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
  }
}
