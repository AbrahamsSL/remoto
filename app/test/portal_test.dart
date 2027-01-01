@TestOn('linux')
library;

import 'dart:async';
import 'dart:ui';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/host/wayland/portal.dart';

import 'fake_portal.dart';

Matcher fails(PortalError e) =>
    throwsA(isA<PortalException>().having((x) => x.error, 'error', e));

void main() {
  late FakePortal portal;
  late DBusClient bus;
  late MemoryTokens tokens;
  setUp(() async {
    portal = await FakePortal.start();
    bus = portal.connect();
    tokens = MemoryTokens();
  });
  tearDown(() async {
    await bus.close();
    await portal.stop();
  });

  Future<PortalSession> open() async {
    final s = PortalSession.start(bus, tokens);
    await s.ready;
    return s;
  }

  /// Espera a que el portal haya atendido todo lo enviado.
  Future<void> flush() => PortalSession.available(bus);

  test('aceptado: un solo permiso para pantallas, mouse y teclado', () async {
    final s = await open();
    expect(portal.dialogs, 1);
    expect(s.streams.map((e) => (e.node, e.size)), [
      (41, const Size(1536, 864)),
      (42, const Size(1920, 1080)),
    ]);
    expect(s.canPoint && s.canType, isTrue);
    expect(portal.deviceOptions['persist_mode'], const DBusUint32(2));
    expect(portal.sourceOptions['multiple'], const DBusBoolean(true));
    expect(portal.sourceOptions['cursor_mode'], const DBusUint32(2));
    expect(tokens.token, 'permiso-1');
    (await s.openPipeWire()).toFile().closeSync();
    await s.close();
    expect(portal.openSessions, isEmpty);
  });

  test('el permiso guardado evita volver a preguntar y se renueva', () async {
    await (await open()).close();
    await (await open()).close();
    expect(portal.dialogs, 1);
    expect(tokens.token, 'permiso-2');
  });

  test('permiso vencido: vuelve a preguntar y guarda el nuevo', () async {
    tokens.token = 'viejo';
    await open();
    expect(portal.dialogs, 1);
    expect(tokens.token, 'permiso-1');
  });

  test('permiso vencido y rechazado: se borra', () async {
    tokens.token = 'viejo';
    portal.answer = 1;
    await expectLater(open(), fails(PortalError.denied));
    expect(tokens.token, isNull);
    expect(portal.openSessions, isEmpty);
  });

  test('rechazado', () async {
    portal.answer = 1;
    await expectLater(open(), fails(PortalError.denied));
    expect(portal.openSessions, isEmpty);
    expect(tokens.token, isNull);
  });

  test('error del escritorio no se confunde con un rechazo', () async {
    portal.answer = 2;
    await expectLater(open(), fails(PortalError.failed));
  });

  test('error transitorio o sin respuesta conserva el permiso guardado', () async {
    tokens.token = 'permiso-guardado';
    portal.answer = 2;
    await expectLater(open(), fails(PortalError.failed));
    expect(tokens.token, 'permiso-guardado');

    portal.answer = null;
    final s = PortalSession.start(
      bus,
      tokens,
      timeout: const Duration(milliseconds: 250),
    );
    await expectLater(s.ready, fails(PortalError.denied));
    expect(tokens.token, 'permiso-guardado');
  });

  test('sin respuesta: retira el aviso y cierra la sesión', () async {
    portal.answer = null;
    final s = PortalSession.start(
      bus,
      tokens,
      timeout: const Duration(milliseconds: 300),
    );
    await expectLater(s.ready, fails(PortalError.denied));
    expect(portal.closedRequests, hasLength(1));
    expect(portal.openSessions, isEmpty);
  });

  test('cancelar mientras pregunta retira el aviso', () async {
    portal.answer = null;
    final s = PortalSession.start(bus, tokens);
    while (portal.dialogs == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await s.close();
    await expectLater(s.ready, fails(PortalError.denied));
    expect(portal.closedRequests, hasLength(1));
    expect(portal.openSessions, isEmpty);
  });

  group('cortar con un permiso guardado en uso', () {
    Future<void> until(bool Function() ready) async {
      while (!ready()) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
    }

    setUp(() async {
      await (await open()).close();
      expect((portal.dialogs, tokens.token), (1, 'permiso-1'));
    });

    Future<void> nextDoesNotAsk() async {
      portal.startGate = null;
      final s = await open();
      expect(portal.dialogs, 1);
      await s.close();
      expect(portal.openSessions, isEmpty);
    }

    test('antes de la respuesta: la espera y guarda el siguiente', () async {
      portal.startGate = Completer();
      final s = PortalSession.start(bus, tokens);
      await until(() => portal.starts == 2);
      await s.close();
      portal.startGate!.complete();
      await expectLater(s.ready, fails(PortalError.denied));
      expect(tokens.token, 'permiso-2');
      expect(portal.openSessions, isEmpty);
      await nextDoesNotAsk();
    });

    test('justo después de la respuesta', () async {
      late PortalSession s;
      final slow = SlowTokens(tokens, () => s.close());
      s = PortalSession.start(bus, slow);
      await expectLater(s.ready, fails(PortalError.denied));
      expect(tokens.token, 'permiso-2');
      expect(portal.openSessions, isEmpty);
      await nextDoesNotAsk();
    });

    test('en cualquier momento de la apertura', () async {
      for (var ms = 0; ms < 25; ms++) {
        final s = PortalSession.start(bus, tokens);
        await Future<void>.delayed(Duration(milliseconds: ms));
        await s.close();
        await s.ready.catchError((_) {});
        expect(portal.openSessions, isEmpty, reason: '$ms ms');
      }
      await nextDoesNotAsk();
    });

    test('quien reconecta de inmediato tampoco ve el aviso', () async {
      portal.startGate = Completer();
      final a = PortalSession.start(bus, tokens);
      await until(() => portal.starts == 2);
      await a.close();
      // Otro que llega y se va mientras espera no adelanta al siguiente.
      final b = PortalSession.start(bus, tokens);
      await b.close();
      await expectLater(b.ready, fails(PortalError.denied));
      final c = PortalSession.start(bus, tokens);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(portal.starts, 2);
      final gate = portal.startGate!;
      portal.startGate = null;
      gate.complete();
      await c.ready;
      expect(portal.dialogs, 1);
      await c.close();
      expect(portal.openSessions, isEmpty);
    });

    test('si ya no servía y salió el aviso, lo retira', () async {
      portal
        ..validToken = null
        ..answer = null;
      final s = PortalSession.start(
        bus,
        tokens,
        grace: const Duration(milliseconds: 100),
      );
      await until(() => portal.dialogs == 2);
      await s.close();
      await expectLater(s.ready, fails(PortalError.denied));
      expect(portal.closedRequests, hasLength(1));
      expect(portal.openSessions, isEmpty);
      expect(tokens.token, isNull);
    });
  });

  test('cerrada desde el escritorio: avisa y deja de enviar', () async {
    final s = await open();
    await portal.closeSessions();
    await s.closed.timeout(const Duration(seconds: 2));
    s.button(0x110, true);
    await flush();
    expect(portal.log, isEmpty);
  });

  test('sin portal, o sin control remoto en él', () async {
    portal.version = 0;
    expect(await PortalSession.available(bus), isFalse);
    await expectLater(open(), fails(PortalError.missing));

    final empty = await FakePortal.start(published: false);
    final other = empty.connect();
    expect(await PortalSession.available(other), isFalse);
    await expectLater(
      PortalSession.start(other, tokens).ready,
      fails(PortalError.missing),
    );
    await other.close();
    await empty.stop();
  });

  test('portal antiguo que no guarda permisos', () async {
    portal.version = 1;
    tokens.token = 'intacto';
    await open();
    expect(portal.deviceOptions.keys, isNot(contains('persist_mode')));
    expect(portal.deviceOptions.keys, isNot(contains('restore_token')));
  });

  test('coordenadas lógicas de cada pantalla, en orden', () async {
    final s = await open();
    s.move(s.streams[0], const Offset(1, 1));
    s.move(s.streams[1], const Offset(0, 0.5));
    s.button(0x110, true);
    s.button(0x110, false);
    s.wheel(-2, horizontal: false);
    s.keycode(30, true);
    s.keycode(30, false);
    await flush();
    expect(portal.log, [
      'PointerMotionAbsolute 41 1535.0 863.0',
      'PointerMotionAbsolute 42 0.0 539.5',
      'PointerButton 272 1',
      'PointerButton 272 0',
      'PointerAxisDiscrete 0 -2',
      'KeyboardKeycode 30 1',
      'KeyboardKeycode 30 0',
    ]);
  });

  test('si el usuario solo permitió el mouse, no se envían teclas', () async {
    portal.devices = 2;
    final s = await open();
    s.keycode(30, true);
    s.button(0x110, true);
    await flush();
    expect(portal.log, ['PointerButton 272 1']);
  });
}
