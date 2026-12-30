import 'dart:io';

/// Aunque Remoto no transmite sonido, WebRTC inicia el audio en Linux y cierra
/// la app a la fuerza si no encuentra ninguno. Mejor avisar antes.
bool get audioAvailable {
  if (!Platform.isLinux) return true;
  final env = Platform.environment;
  if ((env['PULSE_SERVER'] ?? '').isNotEmpty) return true;
  final runtime = env['XDG_RUNTIME_DIR'];
  bool exists(String p) =>
      FileSystemEntity.typeSync(p) != FileSystemEntityType.notFound;
  return (runtime != null && exists('$runtime/pulse/native')) ||
      exists('/var/run/pulse/native') ||
      exists('/dev/snd/controlC0');
}
