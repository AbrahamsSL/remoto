import 'package:flutter/services.dart';

import '../../core/keys.dart';
import 'injector.dart';

const androidHost = MethodChannel('remoto/host');

/// Android solo acepta gestos completos a través de un servicio de
/// accesibilidad: el arrastre se junta y se ejecuta al soltar.
class AndroidInjector extends Injector {
  Offset _position = Offset.zero;
  List<double>? _path;
  DateTime _start = DateTime.now();

  void _call(String method, [Object? args]) =>
      androidHost.invokeMethod<void>(method, args).ignore();

  @override
  Future<String?> problem() async =>
      await androidHost.invokeMethod<bool>('controlEnabled') ?? false
      ? null
      : 'Para que te controlen este equipo, activa Remoto en Ajustes → '
            'Accesibilidad. Sin eso, solo verán la pantalla.';

  @override
  String get permissionAction => 'Abrir ajustes';

  @override
  Future<void> openPermissionSettings() =>
      androidHost.invokeMethod<void>('openAccessibility');

  @override
  void move(Offset position) {
    _position = position;
    _path?.addAll([position.dx, position.dy]);
  }

  @override
  void button(int button, bool down) {
    if (button == 2) {
      if (!down) _call('nav', 'back');
      return;
    }
    if (button != 0) return;
    if (down) {
      _path = [_position.dx, _position.dy];
      _start = DateTime.now();
      return;
    }
    final path = _path;
    _path = null;
    if (path == null) return;
    _gesture(path, DateTime.now().difference(_start).inMilliseconds);
  }

  void _gesture(List<double> path, int ms) =>
      _call('gesture', {'path': path, 'ms': ms.clamp(40, 10000)});

  double _pendingX = 0, _pendingY = 0;

  @override
  void scroll(double dx, double dy) {
    _pendingX += dx;
    _pendingY += dy;
    if (_pendingX.abs() < 1 && _pendingY.abs() < 1) return;
    final to = Offset(
      (_position.dx - _pendingX.clamp(-3, 3) * 0.1).clamp(0.02, 0.98),
      (_position.dy - _pendingY.clamp(-3, 3) * 0.1).clamp(0.02, 0.98),
    );
    _pendingX = _pendingY = 0;
    _gesture([_position.dx, _position.dy, to.dx, to.dy], 120);
  }

  @override
  void key(int hid, bool down) {
    if (!down) return;
    if (hid == PhysicalKeyboardKey.escape.usbHidUsage) return nav('back');
    if (hid == hidMeta) return nav('home');
    if (hid == PhysicalKeyboardKey.backspace.usbHidUsage) _call('backspace');
    if (hid == PhysicalKeyboardKey.enter.usbHidUsage) _call('enter');
  }

  @override
  void text(String text) => _call('text', text);

  @override
  void nav(String action) => _call('nav', action);
}
