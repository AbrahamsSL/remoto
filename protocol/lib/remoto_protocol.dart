/// Identidad y autenticación de extremo a extremo.
///
/// El servidor solo presenta a los dos equipos: nunca recibe la clave de
/// acceso. Ambos extremos firman su SDP completo con una llave derivada de la
/// clave. Como el SDP contiene la huella DTLS, un servidor malicioso no puede
/// ponerse en medio sin que la firma deje de calzar.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Alfabeto sin caracteres que se confundan (0/O, 1/I/L, U).
const _alphabet = '23456789ABCDEFGHJKMNPQRSTVWXYZ';
const accessKeyLength = 12;
const _pbkdf2Iterations = 60000;

final _random = Random.secure();

String randomHex(int bytes) => [
  for (var i = 0; i < bytes; i++)
    _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
].join();

/// El ID público (9 dígitos) se deduce del secreto del equipo, así que nadie
/// puede registrar el ID de otro sin conocer un secreto que lo produzca.
String deviceIdFromSecret(String secret) {
  final h = sha256.convert(utf8.encode('remoto-id\n$secret')).bytes;
  var n = 0;
  for (var i = 0; i < 6; i++) {
    n = n * 256 + h[i];
  }
  return (100000000 + n % 900000000).toString();
}

String formatDeviceId(String id) => id.length == 9
    ? '${id.substring(0, 3)} ${id.substring(3, 6)} ${id.substring(6)}'
    : id;

/// Devuelve los 9 dígitos, o `null` si [input] no es un ID.
String? parseDeviceId(String input) {
  final digits = input.replaceAll(RegExp(r'[\s.-]'), '');
  return RegExp(r'^[1-9]\d{8}$').hasMatch(digits) ? digits : null;
}

/// Clave aleatoria de 12 caracteres (~59 bits). La genera siempre la app: una
/// clave elegida a mano sí se podría adivinar.
String generateAccessKey() => [
  for (var i = 0; i < accessKeyLength; i++)
    _alphabet[_random.nextInt(_alphabet.length)],
].join();

String formatAccessKey(String key) => key.length == accessKeyLength
    ? '${key.substring(0, 4)}-${key.substring(4, 8)}-${key.substring(8)}'
    : key;

/// Devuelve la clave normalizada, o `null` si [input] no tiene el formato.
String? parseAccessKey(String input) {
  final key = input.toUpperCase().replaceAll(RegExp(r'[\s-]'), '');
  if (key.length != accessKeyLength) return null;
  return key.split('').every(_alphabet.contains) ? key : null;
}

/// PBKDF2-HMAC-SHA256 de un bloque. Tarda décimas de segundo: llamar desde un
/// isolate. Encarece probar claves a quien capture una firma.
Uint8List deriveSessionKey((String accessKey, String deviceId) args) {
  final (accessKey, deviceId) = args;
  return pbkdf2(
    utf8.encode(accessKey),
    utf8.encode('remoto-v1\n$deviceId'),
    _pbkdf2Iterations,
  );
}

Uint8List pbkdf2(List<int> password, List<int> salt, int iterations) {
  final hmac = Hmac(sha256, password);
  var u = hmac.convert([...salt, 0, 0, 0, 1]).bytes;
  final out = Uint8List.fromList(u);
  for (var i = 1; i < iterations; i++) {
    u = hmac.convert(u).bytes;
    for (var j = 0; j < out.length; j++) {
      out[j] ^= u[j];
    }
  }
  return out;
}

enum Role { viewer, host }

final _nonce = RegExp(r'^[0-9a-f]{32}$');
bool isNonce(Object? v) => v is String && _nonce.hasMatch(v);

/// Firma de una descripción SDP, ligada al rol, al destino y a los dos nonces:
/// no se puede repetir en otra sesión ni devolver a quien la emitió.
String signSdp({
  required List<int> key,
  required Role role,
  required String deviceId,
  required String hostNonce,
  required String viewerNonce,
  required String sdp,
}) {
  final transcript = [
    'remoto-sdp-v1',
    role.name,
    deviceId,
    hostNonce,
    viewerNonce,
    sha256.convert(utf8.encode(sdp)).toString(),
  ].join('\n');
  return Hmac(sha256, key).convert(utf8.encode(transcript)).toString();
}

/// Comparación en tiempo constante.
bool sameMac(String a, Object? b) {
  if (b is! String || a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}
