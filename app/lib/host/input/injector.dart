import 'dart:ui';

import '../../core/settings.dart';
import '../capture.dart';

import 'injector_stub.dart'
    if (dart.library.ffi) 'injector_native.dart'
    as impl;

/// Mueve el mouse y escribe en este equipo.
abstract class Injector {
  /// El de esta plataforma, o `null` si no se puede controlar (iOS, web).
  static Injector? create(Settings settings) => impl.createInjector(settings);

  /// Por qué no se puede controlar ahora, en palabras para el usuario.
  Future<String?> problem();

  /// Botón que resuelve [problem], si lo hay.
  String? get permissionAction => null;
  Future<void> openPermissionSettings() async {}

  /// El sistema va a preguntar en pantalla antes de compartir.
  Future<bool> get willAsk async => false;

  /// Prepara las pantallas para una conexión. Si termina [cancelled] mientras
  /// el sistema pide permiso, retira la pregunta.
  Future<ScreenShare> openScreens({required Future<void> cancelled}) =>
      SystemShare.open();

  /// Elige la pantalla capturada, con el identificador que usa WebRTC.
  void selectMonitor(String? sourceId) {}

  /// Posición relativa a la pantalla elegida, de 0 a 1.
  void move(Offset position);

  /// 0 izquierdo, 1 central, 2 derecho.
  void button(int button, bool down);

  /// Pasos de rueda; positivo es hacia abajo y a la derecha.
  void scroll(double dx, double dy);

  void key(int hid, bool down);
  void text(String text);

  /// Botones de navegación de Android: back, home, recents.
  void nav(String action) {}

  /// Cierra sesiones y conexiones pendientes antes de terminar la app.
  Future<void> close() async => dispose();

  void dispose() {}
}
