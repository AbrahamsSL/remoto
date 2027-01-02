@TestOn('vm')
library;

import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:remoto/core/settings.dart';
import 'package:remoto/viewer/view_layout.dart';
import 'package:remoto/viewer/viewer_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'leave_test.dart' show LeavingSession, settle;
import 'settings_test.dart' show FakeStore;

void main() {
  test('computeVideoRect soporta contain, cover, fill y escala libre 0.5..6', () {
    const viewport = Size(400, 800);
    final contain = computeVideoRect(
      videoWidth: 1920,
      videoHeight: 1080,
      rotation: 0,
      viewport: viewport,
      fitMode: ViewFitMode.contain,
      zoom: 1,
      pan: Offset.zero,
    );
    expect(contain.width, closeTo(400, 0.1));
    expect(contain.height, closeTo(225, 0.1));

    final shrunk = computeVideoRect(
      videoWidth: 1920,
      videoHeight: 1080,
      rotation: 0,
      viewport: viewport,
      fitMode: ViewFitMode.contain,
      zoom: 0.5,
      pan: Offset.zero,
    );
    expect(shrunk.width, closeTo(200, 0.1));
    expect(shrunk.height, closeTo(112.5, 0.1));

    final cover = computeVideoRect(
      videoWidth: 1920,
      videoHeight: 1080,
      rotation: 0,
      viewport: viewport,
      fitMode: ViewFitMode.cover,
      zoom: 1,
      pan: Offset.zero,
    );
    expect(cover.height, closeTo(800, 0.1));
    expect(cover.width, greaterThan(viewport.width));

    final fill = computeVideoRect(
      videoWidth: 1920,
      videoHeight: 1080,
      rotation: 0,
      viewport: viewport,
      fitMode: ViewFitMode.fill,
      zoom: 1,
      pan: Offset.zero,
    );
    expect(fill.size, viewport);

    // Al encoger (<100%), el pan siempre vuelve al centro (0,0).
    expect(
      clampViewPan(
        videoRect: shrunk,
        viewport: viewport,
        pan: const Offset(100, -50),
      ),
      Offset.zero,
    );
  });

  final android = TargetPlatformVariant.only(TargetPlatform.android);

  testWidgets(
    'Android: panel de redimensión y detección automática de mouse/teclado',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load(store: FakeStore());
      final s = LeavingSession();

      await t.pumpWidget(
        MaterialApp(
          home: ViewerPage(settings: settings, session: s, remember: false),
        ),
      );
      await settle(t);

      // Abrir controles de tamaño de vista y cambiar a "Estirar".
      await t.tap(find.byTooltip('Redimensionar vista'));
      await settle(t);
      expect(find.text('Tamaño de vista (100%)'), findsOneWidget);
      await t.tap(find.text('Estirar'));
      await settle(t);
      await t.tap(find.text('Restablecer'));
      await settle(t);
      Navigator.of(t.element(find.text('Restablecer'))).pop();
      await settle(t);

      // Detectar mouse físico mediante evento de ratón.
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(100, 100));
      await mouse.moveTo(const Offset(120, 120));
      await settle(t);
      expect(find.byTooltip('Mouse físico detectado'), findsOneWidget);

      // Detectar teclado físico al presionar una tecla.
      await t.sendKeyDownEvent(LogicalKeyboardKey.keyA);
      await t.sendKeyUpEvent(LogicalKeyboardKey.keyA);
      await settle(t);
      expect(find.byTooltip('Teclado físico detectado'), findsOneWidget);

      await t.pumpWidget(const SizedBox());
    },
    variant: android,
  );
}
