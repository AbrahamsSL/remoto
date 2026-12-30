import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Modos de calidad de video seleccionables por quien controla el equipo.
enum VideoQuality {
  auto(
    code: 'auto',
    label: 'Automática',
    maxBitrate: 10 * 1000 * 1000,
    maxFramerate: 30,
    scaleResolutionDownBy: 1.0,
    degradationPreference: RTCDegradationPreference.MAINTAIN_RESOLUTION,
  ),
  saver(
    code: 'saver',
    label: 'Ahorro de datos',
    maxBitrate: 1500 * 1000,
    maxFramerate: 15,
    scaleResolutionDownBy: 1.5,
    degradationPreference: RTCDegradationPreference.BALANCED,
  ),
  high(
    code: 'high',
    label: 'Alta',
    maxBitrate: 20 * 1000 * 1000,
    maxFramerate: 30,
    scaleResolutionDownBy: 1.0,
    degradationPreference: RTCDegradationPreference.MAINTAIN_RESOLUTION,
  );

  const VideoQuality({
    required this.code,
    required this.label,
    required this.maxBitrate,
    required this.maxFramerate,
    required this.scaleResolutionDownBy,
    required this.degradationPreference,
  });

  final String code;
  final String label;
  final int maxBitrate;
  final int maxFramerate;
  final double scaleResolutionDownBy;
  final RTCDegradationPreference degradationPreference;

  static VideoQuality fromCode(Object? code) => switch (code) {
    'saver' => VideoQuality.saver,
    'high' => VideoQuality.high,
    _ => VideoQuality.auto,
  };
}

/// Lectura discreta del estado actual de la conexión WebRTC.
class ConnectionStats {
  const ConnectionStats({
    this.rttMs,
    this.fps,
    this.bytesReceived = 0,
    this.kbps,
  });

  final int? rttMs;
  final double? fps;
  final int bytesReceived;
  final double? kbps;

  String get compactLabel {
    final parts = <String>[
      if (rttMs != null) '$rttMs ms',
      if (fps != null) '${fps!.round()} fps',
      formatDataSize(bytesReceived),
    ];
    return parts.join(' · ');
  }
}

/// Formatea bytes recibidos de forma breve (KB, MB o GB).
String formatDataSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(0)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(2)} GB';
}

num? _asNum(Object? v) {
  if (v is num) return v;
  if (v is String) return num.tryParse(v);
  return null;
}

/// Extrae retraso, cuadros por segundo y datos acumulados desde `getStats()`.
ConnectionStats parseConnectionStats(
  List<StatsReport> reports, {
  int? previousBytes,
  int? previousTimestampMs,
  required int nowMs,
}) {
  int? rttMs;
  double? fps;
  int bytesReceived = 0;

  for (final r in reports) {
    final v = r.values;
    if (r.type == 'inbound-rtp') {
      final kind = v['kind'] ?? v['mediaType'];
      if (kind == null || kind == 'video') {
        final b = _asNum(v['bytesReceived']);
        if (b != null && b >= 0) bytesReceived = b.toInt();
        final f = _asNum(v['framesPerSecond']);
        if (f != null && f >= 0) fps = f.toDouble();
      }
    } else if (r.type == 'candidate-pair') {
      final state = v['state'];
      final nominated = v['nominated'] == true || v['selected'] == true;
      if (state == 'succeeded' || nominated) {
        final rtt = _asNum(v['currentRoundTripTime']);
        if (rtt != null && rtt >= 0) {
          rttMs = (rtt * 1000).round();
        }
      }
    }
  }

  double? kbps;
  if (previousBytes != null &&
      previousTimestampMs != null &&
      nowMs > previousTimestampMs &&
      bytesReceived >= previousBytes) {
    final deltaBytes = bytesReceived - previousBytes;
    final deltaMs = nowMs - previousTimestampMs;
    kbps = (deltaBytes * 8) / deltaMs;
  }

  return ConnectionStats(
    rttMs: rttMs,
    fps: fps,
    bytesReceived: bytesReceived,
    kbps: kbps,
  );
}
