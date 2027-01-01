/// Arranque automático no disponible en web.
class Autostart {
  static bool get supported => false;
  static Future<bool> isEnabled() async => false;
  static Future<void> setEnabled(bool enabled) async {}
  static Future<void> refresh() async {}
}
