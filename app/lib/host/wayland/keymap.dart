/// Una tecla con los modificadores que hacen falta.
class KeyStroke {
  const KeyStroke(this.code, {this.shift = false, this.altGr = false});

  /// Código evdev.
  final int code;
  final bool shift, altGr;

  @override
  bool operator ==(Object other) =>
      other is KeyStroke &&
      other.code == code &&
      other.shift == shift &&
      other.altGr == altGr;

  @override
  int get hashCode => Object.hash(code, shift, altGr);

  @override
  String toString() => '${shift ? 'Shift+' : ''}${altGr ? 'AltGr+' : ''}$code';
}

/// Distribución de teclado activa. Dice qué teclas escriben cada carácter,
/// porque varios escritorios ignoran sin avisar los que no tienen tecla propia.
class Keymap {
  /// [entries] son cuartetos: código X11, grupo, nivel y keysym.
  Keymap(List<int> entries) {
    for (var i = 0; i + 3 < entries.length; i += 4) {
      final [code, group, level, keysym] = entries.sublist(i, i + 4);
      if (level > 3 || keysym == 0) continue;
      final stroke = KeyStroke(code - 8, shift: level.isOdd, altGr: level >= 2);
      // Se queda con el nivel más simple de la primera tecla.
      final keys = _groups.putIfAbsent(group, () => {});
      final old = keys[keysym];
      if (old == null || _cost(stroke) < _cost(old)) keys[keysym] = stroke;
    }
  }

  final _groups = <int, Map<int, KeyStroke>>{};

  static int _cost(KeyStroke s) => (s.shift ? 1 : 0) + (s.altGr ? 2 : 0);

  static const _dead = {
    'grave': 0xfe50,
    'acute': 0xfe51,
    'circumflex': 0xfe52,
    'tilde': 0xfe53,
    'diaeresis': 0xfe57,
    'cedilla': 0xfe5b,
  };

  /// Letras que se forman con tecla muerta, y el acento suelto con espacio.
  static const _composed = {
    'grave': ('àèìòùÀÈÌÒÙ`', 'aeiouAEIOU '),
    'acute': ('áéíóúýÁÉÍÓÚÝ´', 'aeiouyAEIOUY '),
    'circumflex': ('âêîôûÂÊÎÔÛ^', 'aeiouAEIOU '),
    'tilde': ('ãõñÃÕÑ~', 'aonAON '),
    'diaeresis': ('äëïöüÄËÏÖÜ¨', 'aeiouAEIOU '),
    'cedilla': ('çÇ¸', 'cC '),
  };

  static final _compositions = {
    for (final MapEntry(key: dead, value: (made, bases)) in _composed.entries)
      for (var i = 0; i < made.length; i++)
        made.codeUnitAt(i): (_dead[dead]!, bases.codeUnitAt(i)),
  };

  /// Keysym de X11 de un carácter, o 0 si es de control.
  static int keysymOf(int rune) => switch (rune) {
    0x0a || 0x0d => 0xff0d,
    0x09 => 0xff09,
    < 0x20 || >= 0x7f && < 0xa0 => 0,
    <= 0xff => rune,
    _ => 0x01000000 | rune,
  };

  /// Teclas que escriben [rune] con la distribución [group], o `null` si no se
  /// puede con ella.
  List<KeyStroke>? strokes(int rune, {int group = 0}) {
    final keys = _groups[group] ?? _groups[0];
    if (keys == null) return null;
    final direct = keys[keysymOf(rune)];
    if (direct != null) return [direct];
    if (_compositions[rune] case (final dead, final base)) {
      final d = keys[dead], b = keys[base];
      if (d != null && b != null) return [d, b];
    }
    return null;
  }
}
