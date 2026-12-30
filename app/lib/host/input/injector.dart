import 'dart:ui';

import 'injector_stub.dart'
    if (dart.library.ffi) 'injector_native.dart'
    as impl;

/// Mueve el mouse y escribe en este equipo.
abstract class Injector {
  /// El de esta plataforma, o `null` si no se puede controlar (iOS, web).
  static Injector? create() => impl.createInjector();

  /// Por qué no se puede controlar ahora, en palabras para el usuario.
  Future<String?> problem();

  /// Abre el ajuste del sistema que resuelve [problem], si existe.
  Future<void> openPermissionSettings() async {}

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

  void dispose() {}
}
