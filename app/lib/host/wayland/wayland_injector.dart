import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
// El paquete no publica la clase con que envuelve las pistas nativas.
// ignore: implementation_imports
import 'package:flutter_webrtc/src/native/media_stream_impl.dart';

import '../../core/keys.dart';
import '../../core/settings.dart';
import '../capture.dart';
import '../input/injector.dart';
import 'kde.dart';
import 'keymap.dart';
import 'portal.dart';

/// Lo que hace linux/runner/wayland_channel.cc.
abstract interface class WaylandNative {
  Future<Keymap> keymap();

  /// Se queda con [pipeWire].
  Future<MediaStream> capture(ResourceHandle pipeWire, int node);
  Future<void> stop(MediaStream stream);

  /// Identificador de las capturas que se cortaron solas.
  Stream<String> get lost;
}

class _Channel implements WaylandNative {
  _Channel() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'lost') _lost.add(call.arguments as String);
    });
  }

  static const _channel = MethodChannel('cl.remoto/wayland');
  final _lost = StreamController<String>.broadcast();

  @override
  Stream<String> get lost => _lost.stream;

  @override
  Future<Keymap> keymap() async =>
      Keymap(await _channel.invokeMethod<Int32List>('keymap') ?? const []);

  @override
  Future<MediaStream> capture(ResourceHandle pipeWire, int node) async {
    RawSocket? socket;
    final String id;
    try {
      await WebRTC.initialize();
      final path = await _channel.invokeMethod<String>('listen');
      socket = await RawSocket.connect(
        InternetAddress(path!, type: InternetAddressType.unix),
        0,
      );
      socket.sendMessage(
        [
          SocketControlMessage.fromHandles([pipeWire]),
        ],
        [0],
      );
      id = (await _channel.invokeMethod<String>('start', node))!;
    } on Exception catch (e) {
      throw CaptureException('No se pudo recibir la pantalla: $e');
    } finally {
      // El código nativo tiene su propia copia.
      pipeWire.toFile().closeSync();
      await socket?.close();
    }
    return MediaStreamNative(id, 'local')..setMediaTracks(const [], [
      {'id': id, 'label': id, 'kind': 'video', 'enabled': true},
    ]);
  }

  @override
  Future<void> stop(MediaStream stream) async {
    await _channel.invokeMethod<void>('stop', stream.id);
    for (final t in stream.getTracks()) {
      await t.stop();
    }
    await stream.dispose();
  }
}

class _Tokens implements PortalTokenStore {
  _Tokens(this._settings);
  final Settings _settings;
  @override
  Future<String?> read() => _settings.readPortalToken();
  @override
  Future<void> write(String? token) => _settings.writePortalToken(token);
}

/// Controla un escritorio Wayland por xdg-desktop-portal, siempre con el
/// permiso del usuario.
class WaylandInjector extends Injector {
  WaylandInjector(this._bus, this._native, this._settings)
    : _tokens = _Tokens(_settings);

  WaylandInjector.system(Settings settings)
    : this(DBusClient.session(), _Channel(), settings);

  final DBusClient _bus;
  final WaylandNative _native;
  final Settings _settings;
  final PortalTokenStore _tokens;

  WaylandShare? _share;
  final _portals = <PortalSession>{};
  Future<void>? _closing;
  bool _available = false;

  /// El usuario autorizó sin dejar que se recuerde.
  bool _askEachTime = false;

  Future<bool> _checkAvailable() async =>
      _available = _available || await PortalSession.available(_bus);

  @override
  Future<String?> problem() async {
    final portal = _share?._portal;
    if (portal != null) {
      if (portal.canPoint && portal.canType) return null;
      return 'Al autorizar no se permitió usar el mouse o el teclado.';
    }
    if (!await _checkAvailable()) {
      return 'Este escritorio con Wayland no permite controlarlo a distancia. '
          'Instala xdg-desktop-portal con el complemento de tu escritorio '
          '(en KDE, xdg-desktop-portal-kde) y vuelve a iniciar sesión.';
    }
    if (_settings.hasPortalToken || _askEachTime) return null;
    return 'El escritorio pedirá permiso en esta pantalla al primer intento de '
        'conexión. Autorízalo ahora para poder entrar cuando no estés.';
  }

  @override
  String? get permissionAction => _available ? 'Autorizar' : null;

  @override
  Future<void> openPermissionSettings() async {
    if (_share != null || _closing != null) return;
    final portal = PortalSession.start(_bus, _tokens);
    _portals.add(portal);
    try {
      await portal.ready;
      await portal.close();
      _askEachTime = !_settings.hasPortalToken;
    } on PortalException catch (e) {
      debugPrint('No se autorizó: $e');
    } finally {
      _portals.remove(portal);
    }
  }

  @override
  Future<bool> get willAsk async => !_settings.hasPortalToken;

  @override
  Future<ScreenShare> openScreens({required Future<void> cancelled}) async {
    if (_closing != null) {
      throw const CaptureException('Cancelado.', code: 'portal_denied');
    }
    final portal = PortalSession.start(_bus, _tokens);
    _portals.add(portal);
    unawaited(cancelled.then((_) => portal.close()));
    try {
      try {
        await portal.ready;
      } on PortalException catch (e) {
        debugPrint('$e');
        throw CaptureException(
          '$e',
          code: switch (e.error) {
            PortalError.denied => 'portal_denied',
            PortalError.missing => 'portal_missing',
            PortalError.failed => 'capture',
          },
        );
      }
      if (_closing != null) {
        await portal.close();
        throw const CaptureException('Cancelado.', code: 'portal_denied');
      }
      try {
        final keymap = await _native.keymap();
        final kde = await KdeDesktop.connect(_bus);
        final share = WaylandShare._(
          portal,
          _native,
          keymap,
          kde,
          onClose: _forget,
        );
        _stream = portal.streams.first;
        return _share = share;
      } catch (_) {
        await portal.close();
        rethrow;
      }
    } finally {
      _portals.remove(portal);
    }
  }

  void _forget(WaylandShare share) {
    if (!identical(_share, share)) return;
    _share = null;
    _held.clear();
    _dx = _dy = 0;
  }

  PortalStream? _stream;
  final _held = <int>{};
  double _dx = 0, _dy = 0;

  @override
  void selectMonitor(String? sourceId) {
    for (final s in _share?._portal.streams ?? const <PortalStream>[]) {
      if ('${s.node}' == sourceId) _stream = s;
    }
  }

  @override
  void move(Offset position) => _share?._portal.move(_stream!, position);

  @override
  void button(int button, bool down) => _share?._portal.button(
    // BTN_LEFT, BTN_MIDDLE y BTN_RIGHT de evdev.
    const [0x110, 0x112, 0x111][button],
    down,
  );

  @override
  void scroll(double dx, double dy) {
    final share = _share;
    if (share == null) return;
    final unit = share._kde?.wheelUnit ?? 1;
    _dx += dx * unit;
    _dy += dy * unit;
    final sx = _dx.truncate(), sy = _dy.truncate();
    _dx -= sx;
    _dy -= sy;
    if (sy != 0) share._portal.wheel(sy, horizontal: false);
    if (sx != 0) share._portal.wheel(sx, horizontal: true);
  }

  @override
  void key(int hid, bool down) {
    final code = hidToX11KeyCode[hid];
    if (code == null || code < 8) return;
    // El escritorio repite solo las teclas sostenidas.
    if (down ? !_held.add(code) : !_held.remove(code)) return;
    _share?._portal.keycode(code - 8, down);
  }

  static final _shift = hidToX11KeyCode[hidShift]! - 8;
  static final _altGr = hidToX11KeyCode[hidAltGr]! - 8;

  @override
  void text(String text) {
    final share = _share;
    if (share == null) return;
    final portal = share._portal;
    final group = share._kde?.layout ?? 0;
    for (final rune in text.runes) {
      final strokes = share._keymap.strokes(rune, group: group);
      if (strokes == null) {
        // Fuera de la distribución: algunos escritorios saben escribirlo.
        final keysym = Keymap.keysymOf(rune);
        if (keysym == 0) continue;
        portal
          ..keysym(keysym, true)
          ..keysym(keysym, false);
        continue;
      }
      for (final s in strokes) {
        if (s.shift) portal.keycode(_shift, true);
        if (s.altGr) portal.keycode(_altGr, true);
        portal
          ..keycode(s.code, true)
          ..keycode(s.code, false);
        if (s.altGr) portal.keycode(_altGr, false);
        if (s.shift) portal.keycode(_shift, false);
      }
    }
  }

  @override
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    final share = _share;
    _share = null;
    if (share != null) await share.close();
    final portals = _portals.toList();
    for (final p in portals) {
      await p.close();
    }
    await Future.wait([for (final p in portals) p.ready.catchError((_) {})]);
    await _bus.close();
  }

  @override
  void dispose() {
    unawaited(close());
  }
}

class WaylandShare extends ScreenShare {
  WaylandShare._(
    this._portal,
    this._native,
    this._keymap,
    this._kde, {
    required this._onClose,
  }) : monitors = [
         for (final (i, s) in _portal.streams.indexed)
           Monitor(
             '${s.node}',
             _portal.streams.length == 1 ? 'Pantalla' : 'Pantalla ${i + 1}',
           ),
       ] {
    unawaited(_portal.closed.then((_) => close()));
    _lostSubscription = _native.lost.listen((id) {
      if (_running.contains(id)) unawaited(close());
    });
  }

  final PortalSession _portal;
  final WaylandNative _native;
  final Keymap _keymap;
  final KdeDesktop? _kde;
  final void Function(WaylandShare) _onClose;
  late final StreamSubscription<String> _lostSubscription;
  final _running = <String>{};

  @override
  final List<Monitor> monitors;

  @override
  Future<void> get ended => _portal.closed;

  @override
  Future<MediaStream> start(String id) async {
    final stream = await _native.capture(
      await _portal.openPipeWire(),
      int.parse(id),
    );
    _running.add(stream.id);
    return stream;
  }

  @override
  Future<void> stop(MediaStream stream) {
    _running.remove(stream.id);
    return _native.stop(stream);
  }

  @override
  Future<void> close() async {
    _onClose(this);
    await _lostSubscription.cancel();
    await _kde?.close();
    await _portal.close();
  }
}
