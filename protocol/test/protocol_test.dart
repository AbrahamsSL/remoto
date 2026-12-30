import 'dart:convert';

import 'package:remoto_protocol/remoto_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('PBKDF2 coincide con el vector conocido de SHA-256', () {
    final out = pbkdf2(utf8.encode('password'), utf8.encode('salt'), 4096);
    expect(
      out.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      'c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a',
    );
  });

  test('el ID es estable y tiene 9 dígitos', () {
    for (var i = 0; i < 200; i++) {
      final s = randomHex(32);
      final id = deviceIdFromSecret(s);
      expect(parseDeviceId(id), id);
      expect(deviceIdFromSecret(s), id);
      expect(parseDeviceId(formatDeviceId(id)), id);
    }
    expect(parseDeviceId('12345'), isNull);
    expect(parseDeviceId('abc 456 789'), isNull);
  });

  test('la clave sobrevive a formato, minúsculas y espacios', () {
    final k = generateAccessKey();
    expect(parseAccessKey(formatAccessKey(k).toLowerCase()), k);
    expect(parseAccessKey(' ${k.substring(0, 6)} ${k.substring(6)}'), k);
    expect(parseAccessKey('corta'), isNull);
    expect(parseAccessKey('000000000000'), isNull);
  });

  group('firma del SDP', () {
    String mac({
      List<int> key = const [1, 2, 3],
      Role role = Role.viewer,
      String id = '123456789',
      String h = 'h',
      String v = 'v',
      String sdp = 'a=fingerprint:sha-256 AA',
    }) => signSdp(
      key: key,
      role: role,
      deviceId: id,
      hostNonce: h,
      viewerNonce: v,
      sdp: sdp,
    );

    test('cambia si cambia cualquier parte', () {
      final base = mac();
      expect(sameMac(base, mac()), isTrue);
      for (final other in [
        mac(key: [9]),
        mac(role: Role.host),
        mac(id: '987654321'),
        mac(h: 'x'),
        mac(v: 'x'),
        mac(sdp: 'a=fingerprint:sha-256 BB'),
      ]) {
        expect(sameMac(base, other), isFalse);
      }
      expect(sameMac(base, null), isFalse);
      expect(sameMac(base, ''), isFalse);
    });
  });
}
