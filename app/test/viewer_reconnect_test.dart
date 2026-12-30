@TestOn('vm')
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:remoto/core/settings.dart';
import 'package:remoto/viewer/reconnect.dart';
import 'package:remoto/viewer/viewer_page.dart';
import 'package:remoto/viewer/viewer_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'settings_test.dart' show FakeStore;

class FakeSession extends ChangeNotifier implements ViewerSession {
  FakeSession(this.made) {
    made.add(this);
  }
  final List<FakeSession> made;
  @override
  final renderer = RTCVideoRenderer();
  @override
  ViewerPhase phase = ViewerPhase.connecting;
  @override
  bool retryable = false, wasConnected = false;
  @override
  String? error;
  @override
  ViewerSession again() => FakeSession(made);

  void connect() {
    phase = ViewerPhase.connected;
    wasConnected = true;
    notifyListeners();
  }

  void end({required bool retry}) {
    phase = ViewerPhase.ended;
    error = 'motivo';
    retryable = retry;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation i) => null;
}

void main() {
  late List<FakeSession> made;
  late Settings settings;
  late List<Object?> awake;

  Future<void> open(WidgetTester t) async {
    made = [];
    awake = [];
    SharedPreferences.setMockInitialValues({});
    settings = await Settings.load(store: FakeStore());
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('remoto/host'),
      (c) async {
        if (c.method == 'keepScreenOn') awake.add(c.arguments);
        return null;
      },
    );
    await t.pumpWidget(
      MaterialApp(
        home: ViewerPage(
          settings: settings,
          session: FakeSession(made),
          remember: false,
        ),
      ),
    );
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 5));
  }

  final android = TargetPlatformVariant.only(TargetPlatform.android);

  test('insiste algo más de un minuto y se rinde', () {
    var total = Duration.zero, n = 0;
    for (Duration? d; (d = reconnectDelay(n)) != null; n++) {
      total += d!;
    }
    expect(n, 8);
    expect(total.inSeconds, inInclusiveRange(60, 90));
  });

  testWidgets('tras un corte reconecta solo, sin apagar la pantalla', (
    t,
  ) async {
    await open(t);
    made.last
      ..connect()
      ..end(retry: true);
    await t.pump();
    expect(find.textContaining('Reconectando'), findsOneWidget);
    expect(find.text('Reintentar'), findsNothing);
    await t.pump(const Duration(milliseconds: 1100));
    await t.pump();
    expect(made, hasLength(2));
    expect(find.byType(ViewerPage), findsOneWidget);
    expect(awake, [true]);
    await close(t);
    expect(awake, [true, false]);
  }, variant: android);

  testWidgets('se rinde después del último intento', (t) async {
    await open(t);
    made.last
      ..connect()
      ..end(retry: true);
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(seconds: 16));
      await t.pump();
      expect(made, hasLength(i + 2));
      made.last.end(retry: true);
      await t.pump();
    }
    expect(find.text('Reintentar'), findsOneWidget);
    expect(awake, [true, false]);
    await t.pump(const Duration(minutes: 1));
    expect(made, hasLength(9));
    await close(t);
  }, variant: android);

  testWidgets('no insiste si alguien cerró, ni si nunca conectó', (t) async {
    await open(t);
    made.last
      ..connect()
      ..end(retry: false);
    await t.pump(const Duration(minutes: 1));
    expect(made, hasLength(1));
    expect(find.text('Reintentar'), findsOneWidget);
    await close(t);

    await open(t);
    made.last.end(retry: true);
    await t.pump(const Duration(minutes: 1));
    expect(made, hasLength(1));
    await close(t);
  }, variant: android);

  testWidgets('cancelar detiene los reintentos', (t) async {
    await open(t);
    made.last
      ..connect()
      ..end(retry: true);
    await t.pump();
    expect(find.text('Cancelar'), findsOneWidget);
    await close(t);
    expect(made, hasLength(1));
  }, variant: android);

  testWidgets('en segundo plano espera a volver', (t) async {
    await open(t);
    made.last.connect();
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    made.last.end(retry: true);
    await t.pump(const Duration(minutes: 2));
    expect(made, hasLength(1));
    for (final s in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pump();
    await t.pump();
    expect(made, hasLength(2));
    await close(t);
  }, variant: android);
}
