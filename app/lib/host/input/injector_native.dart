import 'dart:io';

import '../../core/settings.dart';
import '../wayland/wayland_injector.dart';
import 'android_injector.dart';
import 'injector.dart';
import 'linux_injector.dart';
import 'macos_injector.dart';
import 'windows_injector.dart';

Injector? createInjector(Settings settings) {
  if (Platform.isWindows) return WindowsInjector();
  if (Platform.isMacOS) return MacInjector();
  if (Platform.isLinux) {
    return isWaylandSession(Platform.environment)
        ? WaylandInjector.system(settings)
        : LinuxInjector();
  }
  if (Platform.isAndroid) return AndroidInjector();
  return null;
}

bool isWaylandSession(Map<String, String> env) =>
    switch (env['XDG_SESSION_TYPE']) {
      'wayland' => true,
      'x11' => false,
      _ => (env['WAYLAND_DISPLAY'] ?? '').isNotEmpty,
    };
