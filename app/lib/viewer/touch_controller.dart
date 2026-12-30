import 'dart:async';
import 'dart:math';
import 'dart:ui';

/// Lo que el control táctil puede pedir. Las posiciones son relativas a la
/// pantalla remota, de 0 a 1.
abstract class TouchTarget {
  /// Dónde se dibuja la pantalla remota.
  Rect get videoRect;
  void moveTo(Offset position);
  void button(int button, bool down);
  void scroll(double dx, double dy);
  void zoom(double factor, Offset focal, Offset pan);
}

enum _Gesture { undecided, single, scroll, pinch, done }

/// Traduce dedos a mouse.
///
/// Modo panel táctil: un dedo mueve el cursor, tocar hace clic y mantener
/// presionado arrastra. Modo directo: se hace clic donde se toca, arrastrar
/// arrastra y mantener presionado es clic derecho. En ambos, dos dedos
/// desplazan o hacen zoom, y tocar con dos dedos es clic derecho.
class TouchController {
  TouchController(this.target, {required this.trackpad});

  final TouchTarget target;
  bool trackpad;

  Offset cursor = const Offset(0.5, 0.5);

  static const _slop = 8.0;
  static const _longPress = Duration(milliseconds: 450);
  static const _scrollStep = 30.0;

  final _fingers = <int, Offset>{};
  _Gesture _gesture = _Gesture.done;
  int _maxFingers = 0;
  Offset _start = Offset.zero;
  bool _pressing = false, _longPressed = false;
  Timer? _timer;
  Offset _center = Offset.zero, _startCenter = Offset.zero;
  double _spread = 0, _startSpread = 0;

  void _setCursor(Offset p) {
    cursor = Offset(p.dx.clamp(0, 1).toDouble(), p.dy.clamp(0, 1).toDouble());
    target.moveTo(cursor);
  }

  Offset _toRemote(Offset p) {
    final r = target.videoRect;
    if (r.isEmpty) return cursor;
    return Offset((p.dx - r.left) / r.width, (p.dy - r.top) / r.height);
  }

  void down(int id, Offset p) {
    _fingers[id] = p;
    _maxFingers = max(_maxFingers, _fingers.length);
    if (_fingers.length == 1) {
      _gesture = _Gesture.undecided;
      _maxFingers = 1;
      _start = p;
      _longPressed = false;
      _timer?.cancel();
      _timer = Timer(_longPress, _onLongPress);
    } else {
      _timer?.cancel();
      _release();
      if (_fingers.length == 2 && _gesture != _Gesture.done) {
        _gesture = _Gesture.undecided;
        _measure();
        _startCenter = _center;
        _startSpread = _spread;
      }
    }
  }

  void _onLongPress() {
    if (_gesture != _Gesture.undecided || _fingers.length != 1) return;
    _longPressed = true;
    if (trackpad) _press();
  }

  void move(int id, Offset p) {
    final before = _fingers[id];
    if (before == null) return;
    _fingers[id] = p;
    if (_fingers.length == 1) {
      _moveOne(before, p);
    } else if (_fingers.length == 2) {
      _moveTwo();
    }
  }

  void _moveOne(Offset before, Offset p) {
    if (_maxFingers > 1 || _gesture == _Gesture.done) return;
    if (_gesture == _Gesture.undecided) {
      if ((p - _start).distance < _slop) return;
      _gesture = _Gesture.single;
      _timer?.cancel();
      if (!trackpad) {
        _setCursor(_toRemote(_start));
        _press();
      }
    }
    if (trackpad) {
      final r = target.videoRect;
      if (r.isEmpty) return;
      final d = (p - before) * 1.3;
      _setCursor(cursor + Offset(d.dx / r.width, d.dy / r.height));
    } else {
      _setCursor(_toRemote(p));
    }
  }

  void _measure() {
    final f = _fingers.values.toList();
    _center = (f[0] + f[1]) / 2;
    _spread = (f[0] - f[1]).distance;
  }

  void _moveTwo() {
    final center = _center, spread = _spread;
    _measure();
    if (_gesture == _Gesture.undecided) {
      if ((_spread - _startSpread).abs() > 24) {
        _gesture = _Gesture.pinch;
      } else if ((_center - _startCenter).distance > 10) {
        _gesture = _Gesture.scroll;
        if (!trackpad) _setCursor(_toRemote(_startCenter));
      } else {
        return;
      }
    }
    final d = _center - center;
    if (_gesture == _Gesture.scroll) {
      // El contenido sigue a los dedos.
      target.scroll(-d.dx / _scrollStep, -d.dy / _scrollStep);
    } else if (_gesture == _Gesture.pinch && spread > 0) {
      target.zoom(_spread / spread, _center, d);
    }
  }

  void up(int id) {
    final p = _fingers.remove(id);
    if (p == null) return;
    if (_fingers.isNotEmpty) return;
    _timer?.cancel();
    if (_pressing) {
      _release();
    } else if (_gesture == _Gesture.undecided) {
      if (!trackpad) _setCursor(_toRemote(_start));
      if (_maxFingers == 1 && !_longPressed) _click(0);
      if (_maxFingers == 2 || (_maxFingers == 1 && _longPressed)) _click(2);
    }
    _gesture = _Gesture.done;
    _maxFingers = 0;
  }

  void cancel() {
    _timer?.cancel();
    _fingers.clear();
    _release();
    _gesture = _Gesture.done;
    _maxFingers = 0;
  }

  void _press() {
    _pressing = true;
    target.button(0, true);
  }

  void _release() {
    if (!_pressing) return;
    _pressing = false;
    target.button(0, false);
  }

  void _click(int b) {
    target
      ..button(b, true)
      ..button(b, false);
  }
}
