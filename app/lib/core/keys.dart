import 'package:flutter/services.dart';

/// Las teclas viajan como código USB HID, que es igual en todas las
/// plataformas.
bool isModifier(int hid) => hid >= 0x700e0 && hid <= 0x700e7;

final hidControl = PhysicalKeyboardKey.controlLeft.usbHidUsage;
final hidShift = PhysicalKeyboardKey.shiftLeft.usbHidUsage;
final hidAlt = PhysicalKeyboardKey.altLeft.usbHidUsage;
final hidAltGr = PhysicalKeyboardKey.altRight.usbHidUsage;
final hidMeta = PhysicalKeyboardKey.metaLeft.usbHidUsage;

Map<int, int> _invert(Map<int, PhysicalKeyboardKey> m) => {
  for (final e in m.entries.toList().reversed) e.value.usbHidUsage: e.key,
};

final hidToWindowsScan = _invert(kWindowsToPhysicalKey);
final hidToMacKeyCode = _invert(kMacOsToPhysicalKey);
final hidToX11KeyCode = _invert(kLinuxToPhysicalKey);
