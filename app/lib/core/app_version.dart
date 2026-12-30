import 'package:package_info_plus/package_info_plus.dart';

/// Formatea la versión tomada de la compilación (`version` y `buildNumber`).
String formatAppVersion(String version, String buildNumber) {
  final v = version.trim();
  final b = buildNumber.trim();
  if (v.isEmpty) return '';
  return b.isEmpty ? v : '$v ($b)';
}

/// Lee la versión real de la compilación actual (Android, Windows, Linux y web).
Future<String> readAppVersion() async {
  final info = await PackageInfo.fromPlatform();
  return formatAppVersion(info.version, info.buildNumber);
}
