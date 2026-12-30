import '../core/keys.dart';
import '../core/signaling.dart';

/// Convierte las teclas del teclado local en mensajes para el otro equipo.
///
/// Lo que produce un carácter se envía como texto, para que `ñ` o `@` salgan
/// bien aunque los teclados tengan distinta distribución. Lo demás (atajos,
/// flechas, F1...) se envía como tecla física. Los modificadores se retienen
/// hasta saber para qué se usaron: el Shift de una "A" no debe llegar aparte.
class KeyTranslator {
  KeyTranslator({required this.send, this.optionComposes = false});

  final void Function(Json) send;

  /// En Mac e iOS, Option sirve para escribir símbolos.
  final bool optionComposes;

  final _held = <int>{};
  final _sent = <int>{};
  final _used = <int>{};

  /// Modificadores fijados desde la barra en pantalla.
  final sticky = <int>{};

  Set<int> get _active => {..._held, ...sticky};

  bool get _isShortcut {
    final a = _active;
    // AltGr llega en Windows como Ctrl+Alt derecho: es para escribir.
    if (_held.contains(hidAltGr)) return false;
    bool has(int base) => a.contains(base) || a.contains(base + 4);
    if (has(hidControl) || has(hidMeta)) return true;
    return a.contains(hidAlt) && !(optionComposes && _held.contains(hidAlt));
  }

  void down(int hid, String? character) {
    if (isModifier(hid)) {
      _held.add(hid);
      return;
    }
    if (_isText(character) && !_isShortcut) {
      _used.addAll(_held);
      send({'t': 'x', 's': character});
      return;
    }
    flushModifiers();
    send({'t': 'k', 'c': hid, 'd': true});
    _sent.add(hid);
  }

  void up(int hid) {
    if (!isModifier(hid)) {
      if (_sent.remove(hid)) {
        send({'t': 'k', 'c': hid, 'd': false});
        if (sticky.isNotEmpty) releaseSticky();
      }
      return;
    }
    _held.remove(hid);
    final used = _used.remove(hid);
    if (_sent.remove(hid)) {
      send({'t': 'k', 'c': hid, 'd': false});
    } else if (!used && hid != hidShift && hid != hidShift + 4) {
      // Se tocó sola: por ejemplo, la tecla Windows abre el menú de inicio.
      send({'t': 'k', 'c': hid, 'd': true});
      send({'t': 'k', 'c': hid, 'd': false});
    }
  }

  /// Presiona en el otro equipo los modificadores retenidos. Llamar también
  /// antes de un clic (Ctrl+clic, Shift+clic).
  void flushModifiers() {
    for (final m in _active) {
      if (_sent.add(m)) send({'t': 'k', 'c': m, 'd': true});
      _used.add(m);
    }
  }

  void tap(int hid) {
    down(hid, null);
    up(hid);
  }

  /// Texto del teclado en pantalla. Con un modificador fijado pasa a ser un
  /// atajo (Ctrl + "c").
  void text(String s) {
    if (sticky.isNotEmpty && s.length == 1) {
      final hid = _letterHid(s.toLowerCase());
      if (hid != null) return tap(hid);
    }
    send({'t': 'x', 's': s});
  }

  void releaseSticky() {
    for (final m in sticky.toList()) {
      sticky.remove(m);
      _used.remove(m);
      if (!_held.contains(m) && _sent.remove(m)) {
        send({'t': 'k', 'c': m, 'd': false});
      }
    }
  }

  void releaseAll() {
    for (final k in _sent) {
      send({'t': 'k', 'c': k, 'd': false});
    }
    _sent.clear();
    _held.clear();
    _used.clear();
    sticky.clear();
  }

  static bool _isText(String? c) =>
      c != null && c.isNotEmpty && c.runes.every((r) => r >= 0x20 && r != 0x7f);

  static int? _letterHid(String c) {
    final u = c.codeUnitAt(0);
    if (u >= 0x61 && u <= 0x7a) return 0x70004 + u - 0x61;
    if (u >= 0x31 && u <= 0x39) return 0x7001e + u - 0x31;
    if (c == '0') return 0x70027;
    if (c == ' ') return 0x7002c;
    return null;
  }
}
