import 'dart:ffi';
import 'dart:io';
import 'dart:ui';

import 'package:ffi/ffi.dart';

import '../../core/keys.dart';
import 'injector.dart';

final class _CGPoint extends Struct {
  @Double()
  external double x;
  @Double()
  external double y;
}

final class _CGRect extends Struct {
  @Double()
  external double x;
  @Double()
  external double y;
  @Double()
  external double width;
  @Double()
  external double height;
}

typedef _Ref = Pointer<Void>;

/// CGEvent de CoreGraphics. Necesita el permiso de Accesibilidad.
class MacInjector extends Injector {
  static final _lib = DynamicLibrary.open(
    '/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices',
  );

  final _mouseEvent = _lib
      .lookupFunction<
        _Ref Function(_Ref, Uint32, _CGPoint, Uint32),
        _Ref Function(_Ref, int, _CGPoint, int)
      >('CGEventCreateMouseEvent');
  final _keyEvent = _lib
      .lookupFunction<
        _Ref Function(_Ref, Uint16, Bool),
        _Ref Function(_Ref, int, bool)
      >('CGEventCreateKeyboardEvent');
  final _scrollEvent = _lib
      .lookupFunction<
        _Ref Function(_Ref, Uint32, Uint32, Int32, Int32, Int32),
        _Ref Function(_Ref, int, int, int, int, int)
      >('CGEventCreateScrollWheelEvent2');
  final _setUnicode = _lib
      .lookupFunction<
        Void Function(_Ref, UnsignedLong, Pointer<Uint16>),
        void Function(_Ref, int, Pointer<Uint16>)
      >('CGEventKeyboardSetUnicodeString');
  final _getFlags = _lib
      .lookupFunction<Uint64 Function(_Ref), int Function(_Ref)>(
        'CGEventGetFlags',
      );
  final _setFlags = _lib
      .lookupFunction<Void Function(_Ref, Uint64), void Function(_Ref, int)>(
        'CGEventSetFlags',
      );
  final _setField = _lib
      .lookupFunction<
        Void Function(_Ref, Uint32, Int64),
        void Function(_Ref, int, int)
      >('CGEventSetIntegerValueField');
  final _post = _lib
      .lookupFunction<Void Function(Uint32, _Ref), void Function(int, _Ref)>(
        'CGEventPost',
      );
  final _release = _lib
      .lookupFunction<Void Function(_Ref), void Function(_Ref)>('CFRelease');
  final _mainDisplay = _lib.lookupFunction<Uint32 Function(), int Function()>(
    'CGMainDisplayID',
  );
  final _bounds = _lib
      .lookupFunction<_CGRect Function(Uint32), _CGRect Function(int)>(
        'CGDisplayBounds',
      );
  final _trusted = _lib.lookupFunction<Bool Function(), bool Function()>(
    'AXIsProcessTrusted',
  );
  final _trustedWithOptions = _lib
      .lookupFunction<Bool Function(_Ref), bool Function(_Ref)>(
        'AXIsProcessTrustedWithOptions',
      );
  final _dictionary = _lib
      .lookupFunction<
        _Ref Function(
          _Ref,
          Pointer<_Ref>,
          Pointer<_Ref>,
          Long,
          Pointer<Void>,
          Pointer<Void>,
        ),
        _Ref Function(
          _Ref,
          Pointer<_Ref>,
          Pointer<_Ref>,
          int,
          Pointer<Void>,
          Pointer<Void>,
        )
      >('CFDictionaryCreate');

  int? _display;
  Offset _position = Offset.zero;
  int? _pressed;
  final _modifiers = <int>{};

  // macOS no cuenta los clics por su cuenta: hay que decirle cuál es doble.
  DateTime _lastClick = DateTime(0);
  Offset _lastClickAt = Offset.zero;
  int _clicks = 0;

  @override
  Future<String?> problem() async => _trusted()
      ? null
      : 'Falta autorizar Remoto en Ajustes del Sistema → Privacidad y '
            'seguridad → Accesibilidad.';

  /// Pide el permiso, lo que además agrega la app a la lista de Ajustes.
  @override
  String get permissionAction => 'Abrir ajustes';

  @override
  Future<void> openPermissionSettings() async {
    final key = calloc<_Ref>()
      ..value = _lib.lookup<_Ref>('kAXTrustedCheckOptionPrompt').value;
    final value = calloc<_Ref>()
      ..value = _lib.lookup<_Ref>('kCFBooleanTrue').value;
    final options = _dictionary(nullptr, key, value, 1, nullptr, nullptr);
    _trustedWithOptions(options);
    _release(options);
    calloc.free(key);
    calloc.free(value);
    await Process.run('open', [
      'x-apple.systempreferences:com.apple.preference.security'
          '?Privacy_Accessibility',
    ]);
  }

  @override
  void selectMonitor(String? sourceId) =>
      _display = int.tryParse(sourceId ?? '');

  void _emit(_Ref event) {
    if (event == nullptr) return;
    _post(0, event);
    _release(event);
  }

  int get _flags => _modifiers.fold(0, (f, m) => f | _flagOf(m));

  static int _flagOf(int hid) => switch ((hid - 0x700e0) % 4) {
    0 => 0x40000, // Control
    1 => 0x20000, // Shift
    2 => 0x80000, // Option
    _ => 0x100000, // Command
  };

  void _mouse(int type, int button, {int clicks = 0}) {
    final point = Struct.create<_CGPoint>()
      ..x = _position.dx
      ..y = _position.dy;
    final e = _mouseEvent(nullptr, type, point, button);
    if (e == nullptr) return;
    if (clicks > 0) _setField(e, 1, clicks);
    _setFlags(e, _flags);
    _emit(e);
  }

  @override
  void move(Offset position) {
    var r = _bounds(_display ?? _mainDisplay());
    if (r.width == 0) r = _bounds(_mainDisplay());
    _position = Offset(
      r.x + position.dx * (r.width - 1),
      r.y + position.dy * (r.height - 1),
    );
    final b = _pressed;
    b == null ? _mouse(5, 0) : _mouse(const [6, 27, 7][b], _cgButton(b));
  }

  static int _cgButton(int b) => const [0, 2, 1][b];

  @override
  void button(int button, bool down) {
    if (down) {
      final now = DateTime.now();
      final again =
          now.difference(_lastClick).inMilliseconds < 500 &&
          (_position - _lastClickAt).distance < 6;
      _clicks = again ? _clicks + 1 : 1;
      _lastClick = now;
      _lastClickAt = _position;
      _pressed = button;
    } else {
      _pressed = null;
    }
    final type = const [1, 25, 3][button] + (down ? 0 : 1);
    _mouse(type, _cgButton(button), clicks: _clicks);
  }

  @override
  void scroll(double dx, double dy) => _emit(
    _scrollEvent(nullptr, 0, 2, (-dy * 40).round(), (-dx * 40).round(), 0),
  );

  @override
  void key(int hid, bool down) {
    final code = hidToMacKeyCode[hid];
    if (code == null) return;
    if (isModifier(hid)) down ? _modifiers.add(hid) : _modifiers.remove(hid);
    final e = _keyEvent(nullptr, code, down);
    if (e == nullptr) return;
    // Conservar las marcas propias de la tecla (flechas, Fn).
    const all = 0x40000 | 0x20000 | 0x80000 | 0x100000;
    _setFlags(e, (_getFlags(e) & ~all) | _flags);
    _emit(e);
  }

  @override
  void text(String text) {
    for (final rune in text.runes) {
      final units = String.fromCharCode(rune).codeUnits;
      final p = calloc<Uint16>(units.length);
      for (var i = 0; i < units.length; i++) {
        p[i] = units[i];
      }
      for (final down in [true, false]) {
        final e = _keyEvent(nullptr, 0, down);
        if (e == nullptr) continue;
        _setUnicode(e, units.length, p);
        _setFlags(e, 0);
        _emit(e);
      }
      calloc.free(p);
    }
  }
}
