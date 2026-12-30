import 'dart:ffi';
import 'dart:io';
import 'dart:ui';

import 'package:ffi/ffi.dart';

import '../../core/keys.dart';
import 'injector.dart';

final class _XRRMonitorInfo extends Struct {
  @UnsignedLong()
  external int name;
  @Int32()
  external int primary;
  @Int32()
  external int automatic;
  @Int32()
  external int noutput;
  @Int32()
  external int x;
  @Int32()
  external int y;
  @Int32()
  external int width;
  @Int32()
  external int height;
  @Int32()
  external int mwidth;
  @Int32()
  external int mheight;
  external Pointer<UnsignedLong> outputs;
}

typedef _Display = Pointer<Void>;

/// XTest sobre X11. Wayland no permite controlar el escritorio por esta vía.
class LinuxInjector extends Injector {
  LinuxInjector() {
    try {
      _x = _X11();
    } catch (e) {
      _x = null;
    }
  }

  _X11? _x;
  int? _monitor;
  final _held = <int>{};

  @override
  Future<String?> problem() async {
    if (Platform.environment['XDG_SESSION_TYPE'] == 'wayland') {
      return 'Este escritorio usa Wayland, que no permite controlarlo. '
          'Cierra sesión y elige "Xorg" en la pantalla de ingreso.';
    }
    if (_x == null) return 'No se encontró X11 con las extensiones XTest.';
    return null;
  }

  @override
  void selectMonitor(String? sourceId) =>
      _monitor = int.tryParse(sourceId ?? '');

  @override
  void move(Offset position) {
    final x = _x;
    if (x == null) return;
    final r = x.bounds(_monitor);
    x.motion(
      x.display,
      -1,
      (r.left + position.dx * (r.width - 1)).round(),
      (r.top + position.dy * (r.height - 1)).round(),
      0,
    );
    x.flush(x.display);
  }

  void _button(int b, bool down) {
    final x = _x;
    if (x == null) return;
    x.button(x.display, b, down ? 1 : 0, 0);
    x.flush(x.display);
  }

  @override
  void button(int button, bool down) => _button(button + 1, down);

  double _dx = 0, _dy = 0;

  /// En X11 cada paso de rueda es un clic de los botones 4 a 7; las fracciones
  /// se acumulan.
  @override
  void scroll(double dx, double dy) {
    _dx += dx;
    _dy += dy;
    void clicks(int steps, int positive, int negative) {
      for (var i = 0; i < steps.abs(); i++) {
        _button(steps > 0 ? positive : negative, true);
        _button(steps > 0 ? positive : negative, false);
      }
    }

    final sx = _dx.truncate(), sy = _dy.truncate();
    _dx -= sx;
    _dy -= sy;
    clicks(sy, 5, 4);
    clicks(sx, 7, 6);
  }

  @override
  void key(int hid, bool down) {
    final x = _x;
    final code = hidToX11KeyCode[hid];
    if (x == null || code == null || code > 255) return;
    // El servidor X repite solo las teclas sostenidas.
    if (down ? !_held.add(code) : !_held.remove(code)) return;
    x.key(x.display, code, down ? 1 : 0, 0);
    x.flush(x.display);
  }

  @override
  void text(String text) {
    final x = _x;
    if (x == null) return;
    for (final rune in text.runes) {
      x.type(rune);
    }
  }

  @override
  void dispose() {
    _x?.dispose();
    _x = null;
  }
}

class _X11 {
  _X11() : display = _open(nullptr) {
    if (display == nullptr) throw StateError('Sin servidor X');
    _root = _defaultRoot(display);
    _findSpareKeycodes();
  }

  static final _lib = DynamicLibrary.open('libX11.so.6');
  static final _tst = DynamicLibrary.open('libXtst.so.6');
  static final _randr = DynamicLibrary.open('libXrandr.so.2');

  static final _open = _lib
      .lookupFunction<
        _Display Function(Pointer<Utf8>),
        _Display Function(Pointer<Utf8>)
      >('XOpenDisplay');
  static final _defaultRoot = _lib
      .lookupFunction<UnsignedLong Function(_Display), int Function(_Display)>(
        'XDefaultRootWindow',
      );

  final flush = _lib
      .lookupFunction<Int32 Function(_Display), int Function(_Display)>(
        'XFlush',
      );
  final _sync = _lib
      .lookupFunction<
        Int32 Function(_Display, Int32),
        int Function(_Display, int)
      >('XSync');
  final _close = _lib
      .lookupFunction<Int32 Function(_Display), int Function(_Display)>(
        'XCloseDisplay',
      );
  final _free = _lib
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('XFree');
  final _width = _lib
      .lookupFunction<
        Int32 Function(_Display, Int32),
        int Function(_Display, int)
      >('XDisplayWidth');
  final _height = _lib
      .lookupFunction<
        Int32 Function(_Display, Int32),
        int Function(_Display, int)
      >('XDisplayHeight');
  final _defaultScreen = _lib
      .lookupFunction<Int32 Function(_Display), int Function(_Display)>(
        'XDefaultScreen',
      );
  final _keycodes = _lib
      .lookupFunction<
        Int32 Function(_Display, Pointer<Int32>, Pointer<Int32>),
        int Function(_Display, Pointer<Int32>, Pointer<Int32>)
      >('XDisplayKeycodes');
  final _mapping = _lib
      .lookupFunction<
        Pointer<UnsignedLong> Function(_Display, Uint8, Int32, Pointer<Int32>),
        Pointer<UnsignedLong> Function(_Display, int, int, Pointer<Int32>)
      >('XGetKeyboardMapping');
  final _changeMapping = _lib
      .lookupFunction<
        Int32 Function(_Display, Int32, Int32, Pointer<UnsignedLong>, Int32),
        int Function(_Display, int, int, Pointer<UnsignedLong>, int)
      >('XChangeKeyboardMapping');
  final _keysymToKeycode = _lib
      .lookupFunction<
        Uint8 Function(_Display, UnsignedLong),
        int Function(_Display, int)
      >('XKeysymToKeycode');
  final _keycodeToKeysym = _lib
      .lookupFunction<
        UnsignedLong Function(_Display, Uint8, Int32, Int32),
        int Function(_Display, int, int, int)
      >('XkbKeycodeToKeysym');

  final motion = _tst
      .lookupFunction<
        Int32 Function(_Display, Int32, Int32, Int32, UnsignedLong),
        int Function(_Display, int, int, int, int)
      >('XTestFakeMotionEvent');
  final button = _tst
      .lookupFunction<
        Int32 Function(_Display, Uint32, Int32, UnsignedLong),
        int Function(_Display, int, int, int)
      >('XTestFakeButtonEvent');
  final key = _tst
      .lookupFunction<
        Int32 Function(_Display, Uint32, Int32, UnsignedLong),
        int Function(_Display, int, int, int)
      >('XTestFakeKeyEvent');

  final _monitors = _randr
      .lookupFunction<
        Pointer<_XRRMonitorInfo> Function(
          _Display,
          UnsignedLong,
          Int32,
          Pointer<Int32>,
        ),
        Pointer<_XRRMonitorInfo> Function(_Display, int, int, Pointer<Int32>)
      >('XRRGetMonitors');
  final _freeMonitors = _randr
      .lookupFunction<
        Void Function(Pointer<_XRRMonitorInfo>),
        void Function(Pointer<_XRRMonitorInfo>)
      >('XRRFreeMonitors');

  final _Display display;
  late final int _root;

  /// WebRTC identifica cada pantalla por el átomo de su nombre en RandR.
  Rect bounds(int? monitor) {
    if (monitor != null) {
      final n = calloc<Int32>();
      final list = _monitors(display, _root, 1, n);
      try {
        for (var i = 0; list != nullptr && i < n.value; i++) {
          final m = list[i];
          if (m.name == monitor) {
            return Rect.fromLTWH(
              m.x.toDouble(),
              m.y.toDouble(),
              m.width.toDouble(),
              m.height.toDouble(),
            );
          }
        }
      } finally {
        if (list != nullptr) _freeMonitors(list);
        calloc.free(n);
      }
    }
    final s = _defaultScreen(display);
    return Rect.fromLTWH(
      0,
      0,
      _width(display, s).toDouble(),
      _height(display, s).toDouble(),
    );
  }

  final _spare = <int>[];
  final _borrowed = <int, int>{}; // keysym → keycode prestado
  int _nextSpare = 0;

  void _findSpareKeycodes() {
    final p = calloc<Int32>(3);
    _keycodes(display, p, p + 1);
    final min = p[0], count = p[1] - p[0] + 1;
    final map = _mapping(display, min, count, p + 2);
    final per = p[2];
    for (var i = 0; map != nullptr && i < count; i++) {
      if ([for (var j = 0; j < per; j++) map[i * per + j]]
          .every((k) => k == 0)) {
        _spare.add(min + i);
      }
    }
    if (map != nullptr) _free(map.cast());
    calloc.free(p);
  }

  void _press(int code) {
    key(display, code, 1, 0);
    key(display, code, 0, 0);
    flush(display);
  }

  /// Escribe un carácter. Si la distribución actual no lo tiene, lo asigna
  /// temporalmente a una tecla que no se usa.
  void type(int rune) {
    final keysym = switch (rune) {
      0x0a || 0x0d => 0xff0d,
      0x09 => 0xff09,
      < 0x20 => 0,
      >= 0x20 && <= 0xff => rune,
      _ => 0x01000000 | rune,
    };
    if (keysym == 0) return;
    final code = _keysymToKeycode(display, keysym);
    if (code != 0 && !_borrowed.containsValue(code)) {
      if (_keycodeToKeysym(display, code, 0, 0) == keysym) return _press(code);
      if (_keycodeToKeysym(display, code, 0, 1) == keysym) {
        final shift = hidToX11KeyCode[hidShift]!;
        key(display, shift, 1, 0);
        _press(code);
        key(display, shift, 0, 0);
        flush(display);
        return;
      }
    }
    var borrowed = _borrowed[keysym];
    if (borrowed == null) {
      if (_spare.isEmpty) return;
      borrowed = _spare[_nextSpare++ % _spare.length];
      _borrowed.removeWhere((_, c) => c == borrowed);
      _remap(borrowed, keysym);
      _borrowed[keysym] = borrowed;
      // Dar tiempo a que las aplicaciones se enteren del cambio.
      sleep(const Duration(milliseconds: 30));
    }
    _press(borrowed);
  }

  void _remap(int code, int keysym) {
    final p = calloc<UnsignedLong>(2);
    p[0] = keysym;
    p[1] = keysym;
    _changeMapping(display, code, 2, p, 1);
    _sync(display, 0);
    calloc.free(p);
  }

  void dispose() {
    for (final code in _borrowed.values) {
      _remap(code, 0);
    }
    _close(display);
  }
}
