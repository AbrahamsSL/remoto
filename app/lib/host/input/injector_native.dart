import 'dart:io';

import 'android_injector.dart';
import 'injector.dart';
import 'linux_injector.dart';
import 'macos_injector.dart';
import 'windows_injector.dart';

Injector? createInjector() {
  if (Platform.isWindows) return WindowsInjector();
  if (Platform.isMacOS) return MacInjector();
  if (Platform.isLinux) return LinuxInjector();
  if (Platform.isAndroid) return AndroidInjector();
  return null;
}
