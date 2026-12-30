import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/core/keys.dart';
import 'package:remoto/core/signaling.dart';
import 'package:remoto/host/input/injector.dart';
import 'package:remoto/host/input_receiver.dart';
import 'package:remoto/viewer/key_translator.dart';
import 'package:remoto/viewer/text_diff.dart';
import 'package:remoto/viewer/touch_controller.dart';

class FakeTarget implements TouchTarget {
  final log = <String>[];
  @override
  Rect videoRect = const Rect.fromLTWH(0, 0, 1000, 500);
  @override
  void moveTo(Offset p) =>
      log.add('m ${p.dx.toStringAsFixed(2)} ${p.dy.toStringAsFixed(2)}');
  @override
  void button(int b, bool d) => log.add('b$b ${d ? 'abajo' : 'arriba'}');
  @override
  void scroll(double dx, double dy) => log.add(dy > 0 ? 'baja' : 'sube');
  @override
  void zoom(double f, Offset c, Offset p) =>
      log.add(f > 1 ? 'acerca' : 'aleja');
}

class FakeInjector extends Injector {
  final log = <String>[];
  @override
  Future<String?> problem() async => null;
  @override
  void move(Offset p) => log.add('m ${p.dx} ${p.dy}');
  @override
  void button(int b, bool d) => log.add('b$b $d');
  @override
  void scroll(double dx, double dy) => log.add('w $dy');
  @override
  void key(int hid, bool d) => log.add('k${hid.toRadixString(16)} $d');
  @override
  void text(String t) => log.add('x$t');
}

int hid(PhysicalKeyboardKey k) => k.usbHidUsage;

void main() {
  group('teclado', () {
    late List<String> out;
    late KeyTranslator keys;
    void make({bool optionComposes = false}) {
      out = [];
      keys = KeyTranslator(
        optionComposes: optionComposes,
        send: (m) => out.add(
          m['t'] == 'x'
              ? 'texto ${m['s']}'
              : '${m['d'] == true ? '+' : '-'}'
                    '${PhysicalKeyboardKey.findKeyByCode(m['c'] as int)!.debugName}',
        ),
      );
    }

    setUp(make);
    final a = hid(PhysicalKeyboardKey.keyA);
    final n2 = hid(PhysicalKeyboardKey.digit2);

    test('Shift+letra es solo texto', () {
      keys
        ..down(hidShift, null)
        ..down(a, 'Ñ')
        ..up(a)
        ..up(hidShift);
      expect(out, ['texto Ñ']);
    });

    test('atajo Ctrl+A va como teclas', () {
      keys
        ..down(hidControl, null)
        ..down(a, 'a')
        ..up(a)
        ..up(hidControl);
      expect(out, ['+Control Left', '+Key A', '-Key A', '-Control Left']);
    });

    test('AltGr+2 escribe @ aunque Windows agregue Ctrl', () {
      keys
        ..down(hidControl, null)
        ..down(hidAltGr, null)
        ..down(n2, '@')
        ..up(n2)
        ..up(hidAltGr)
        ..up(hidControl);
      expect(out, ['texto @']);
    });

    test('Option escribe símbolos en Mac, Alt es atajo en Windows', () {
      make(optionComposes: true);
      keys
        ..down(hidAlt, null)
        ..down(n2, '@')
        ..up(n2)
        ..up(hidAlt);
      expect(out, ['texto @']);
      make();
      keys
        ..down(hidAlt, null)
        ..down(a, 'a')
        ..up(a)
        ..up(hidAlt);
      expect(out.first, '+Alt Left');
    });

    test('la tecla Windows sola se transmite', () {
      keys
        ..down(hidMeta, null)
        ..up(hidMeta);
      expect(out, ['+Meta Left', '-Meta Left']);
    });

    test('Shift+clic presiona Shift antes', () {
      keys
        ..down(hidShift, null)
        ..flushModifiers()
        ..up(hidShift);
      expect(out, ['+Shift Left', '-Shift Left']);
    });

    test('Ctrl fijado en la barra + letra del teclado en pantalla', () {
      keys
        ..sticky.add(hidControl)
        ..text('c')
        ..text('c');
      expect(out, [
        '+Control Left',
        '+Key C',
        '-Key C',
        '-Control Left',
        'texto c',
      ]);
    });

    test('al perder el foco no quedan teclas presionadas', () {
      keys
        ..down(hidControl, null)
        ..down(a, 'a')
        ..releaseAll();
      expect(out.where((s) => s.startsWith('+')).length, 2);
      expect(out.where((s) => s.startsWith('-')).length, 2);
    });

    test('todas las plataformas conocen las teclas básicas', () {
      final basic = [
        for (var h = 0x70004; h <= 0x7002c; h++) h,
        for (var h = 0x7003a; h <= 0x70045; h++) h,
        for (var h = 0x7004a; h <= 0x70052; h++) h,
        for (var h = 0x700e0; h <= 0x700e7; h++) h,
      ];
      for (final map in [hidToWindowsScan, hidToMacKeyCode, hidToX11KeyCode]) {
        expect(basic.where((h) => !map.containsKey(h)), isEmpty);
      }
      expect(hidToWindowsScan[hid(PhysicalKeyboardKey.arrowLeft)], 0xe04b);
    });
  });

  test('diferencia de texto del teclado en pantalla', () {
    expect(textDiff('xxhol', 'xxhola'), (erase: 0, insert: 'a'));
    expect(textDiff('xxhola', 'xxhol'), (erase: 1, insert: ''));
    expect(textDiff('xxaño', 'xxaños 😀'), (erase: 0, insert: 's 😀'));
    expect(textDiff('xxcaza', 'xxcasa'), (erase: 2, insert: 'sa'));
  });

  group('táctil', () {
    late FakeTarget t;
    late TouchController c;
    void make(bool trackpad) {
      t = FakeTarget();
      c = TouchController(t, trackpad: trackpad);
    }

    testWidgets('directo: clic donde se toca', (_) async {
      make(false);
      c
        ..down(1, const Offset(250, 250))
        ..up(1);
      expect(t.log, ['m 0.25 0.50', 'b0 abajo', 'b0 arriba']);
    });

    testWidgets('directo: arrastrar', (_) async {
      make(false);
      c
        ..down(1, const Offset(100, 100))
        ..move(1, const Offset(200, 100))
        ..up(1);
      expect(t.log, ['m 0.10 0.20', 'b0 abajo', 'm 0.20 0.20', 'b0 arriba']);
    });

    testWidgets('directo: mantener es clic derecho', (tester) async {
      make(false);
      c.down(1, const Offset(100, 100));
      await tester.pump(const Duration(milliseconds: 500));
      c.up(1);
      expect(t.log, ['m 0.10 0.20', 'b2 abajo', 'b2 arriba']);
    });

    testWidgets('panel: mover no hace clic, tocar sí', (_) async {
      make(true);
      c
        ..down(1, const Offset(100, 100))
        ..move(1, const Offset(200, 100))
        ..up(1);
      expect(t.log, ['m 0.63 0.50']);
      c
        ..down(1, const Offset(10, 10))
        ..up(1);
      expect(t.log.skip(1), ['b0 abajo', 'b0 arriba']);
    });

    testWidgets('panel: mantener y mover arrastra', (tester) async {
      make(true);
      c.down(1, const Offset(100, 100));
      await tester.pump(const Duration(milliseconds: 500));
      c
        ..move(1, const Offset(200, 100))
        ..up(1);
      expect(t.log, ['b0 abajo', 'm 0.63 0.50', 'b0 arriba']);
    });

    testWidgets('dos dedos: clic derecho, desplazar y zoom', (_) async {
      make(true);
      c
        ..down(1, const Offset(100, 100))
        ..down(2, const Offset(200, 100))
        ..up(1)
        ..up(2);
      expect(t.log, ['b2 abajo', 'b2 arriba']);

      make(true);
      c
        ..down(1, const Offset(100, 200))
        ..down(2, const Offset(200, 200))
        ..move(1, const Offset(100, 170))
        ..move(2, const Offset(200, 170))
        ..up(1)
        ..up(2);
      expect(t.log.toSet(), {'baja'});

      make(true);
      c
        ..down(1, const Offset(100, 200))
        ..down(2, const Offset(200, 200))
        ..move(2, const Offset(300, 200))
        ..up(1)
        ..up(2);
      expect(t.log, ['acerca']);
    });
  });

  group('receptor', () {
    test('ignora basura y acota posiciones', () {
      final i = FakeInjector();
      final r = InputReceiver(i);
      for (final Json m in [
        {},
        {'t': 'm', 'x': 'a', 'y': 1},
        {'t': 'm', 'x': double.nan, 'y': 1},
        {'t': 'b', 'b': 7, 'd': true},
        {'t': 'k', 'c': 'x', 'd': true},
        {'t': 'x', 's': 'a' * 6000},
      ]) {
        r.handle(m);
      }
      expect(i.log, isEmpty);
      r
        ..handle({'t': 'm', 'x': 5, 'y': -1})
        ..handle({'t': 'w', 'dx': 0, 'dy': 1e9});
      expect(i.log, ['m 1.0 0.0', 'w 20.0']);
    });

    test('suelta todo si se corta la conexión', () {
      final i = FakeInjector();
      InputReceiver(i)
        ..handle({'t': 'b', 'b': 0, 'd': true})
        ..handle({'t': 'k', 'c': hidShift, 'd': true})
        ..releaseAll()
        ..releaseAll();
      expect(i.log, ['b0 true', 'k700e1 true', 'b0 false', 'k700e1 false']);
    });
  });

  test('direcciones de servidor', () {
    expect(normalizeServerUrl('remoto.cl'), 'wss://remoto.cl/ws');
    expect(normalizeServerUrl('192.168.1.5:8080'), 'ws://192.168.1.5:8080/ws');
    expect(normalizeServerUrl('localhost:8080'), 'ws://localhost:8080/ws');
    expect(normalizeServerUrl('https://a.cl/'), 'wss://a.cl/ws');
    expect(normalizeServerUrl('ftp://a.cl'), isNull);
    expect(normalizeServerUrl('  '), isNull);
  });
}
