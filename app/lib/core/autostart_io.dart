import 'dart:io';

import 'package:flutter/services.dart';

/// Gestiona la opción "Abrir al iniciar sesión" en Linux (XDG Autostart) y
/// Windows (clave de registro del usuario actual). Desactivada por defecto.
class Autostart {
  static const _channel = MethodChannel('cl.remoto/autostart');

  static bool get supported => Platform.isLinux || Platform.isWindows;

  static Future<bool> isEnabled() async {
    if (Platform.isLinux) return LinuxAutostart().isEnabled();
    if (Platform.isWindows) {
      return (await _channel.invokeMethod<bool>('isEnabled')) ?? false;
    }
    return false;
  }

  static Future<void> setEnabled(bool enabled) async {
    if (Platform.isLinux) return LinuxAutostart().setEnabled(enabled);
    if (Platform.isWindows) {
      await _channel.invokeMethod<void>('setEnabled', enabled);
    }
  }
}

/// Implementación XDG Autostart para Linux (`~/.config/autostart/`).
class LinuxAutostart {
  LinuxAutostart({String? autostartDir, String? executablePath})
    : _dir = autostartDir ?? _defaultDir(),
      _executable = executablePath ?? Platform.resolvedExecutable;

  static const desktopFileName = 'cl.remoto.remoto.desktop';

  final String _dir;
  final String _executable;

  static String _defaultDir() {
    final xdg = Platform.environment['XDG_CONFIG_HOME'];
    if (xdg != null && xdg.isNotEmpty) return '$xdg/autostart';
    final home = Platform.environment['HOME'] ?? '';
    return '$home/.config/autostart';
  }

  File get desktopFile => File('$_dir/$desktopFileName');

  Future<bool> isEnabled() => desktopFile.exists();

  Future<void> setEnabled(bool enabled) async {
    final file = desktopFile;
    if (!enabled) {
      if (await file.exists()) await file.delete();
      return;
    }
    await file.parent.create(recursive: true);
    final escapedExec = _executable.replaceAll('"', r'\"');
    final content =
        '''[Desktop Entry]
Type=Application
Version=1.0
Name=Remoto
Comment=Control remoto entre tus equipos
Exec="$escapedExec"
Terminal=false
X-GNOME-Autostart-enabled=true
''';
    await file.writeAsString(content);
  }
}
