@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:remoto/core/settings.dart';
import 'package:remoto/core/video_quality.dart';
import 'package:remoto/ui/login_dialog.dart';
import 'package:remoto/viewer/viewer_page.dart';
import 'package:remoto/viewer/viewer_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'settings_test.dart' show FakeStore;

class LeavingSession extends ChangeNotifier implements ViewerSession {
  LeavingSession({this.canLeave = true, this.hasLogin = true});
  final bool canLeave, hasLogin;
  bool confirms = true;
  final left = <LeaveMode>[];
  final logins = <(String, String)>[];

  @override
  final renderer = RTCVideoRenderer();
  @override
  ViewerPhase phase = ViewerPhase.connected;
  @override
  bool retryable = false, wasConnected = true, loginWrong = false;
  @override
  String? error;
  @override
  VideoQuality get quality => VideoQuality.auto;
  @override
  late final info = RemoteInfo({
    'name': 'PC',
    'os': 'linux',
    'monitor': '1',
    'monitors': <Object>[],
    'leave': canLeave,
    'login': hasLogin,
  });

  @override
  Future<bool> leave(LeaveMode mode) async {
    left.add(mode);
    return confirms && phase == ViewerPhase.connected;
  }

  @override
  Future<void> submitLogin(String user, String password) async =>
      logins.add((user, password));

  void change(ViewerPhase next) {
    phase = next;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation i) => null;
}

void main() {
  late Settings settings;
  final android = TargetPlatformVariant.only(TargetPlatform.android);

  Future<void> open(WidgetTester t, LeavingSession s) async {
    SharedPreferences.setMockInitialValues({});
    settings = await Settings.load(store: FakeStore());
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => ViewerPage(
                    settings: settings,
                    session: s,
                    remember: false,
                  ),
                ),
              ),
              child: const Text('inicio'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('inicio'));
    await settle(t);
  }

  const question = '¿Cómo quieres salir?';

  testWidgets('el botón atrás del celular pregunta y no sale todavía', (
    t,
  ) async {
    final s = LeavingSession();
    await open(t, s);
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.text(question), findsOneWidget);
    await t.tap(find.text('Seguir conectado'));
    await settle(t);
    expect(find.text(question), findsNothing);
    expect(find.byType(ViewerPage), findsOneWidget);
    expect(s.left, isEmpty);
  }, variant: android);

  testWidgets('reposo y corte se piden al otro equipo antes de salir', (
    t,
  ) async {
    for (final (option, mode) in [
      ('Dejar en reposo', LeaveMode.rest),
      ('Cortar la sesión', LeaveMode.lock),
    ]) {
      final s = LeavingSession();
      await open(t, s);
      await t.tap(find.byTooltip('Desconectar'));
      await settle(t);
      await t.tap(find.text(option));
      await settle(t);
      expect(s.left, [mode]);
      expect(find.byType(ViewerPage), findsNothing);
      await t.pumpWidget(const SizedBox());
    }
  }, variant: android);

  testWidgets('si el corte no se confirma, avisa antes de salir', (t) async {
    final s = LeavingSession()..confirms = false;
    await open(t, s);
    await t.binding.handlePopRoute();
    await settle(t);
    await t.tap(find.text('Cortar la sesión'));
    await settle(t);
    expect(find.text('No se confirmó el corte'), findsOneWidget);
    await t.tap(find.text('Seguir conectado'));
    await settle(t);
    expect(find.byType(ViewerPage), findsOneWidget);
    // Se puede volver a intentar.
    s.confirms = true;
    await t.binding.handlePopRoute();
    await settle(t);
    await t.tap(find.text('Cortar la sesión'));
    await settle(t);
    expect(find.byType(ViewerPage), findsNothing);
  }, variant: android);

  testWidgets('si la red cae con la pregunta abierta, no se pierde', (t) async {
    final s = LeavingSession();
    await open(t, s);
    await t.binding.handlePopRoute();
    await settle(t);
    s
      ..retryable = true
      ..change(ViewerPhase.ended);
    await t.pump(const Duration(seconds: 5));
    await t.tap(find.text('Cortar la sesión'));
    await settle(t);
    expect(find.text('No se confirmó el corte'), findsOneWidget);
    await t.tap(find.text('Salir igual'));
    await settle(t);
    expect(find.byType(ViewerPage), findsNothing);
  }, variant: android);

  testWidgets('sin contraseña creada lo advierte y solo desconecta', (t) async {
    final s = LeavingSession(hasLogin: false);
    await open(t, s);
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.textContaining('aún no la has creado'), findsOneWidget);
    await t.tap(find.text('Cortar la sesión'));
    await settle(t);
    expect(s.left, isEmpty);
    expect(find.byType(ViewerPage), findsNothing);
  }, variant: android);

  testWidgets('con una versión anterior al otro lado no pregunta', (t) async {
    await open(t, LeavingSession(canLeave: false));
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.text(question), findsNothing);
    expect(find.byType(ViewerPage), findsNothing);
  }, variant: android);

  testWidgets('pide usuario y contraseña, y avisa si están mal', (t) async {
    final s = LeavingSession()..phase = ViewerPhase.login;
    await open(t, s);
    await t.enterText(find.widgetWithText(TextField, 'Usuario'), 'ana');
    await t.enterText(
      find.widgetWithText(TextField, 'Contraseña'),
      'secreta-1',
    );
    await t.tap(find.text('Entrar'));
    expect(s.logins, [('ana', 'secreta-1')]);
    s
      ..loginWrong = true
      ..change(ViewerPhase.login);
    await t.pump();
    expect(find.text('Usuario o contraseña incorrectos'), findsOneWidget);
  }, variant: android);

  testWidgets('crear credenciales exige largo mínimo y repetirla', (t) async {
    SharedPreferences.setMockInitialValues({});
    settings = await Settings.load(store: FakeStore());
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: LoginDialog(settings: settings)),
      ),
    );
    Future<void> fill(String user, String a, String b) async {
      await t.enterText(find.widgetWithText(TextField, 'Usuario'), user);
      await t.enterText(find.widgetWithText(TextField, 'Contraseña'), a);
      await t.enterText(
        find.widgetWithText(TextField, 'Repite la contraseña'),
        b,
      );
      await t.tap(find.text('Guardar'));
      await t.pump();
    }

    await fill('', 'corta', 'otra');
    expect(find.text('Escribe un usuario'), findsOneWidget);
    expect(find.text('Usa al menos 8 caracteres'), findsOneWidget);
    expect(find.text('No coincide'), findsOneWidget);
    expect(settings.login, isNull);
  });
}

/// Como pumpAndSettle, que aquí no termina: el video muestra un indicador.
Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 5; i++) {
    await t.pump(const Duration(milliseconds: 200));
  }
}
