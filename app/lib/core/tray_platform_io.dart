import 'dart:io';

import '../host/host_service.dart';
import 'settings.dart';
import 'tray_controller.dart';
import 'tray_linux.dart';

/// Crea el controlador de bandeja para Linux y Windows.
TrayController? createDesktopTrayController(
  Settings settings,
  HostService host,
) {
  if (Platform.isLinux) {
    return TrayController(
      settings: settings,
      host: host,
      window: MethodChannelWindowDriver(),
      tray: LinuxTrayDriver(),
    );
  }
  if (Platform.isWindows) {
    return TrayController(
      settings: settings,
      host: host,
      window: MethodChannelWindowDriver(),
      tray: MethodChannelTrayDriver(),
    );
  }
  return null;
}
