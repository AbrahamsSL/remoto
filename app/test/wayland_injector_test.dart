@TestOn('linux')
library;

import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
// ignore: implementation_imports
import 'package:flutter_webrtc/src/native/media_stream_impl.dart';
import 'package:remoto/core/settings.dart';
import 'package:remoto/host/capture.dart';
import 'package:remoto/host/input/injector_native.dart';
import 'package:remoto/host/wayland/kde.dart';
import 'package:remoto/host/wayland/keymap.dart';
import 'package:remoto/host/wayland/wayland_injector.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_portal.dart';
import 'settings_test.dart' show FakeStore;

class FakeNative implements WaylandNative {
  final running = <String>[];
  final _lost = StreamController<String>.broadcast();
  bool brokenKeymap = false;

  @override
  Future<Keymap> keymap() async {
    if (brokenKeymap) throw PlatformException(code: 'x');
    return Keymap(const [
      38, 0, 0, 0x61, 38, 0, 1, 0x41, // a A
      47, 0, 0, 0xf1, 48, 0, 0, 0xfe51, 24, 0, 2, 0x40, // ñ ´ @
      38, 1, 0, 0x71, // en la segunda distribución, esa tecla es q
    ]);
  }

  @override
  Future<MediaStream> capture(ResourceHandle pipeWire, int node) async {
    pipeWire.toFile().closeSync();
    running.add('v$node');
    return MediaStreamNative('v$node', 'local');
  }

  @override
  Future<void> stop(MediaStream stream) async => running.remove(stream.id);

  @override
  Stream<String> get lost => _lost.stream;
}

void main() {
  late FakePortal portal;
  late DBusClient bus;
  late Settings settings;
  late FakeNative native;
  late WaylandInjector injector;
  final never = Completer<void>().future;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'hosting': true});
    settings = await Settings.load(store: FakeStore());
    portal = await FakePortal.start();
    bus = portal.connect();
    native = FakeNative();
    injector = WaylandInjector(bus, native, settings);
  });
  tearDown(() async {
    await bus.close();
    await portal.stop();
  });

  Future<ScreenShare> open() => injector.openScreens(cancelled: never);
  Future<List<String>> sent() async {
    await injector.problem();
    await bus.ping('org.freedesktop.portal.Desktop');
    final l = [...portal.log];
    portal.log.clear();
    return l;
  }

  Matcher refuses(String code) =>
      throwsA(isA<CaptureException>().having((e) => e.code, 'code', code));

  test('elige el método según la sesión', () {
    expect(isWaylandSession({'XDG_SESSION_TYPE': 'wayland'}), isTrue);
    expect(
      isWaylandSession({'XDG_SESSION_TYPE': 'x11', 'WAYLAND_DISPLAY': 'w'}),
      isFalse,
    );
    expect(isWaylandSession({'WAYLAND_DISPLAY': 'wayland-0'}), isTrue);
    expect(isWaylandSession({}), isFalse);
  });

  test('pantallas, cambio de monitor y coordenadas de cada una', () async {
    final share = await open();
    expect(share.monitors.map((m) => m.name), ['Pantalla 1', 'Pantalla 2']);
    final first = await share.start('41');
    injector.move(const Offset(1, 0));
    injector.selectMonitor('42');
    injector.move(const Offset(1, 0));
    injector.button(1, true);
    injector.button(2, true);
    expect(await sent(), [
      'PointerMotionAbsolute 41 1535.0 0.0',
      'PointerMotionAbsolute 42 1919.0 0.0',
      'PointerButton 274 1',
      'PointerButton 273 1',
    ]);
    await share.stop(first);
    await share.close();
    expect(native.running, isEmpty);
    expect(portal.openSessions, isEmpty);
    injector.button(0, true);
    expect(await sent(), isEmpty);
  });

  test('escribe con ñ, acentos y AltGr', () async {
    await open();
    injector.text('ñáA@');
    String press(int c) => 'KeyboardKeycode $c 1';
    String release(int c) => 'KeyboardKeycode $c 0';
    expect(await sent(), [
      press(39), release(39), // ñ
      press(40), release(40), press(30), release(30), // ´ a
      press(42), press(30), release(30), release(42), // Mayús+a
      press(100), press(16), release(16), release(100), // AltGr+q
    ]);
    injector.text('你');
    expect(await sent(), [
      'KeyboardKeysym 16797536 1',
      'KeyboardKeysym 16797536 0',
    ]);
  });

  test('KDE: sigue la distribución activa y compensa la rueda', () async {
    final kde = await portal.addKde('6.6.0', 0);
    await open();
    injector.scroll(0, 1);
    injector.scroll(-0.5, 0.1);
    expect(await sent(), [
      'PointerAxisDiscrete 0 15',
      'PointerAxisDiscrete 0 1',
      'PointerAxisDiscrete 1 -7',
    ]);
    await kde.switchLayout(1);
    await sent();
    injector.text('q');
    expect(await sent(), ['KeyboardKeycode 30 1', 'KeyboardKeycode 30 0']);
  });

  test('rueda según la versión de KDE', () {
    int unit(String v) => KdeDesktop.wheelUnitFor('KWin version: $v\n');
    expect([unit('5.27.11'), unit('6.6.4'), unit('6.7.5')], [15, 15, 15]);
    expect([unit('6.7.90'), unit('6.8.0'), unit('7.0.0')], [1, 1, 1]);
    expect(KdeDesktop.wheelUnitFor('otra cosa'), 1);
  });

  test('en otros escritorios la rueda va en pasos', () async {
    await open();
    injector.scroll(0, 0.6);
    injector.scroll(0, 0.6);
    expect(await sent(), ['PointerAxisDiscrete 0 1']);
  });

  test('autorizar de antemano deja entrar sin preguntar', () async {
    expect(await injector.problem(), contains('Autorízalo'));
    expect(injector.permissionAction, 'Autorizar');
    expect(await injector.willAsk, isTrue);
    await injector.openPermissionSettings();
    expect(portal.openSessions, isEmpty);
    expect(await injector.problem(), isNull);
    expect(await injector.willAsk, isFalse);
    await open();
    expect(portal.dialogs, 1);
  });

  test('si no quiso que se recuerde, no se insiste', () async {
    portal.remember = false;
    await injector.openPermissionSettings();
    expect(await injector.problem(), isNull);
    expect(await injector.willAsk, isTrue);
  });

  test('apagar el control borra el permiso', () async {
    await injector.openPermissionSettings();
    await settings.setHosting(false);
    await settings.setHosting(true);
    await open();
    expect(portal.dialogs, 2);
  });

  test('rechazado y sin portal: motivo claro', () async {
    portal.answer = 1;
    await expectLater(open(), refuses('portal_denied'));
    portal.version = 0;
    final other = WaylandInjector(bus, native, settings);
    await expectLater(
      other.openScreens(cancelled: never),
      refuses('portal_missing'),
    );
    expect(await other.problem(), contains('xdg-desktop-portal'));
    expect(other.permissionAction, isNull);
  });

  test('si quien llama se va, se retira la pregunta', () async {
    portal.answer = null;
    final gone = Completer<void>();
    final opening = injector.openScreens(cancelled: gone.future);
    while (portal.dialogs == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    gone.complete();
    await expectLater(opening, refuses('portal_denied'));
    expect(portal.closedRequests, hasLength(1));
  });

  test('cerrar desde el escritorio termina la conexión', () async {
    final share = await open();
    await portal.closeSessions();
    await share.ended!.timeout(const Duration(seconds: 2));
    injector.button(0, true);
    expect(await sent(), isEmpty);
  });

  test('si se corta el video, termina la conexión', () async {
    final share = await open();
    await share.start('41');
    native._lost.add('otra');
    native._lost.add('v41');
    await share.ended!.timeout(const Duration(seconds: 2));
    final limit = DateTime.now().add(const Duration(seconds: 2));
    while (portal.openSessions.isNotEmpty && DateTime.now().isBefore(limit)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(portal.openSessions, isEmpty);
  });

  test('un fallo tras el permiso no deja la sesión abierta', () async {
    native.brokenKeymap = true;
    await expectLater(open(), throwsA(isA<PlatformException>()));
    expect(portal.openSessions, isEmpty);
  });

  test(
    'close espera a guardar el nuevo restore_token antes de cerrar D-Bus',
    () async {
      final testBus = portal.connect();
      final testInjector = WaylandInjector(testBus, native, settings);
      await testInjector.openPermissionSettings();
      expect(portal.dialogs, 1);
      expect(await settings.readPortalToken(), 'permiso-1');

      portal.startGate = Completer();
      final opening = testInjector.openScreens(cancelled: never);
      while (portal.starts < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }

      final closing = testInjector.close();
      await pumpEventQueue();
      portal.startGate!.complete();
      await expectLater(opening, refuses('portal_denied'));
      await closing;
      expect(await settings.readPortalToken(), 'permiso-2');
      expect(portal.openSessions, isEmpty);

      // Una sesión nueva reutiliza el permiso guardado sin volver a preguntar.
      portal.startGate = null;
      final share = await open();
      expect(portal.dialogs, 1);
      await share.close();
    },
  );
}
