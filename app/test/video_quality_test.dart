import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:remoto/core/video_quality.dart';

void main() {
  test('modo ahorro reduce tope de bitrate, cuadros por segundo y escala', () {
    expect(
      VideoQuality.saver.maxBitrate,
      lessThan(VideoQuality.auto.maxBitrate),
    );
    expect(
      VideoQuality.auto.maxBitrate,
      lessThan(VideoQuality.high.maxBitrate),
    );
    expect(
      VideoQuality.saver.maxFramerate,
      lessThan(VideoQuality.auto.maxFramerate),
    );
    expect(VideoQuality.saver.scaleResolutionDownBy, greaterThan(1.0));
    expect(VideoQuality.fromCode('saver'), VideoQuality.saver);
    expect(VideoQuality.fromCode('high'), VideoQuality.high);
    expect(VideoQuality.fromCode('desconocido'), VideoQuality.auto);
  });

  test('parseConnectionStats calcula retraso, fps, datos usados y kbps', () {
    final reports = [
      StatsReport('pair-1', 'candidate-pair', 1000, {
        'state': 'succeeded',
        'nominated': true,
        'currentRoundTripTime': 0.034,
      }),
      StatsReport('video-1', 'inbound-rtp', 1000, {
        'kind': 'video',
        'bytesReceived': 2500000,
        'framesPerSecond': 29.6,
      }),
    ];

    final stats = parseConnectionStats(
      reports,
      previousBytes: 2000000,
      previousTimestampMs: 1000,
      nowMs: 3000,
    );

    expect(stats.rttMs, 34);
    expect(stats.fps, closeTo(29.6, 0.01));
    expect(stats.bytesReceived, 2500000);
    // 500_000 bytes * 8 bits / 2000 ms = 2000 kbps
    expect(stats.kbps, closeTo(2000, 0.1));
    expect(stats.compactLabel, '34 ms · 30 fps · 2.4 MB');
  });

  test('formatDataSize formatea B, KB, MB y GB', () {
    expect(formatDataSize(512), '512 B');
    expect(formatDataSize(12 * 1024), '12 KB');
    expect(formatDataSize(3 * 1024 * 1024), '3.0 MB');
    expect(formatDataSize(2 * 1024 * 1024 * 1024), '2.00 GB');
  });
}
