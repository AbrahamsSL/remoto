import '../host/host_service.dart';
import 'settings.dart';
import 'tray_controller.dart';

/// En web no existe bandeja del sistema.
TrayController? createDesktopTrayController(
  Settings settings,
  HostService host,
) => null;
