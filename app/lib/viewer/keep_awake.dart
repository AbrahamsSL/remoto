import 'package:flutter/foundation.dart';

import '../host/input/android_injector.dart' show androidHost;

/// Mantiene encendida la pantalla del teléfono mientras alguien lo pida.
///
/// Se cuenta porque, al reconectar, la página nueva lo pide antes de que la
/// anterior lo suelte.
abstract final class KeepAwake {
  static int _holders = 0;

  static void acquire() {
    if (_holders++ == 0) _apply(true);
  }

  static void release() {
    if (--_holders == 0) _apply(false);
  }

  static void _apply(bool on) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    androidHost.invokeMethod<void>('keepScreenOn', on).ignore();
  }
}
