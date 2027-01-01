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

  /// Si está activado, lo apunta a este ejecutable: al descomprimir una versión
  /// nueva en otra carpeta seguiría abriendo la anterior, o nada.
  static Future<void> refresh() async {
    if (await isEnabled()) await setEnabled(true);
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

  Future<bool> isEnabled() async {
    final file = desktopFile;
    if (!await file.exists()) return false;
    final content = await file.readAsString();
    // Así lo desactivan los ajustes de distintos escritorios, sin borrarlo.
    final hidden = RegExp(
      r'^\s*Hidden\s*=\s*true\s*$',
      multiLine: true,
      caseSensitive: false,
    ).hasMatch(content);
    final gnomeDisabled = RegExp(
      r'^\s*X-GNOME-Autostart-enabled\s*=\s*false\s*$',
      multiLine: true,
      caseSensitive: false,
    ).hasMatch(content);
    return !hidden && !gnomeDisabled;
  }

  /// Entre comillas se escapan estos signos; el archivo vuelve a interpretar las
  /// barras, y `%` inicia un código de campo.
  static String _quote(String path) {
    final quoted = path.replaceAllMapped(
      RegExp(r'["`$\\]'),
      (m) => '\\${m[0]}',
    );
    return '"${quoted.replaceAll(r'\', r'\\').replaceAll('%', '%%')}"';
  }

  Future<void> setEnabled(bool enabled) async {
    final file = desktopFile;
    if (!enabled) {
      if (await file.exists()) await file.delete();
      return;
    }
    await file.parent.create(recursive: true);
    final content =
        '''[Desktop Entry]
Type=Application
Version=1.0
Name=Remoto
Comment=Control remoto entre tus equipos
Exec=${_quote(_executable)}
Terminal=false
X-GNOME-Autostart-enabled=true
''';
    await file.writeAsString(content);
  }
}
