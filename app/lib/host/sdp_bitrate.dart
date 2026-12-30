/// WebRTC parte suponiendo 300 kbps y, para caber, achica la imagen hasta que
/// el texto no se lee. Aquí se le pide partir más alto; si la red no da, el
/// control de congestión baja solo.
String withStartBitrate(String sdp, {int startKbps = 4000}) {
  final lines = sdp.split('\r\n');
  final out = <String>[];
  var video = false;
  final withFmtp = {
    for (final l in lines)
      if (l.startsWith('a=fmtp:')) l.substring(7).split(' ').first,
  };
  final codec = RegExp(r'^a=rtpmap:(\d+) (VP8|VP9|H264|AV1|H265)/');
  final codecs = {
    for (final l in lines)
      if (codec.firstMatch(l) case final m?) m[1]!,
  };
  final extra = 'x-google-start-bitrate=$startKbps';
  for (final l in lines) {
    if (l.startsWith('m=')) video = l.startsWith('m=video');
    if (video && l.startsWith('a=fmtp:')) {
      final pt = l.substring(7).split(' ').first;
      out.add(codecs.contains(pt) ? '$l;$extra' : l);
      continue;
    }
    out.add(l);
    final pt = video ? codec.firstMatch(l)?.group(1) : null;
    if (pt != null && !withFmtp.contains(pt)) out.add('a=fmtp:$pt $extra');
  }
  return out.join('\r\n');
}
