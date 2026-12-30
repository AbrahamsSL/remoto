import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'input/android_injector.dart';

class Monitor {
  const Monitor(this.id, this.name);
  final String id, name;
}

class CaptureException implements Exception {
  const CaptureException(this.message, {this.code = 'capture'});
  final String message;

  /// Motivo que se le envía al otro equipo.
  final String code;
  @override
  String toString() => message;
}

/// Pantallas que se comparten durante una conexión.
abstract class ScreenShare {
  List<Monitor> get monitors;
  Future<MediaStream> start(String id);
  Future<void> stop(MediaStream stream);
  Future<void> close() async {}

  /// Termina si el sistema deja de compartir por su cuenta.
  Future<void>? get ended => null;
}

/// La captura de flutter_webrtc.
class SystemShare extends ScreenShare {
  SystemShare._(this.monitors);

  static Future<SystemShare> open() async =>
      SystemShare._(await _listMonitors());

  @override
  final List<Monitor> monitors;

  @override
  Future<MediaStream> start(String id) => _captureMonitor(id);

  @override
  Future<void> stop(MediaStream stream) => _stopCapture(stream);
}

/// Pantallas de este equipo. En Android siempre es una.
Future<List<Monitor>> _listMonitors() async {
  if (!WebRTC.platformIsDesktop) return const [Monitor('', 'Pantalla')];
  final sources = await desktopCapturer.getSources(types: [SourceType.Screen]);
  return [
    for (final (i, s) in sources.indexed)
      Monitor(s.id, sources.length == 1 ? 'Pantalla' : 'Pantalla ${i + 1}'),
  ];
}

Future<MediaStream> _captureMonitor(String id) async {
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

Future<void> _stopCapture(MediaStream stream) async {
  for (final t in stream.getTracks()) {
    await t.stop();
  }
  await stream.dispose();
  if (defaultTargetPlatform == TargetPlatform.android) {
    await androidHost.invokeMethod<void>('stopForeground');
  }
}
