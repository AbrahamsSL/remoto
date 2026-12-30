import 'dart:ffi';
import 'dart:ui';

import 'package:ffi/ffi.dart';

import '../../core/keys.dart';
import 'injector.dart';

/// SendInput de user32.
class WindowsInjector extends Injector {
  static final _user32 = DynamicLibrary.open('user32.dll');

  final _sendInput = _user32
      .lookupFunction<
        Uint32 Function(Uint32, Pointer<Uint8>, Int32),
        int Function(int, Pointer<Uint8>, int)
      >('SendInput');
  final _metric = _user32
      .lookupFunction<Int32 Function(Int32), int Function(int)>(
        'GetSystemMetrics',
      );
  final _enumDevices = _user32
      .lookupFunction<
        Int32 Function(Pointer<Utf16>, Uint32, Pointer<Uint8>, Uint32),
        int Function(Pointer<Utf16>, int, Pointer<Uint8>, int)
      >('EnumDisplayDevicesW');
  final _enumSettings = _user32
      .lookupFunction<
        Int32 Function(Pointer<Utf16>, Uint32, Pointer<Uint8>, Uint32),
        int Function(Pointer<Utf16>, int, Pointer<Uint8>, int)
      >('EnumDisplaySettingsExW');

  // INPUT en 64 bits: tipo (4) + relleno (4) + unión (32).
  static const _inputSize = 40;
  static const _keyUp = 0x2;

  String? _sourceId;

  @override
  Future<String?> problem() async => null;

  @override
  void selectMonitor(String? sourceId) => _sourceId = sourceId;

  Rect get _virtualScreen => Rect.fromLTWH(
    _metric(76).toDouble(),
    _metric(77).toDouble(),
    _metric(78).toDouble(),
    _metric(79).toDouble(),
  );

  /// WebRTC identifica cada pantalla por su índice en EnumDisplayDevices.
  Rect get _monitor {
    final index = int.tryParse(_sourceId ?? '');
    if (index != null && index >= 0) {
      final device = calloc<Uint8>(840); // DISPLAY_DEVICEW
      final mode = calloc<Uint8>(220); // DEVMODEW
      try {
        device.cast<Uint32>().value = 840;
        (mode + 68).cast<Uint16>().value = 220;
        if (_enumDevices(nullptr, index, device, 0) != 0 &&
            _enumSettings((device + 4).cast(), 0xFFFFFFFF, mode, 0) != 0) {
          int at(int offset) => (mode + offset).cast<Int32>().value;
          return Rect.fromLTWH(
            at(76).toDouble(),
            at(80).toDouble(),
            at(172).toDouble(),
            at(176).toDouble(),
          );
        }
      } finally {
        calloc.free(device);
        calloc.free(mode);
      }
    }
    return Rect.fromLTWH(0, 0, _metric(0).toDouble(), _metric(1).toDouble());
  }

  void _mouse(int flags, {int x = 0, int y = 0, int data = 0}) {
    final p = calloc<Uint8>(_inputSize);
    (p + 8).cast<Int32>().value = x;
    (p + 12).cast<Int32>().value = y;
    (p + 16).cast<Int32>().value = data;
    (p + 20).cast<Uint32>().value = flags;
    _sendInput(1, p, _inputSize);
    calloc.free(p);
  }

  void _keyboard(int scan, int flags) {
    final p = calloc<Uint8>(_inputSize);
    p.cast<Uint32>().value = 1;
    (p + 10).cast<Uint16>().value = scan;
    (p + 12).cast<Uint32>().value = flags;
    _sendInput(1, p, _inputSize);
    calloc.free(p);
  }

  @override
  void move(Offset position) {
    final m = _monitor, v = _virtualScreen;
    final px = m.left + position.dx * (m.width - 1);
    final py = m.top + position.dy * (m.height - 1);
    // MOVE | ABSOLUTE | VIRTUALDESK
    _mouse(
      0x1 | 0x8000 | 0x4000,
      x: ((px - v.left) * 65535 / (v.width - 1)).round(),
      y: ((py - v.top) * 65535 / (v.height - 1)).round(),
    );
  }

  @override
  void button(int button, bool down) {
    // SendInput habla de botones físicos: respetar mouse para zurdos.
    final swapped = _metric(23) != 0 && button != 1;
    final b = swapped ? 2 - button : button;
    final flag = const [0x2, 0x20, 0x8][b];
    _mouse(down ? flag : flag << 1);
  }

  @override
  void scroll(double dx, double dy) {
    if (dy != 0) _mouse(0x800, data: (-dy * 120).round());
    if (dx != 0) _mouse(0x1000, data: (dx * 120).round());
  }

  @override
  void key(int hid, bool down) {
    final code = hidToWindowsScan[hid];
    if (code == null) return;
    final extended = code & 0xff00 == 0xe000 ? 0x1 : 0;
    _keyboard(code & 0xff, 0x8 | extended | (down ? 0 : _keyUp));
  }

  @override
  void text(String text) {
    for (final unit in text.codeUnits) {
      _keyboard(unit, 0x4);
      _keyboard(unit, 0x4 | _keyUp);
    }
  }
}
