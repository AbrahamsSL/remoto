import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/host/wayland/keymap.dart';

/// Extracto de las distribuciones reales `es` y `us`: código X11, grupo,
/// nivel y keysym.
const _es = [
  38, 0, 0, 0x61, 38, 0, 1, 0x41, // a A
  47, 0, 0, 0xf1, 47, 0, 1, 0xd1, // ñ Ñ
  48, 0, 0, 0xfe51, 48, 0, 1, 0xfe57, // ´ ¨ muertas
  30, 0, 0, 0x75, 30, 0, 1, 0x55, // u U
  24, 0, 2, 0x40, 11, 0, 2, 0x40, // @ con AltGr
  26, 0, 2, 0x010020ac, // €
  21, 0, 1, 0xbf, // ¿ con Mayús
  65, 0, 0, 0x20, 36, 0, 0, 0xff0d,
];
const _us = [38, 1, 0, 0x61, 38, 1, 1, 0x41, 11, 1, 1, 0x40];

void main() {
  final map = Keymap([..._es, ..._us]);
  List<KeyStroke>? of(String s, {int group = 0}) =>
      map.strokes(s.runes.single, group: group);

  test('letras, ñ y símbolos con sus modificadores', () {
    expect(of('a'), [const KeyStroke(30)]);
    expect(of('A'), [const KeyStroke(30, shift: true)]);
    expect(of('ñ'), [const KeyStroke(39)]);
    expect(of('Ñ'), [const KeyStroke(39, shift: true)]);
    expect(of('¿'), [const KeyStroke(13, shift: true)]);
    expect(of('@'), [const KeyStroke(16, altGr: true)]);
    expect(of('€'), [const KeyStroke(18, altGr: true)]);
    expect(of('\n'), [const KeyStroke(28)]);
  });

  test('acentos con tecla muerta', () {
    expect(of('á'), [const KeyStroke(40), const KeyStroke(30)]);
    expect(of('Á'), [const KeyStroke(40), const KeyStroke(30, shift: true)]);
    expect(of('ü'), [const KeyStroke(40, shift: true), const KeyStroke(22)]);
    expect(of('´'), [const KeyStroke(40), const KeyStroke(57)]);
  });

  test('respeta la distribución activa', () {
    expect(of('@', group: 1), [const KeyStroke(3, shift: true)]);
    expect(of('ñ', group: 1), isNull);
    expect(of('á', group: 1), isNull);
    expect(of('ñ', group: 7), of('ñ'), reason: 'grupo desconocido');
  });

  test('lo que no se puede escribir', () {
    expect(of('你'), isNull);
    expect(of('\u0007'), isNull);
    expect(Keymap(const []).strokes(0x61), isNull);
  });
}
