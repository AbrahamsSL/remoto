import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'input/android_injector.dart';

class Monitor {
  const Monitor(this.id, this.name);
  final String id, name;
}

class CaptureException implements Exception {
  const CaptureException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Pantallas de este equipo. En Android siempre es una.
Future<List<Monitor>> listMonitors() async {
  if (!WebRTC.platformIsDesktop) return const [Monitor('', 'Pantalla')];
  final sources = await desktopCapturer.getSources(types: [SourceType.Screen]);
  return [
    for (final (i, s) in sources.indexed)
      Monitor(s.id, sources.length == 1 ? 'Pantalla' : 'Pantalla ${i + 1}'),
  ];
}

Future<MediaStream> captureMonitor(String id) async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    // El orden lo exige Android 14: permiso, servicio en primer plano, captura.
    if (!await Helper.requestCapturePermission()) {
      throw const CaptureException('No se autorizó mostrar la pantalla.');
    }
    await androidHost.invokeMethod<void>('startForeground');
    return navigator.mediaDevices.getDisplayMedia({'video': true});
  }
  return navigator.mediaDevices.getDisplayMedia({
    'video': {
      'deviceId': {'exact': id},
      'mandatory': {'frameRate': 30.0},
    },
  });
}

Future<void> stopCapture(MediaStream stream) async {
  for (final t in stream.getTracks()) {
    await t.stop();
  }
  await stream.dispose();
  if (defaultTargetPlatform == TargetPlatform.android) {
    await androidHost.invokeMethod<void>('stopForeground');
  }
}
