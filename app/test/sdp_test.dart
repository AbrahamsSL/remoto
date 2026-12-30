import 'package:flutter_test/flutter_test.dart';
import 'package:remoto/host/sdp_bitrate.dart';

void main() {
  test('pide un bitrate inicial solo en los códecs de video', () {
    const sdp =
        'v=0\r\nm=audio 9 X 111\r\na=rtpmap:111 opus/48000/2\r\n'
        'a=fmtp:111 minptime=10\r\nm=video 9 X 96 97 98\r\n'
        'a=rtpmap:96 VP8/90000\r\na=rtpmap:97 rtx/90000\r\na=fmtp:97 apt=96\r\n'
        'a=rtpmap:98 H264/90000\r\na=fmtp:98 packetization-mode=1\r\n';
    final out = withStartBitrate(sdp, startKbps: 5);
    expect(out, contains('a=fmtp:96 x-google-start-bitrate=5\r\n'));
    expect(
      out,
      contains('a=fmtp:98 packetization-mode=1;x-google-start-bitrate=5\r\n'),
    );
    expect(out, contains('a=fmtp:97 apt=96\r\n'));
    expect(out, contains('a=fmtp:111 minptime=10\r\n'));
    expect(out, endsWith('\r\n'));
  });
}
