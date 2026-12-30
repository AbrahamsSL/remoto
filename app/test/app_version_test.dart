import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:remoto/core/app_version.dart';

void main() {
  test('la versión leída coincide con la definida en pubspec.yaml', () async {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(
      r'^version:\s*([^\s+]+)\+(\d+)',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml debe definir version: X+Y');
    final version = match!.group(1)!;
    final buildNumber = match.group(2)!;

    PackageInfo.setMockInitialValues(
      appName: 'Remoto',
      packageName: 'cl.remoto.remoto',
      version: version,
      buildNumber: buildNumber,
      buildSignature: '',
    );

    expect(await readAppVersion(), '$version ($buildNumber)');
  });

  test('existen los íconos propios para Linux, Windows, Android y web', () {
    const paths = [
      'linux/runner/resources/remoto.png',
      'windows/runner/resources/app_icon.ico',
      'web/favicon.png',
      'web/icons/Icon-192.png',
      'web/icons/Icon-512.png',
      'web/icons/Icon-maskable-192.png',
      'web/icons/Icon-maskable-512.png',
      'android/app/src/main/res/mipmap-mdpi/ic_launcher.png',
      'android/app/src/main/res/mipmap-hdpi/ic_launcher.png',
      'android/app/src/main/res/mipmap-xhdpi/ic_launcher.png',
      'android/app/src/main/res/mipmap-xxhdpi/ic_launcher.png',
      'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png',
    ];
    for (final p in paths) {
      final f = File(p);
      expect(f.existsSync(), isTrue, reason: 'Falta ícono $p');
      expect(f.lengthSync(), greaterThan(0), reason: 'Ícono vacío $p');
    }
  });
}
