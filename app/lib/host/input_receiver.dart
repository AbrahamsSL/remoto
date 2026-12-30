import 'dart:ui';

import '../core/signaling.dart';
import 'input/injector.dart';

/// Valida lo que llega del otro equipo y lo ejecuta. Recuerda lo presionado
/// para soltarlo si la conexión se corta a medio camino.
class InputReceiver {
  InputReceiver(this._injector);

  final Injector _injector;
  final _keys = <int>{};
  final _buttons = <int>{};

  void handle(Json m) {
    switch (m) {
      case {'t': 'm', 'x': final num x, 'y': final num y}:
        _move(x, y);
      case {'t': 'b', 'b': final int b, 'd': final bool down}
          when b >= 0 && b <= 2:
        if (m case {'x': final num x, 'y': final num y}) _move(x, y);
        if (down ? !_buttons.add(b) : !_buttons.remove(b)) return;
        _injector.button(b, down);
      case {'t': 'w', 'dx': final num dx, 'dy': final num dy}
          when dx.isFinite && dy.isFinite:
        _injector.scroll(
          dx.clamp(-20, 20).toDouble(),
          dy.clamp(-20, 20).toDouble(),
        );
      case {'t': 'k', 'c': final int c, 'd': final bool down}:
        down ? _keys.add(c) : _keys.remove(c);
        _injector.key(c, down);
      case {'t': 'x', 's': final String s} when s.length <= 5000:
        _injector.text(s);
      case {'t': 'nav', 'a': final String a}:
        _injector.nav(a);
    }
  }

  void _move(num x, num y) {
    if (!x.isFinite || !y.isFinite) return;
    _injector.move(Offset(x.clamp(0, 1).toDouble(), y.clamp(0, 1).toDouble()));
  }

  void releaseAll() {
    for (final b in _buttons.toList()) {
      _injector.button(b, false);
    }
    for (final k in _keys.toList()) {
      _injector.key(k, false);
    }
    _buttons.clear();
    _keys.clear();
  }
}
