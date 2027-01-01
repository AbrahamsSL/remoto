/// Emparejamiento por QR y autenticación mutua con llaves propias de cada
/// dispositivo (Ed25519).
///
/// El QR lleva la llave pública del computador y un secreto de un solo uso por
/// un canal que el servidor no ve: la pantalla. Desde ahí, cada conexión se
/// firma con un desafío nuevo y el SDP completo, que contiene la huella DTLS.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:cryptography/cryptography.dart'
    show KeyPairType, Signature, SimplePublicKey;
import 'package:cryptography/dart.dart';

import 'remoto_protocol.dart';

part 'login.dart';

final _ed25519 = DartEd25519(sha512: const DartSha512());
final _random = Random.secure();

Uint8List randomBytes(int n) =>
    Uint8List.fromList([for (var i = 0; i < n; i++) _random.nextInt(256)]);

String _encode(List<int> b) => base64Url.encode(b).replaceAll('=', '');

Uint8List? _decode(Object? s, int length) {
  if (s is! String || s.length > 200) return null;
  try {
    final b = base64Url.decode(base64Url.normalize(s));
    // Una sola forma escrita por valor: la llave sirve como identificador.
    return b.length == length && _encode(b) == s ? b : null;
  } on FormatException {
    return null;
  }
}

bool isPublicKey(Object? s) => _decode(s, 32) != null;

/// Texto firmado por un host al registrarse en el servidor de encuentro para
/// probar su identidad sin enviar `deviceSecret` por la red.
String hostRegisterTranscript(String deviceId, String serverNonce) =>
    'remoto-host-v1\n$deviceId\n$serverNonce';

/// Quien firma por este dispositivo. Es una interfaz para poder reemplazarla
/// por una que pida huella o PIN antes de cada firma.
abstract interface class DeviceSigner {
  /// Llave pública en base64url, sin relleno. Identifica al dispositivo.
  String get publicKey;
  Future<String> sign(String message);
}

class Ed25519Signer implements DeviceSigner {
  Ed25519Signer._(this._seed, this.publicKey);

  final Uint8List _seed;
  @override
  final String publicKey;

  static String newSeed() => _encode(randomBytes(32));

  static Future<Ed25519Signer> fromSeed(String seed) async {
    final bytes = _decode(seed, 32);
    if (bytes == null) throw const FormatException('Semilla inválida');
    final pair = await _ed25519.newKeyPairFromSeed(bytes);
    return Ed25519Signer._(
      bytes,
      _encode((await pair.extractPublicKey()).bytes),
    );
  }

  @override
  Future<String> sign(String message) async {
    final pair = await _ed25519.newKeyPairFromSeed(_seed);
    final s = await _ed25519.sign(utf8.encode(message), keyPair: pair);
    return _encode(s.bytes);
  }
}

Future<bool> verifySignature(
  String publicKey,
  String message,
  Object? signature,
) async {
  final key = _decode(publicKey, 32), sig = _decode(signature, 64);
  if (key == null || sig == null) return false;
  try {
    return await _ed25519.verify(
      utf8.encode(message),
      signature: Signature(
        sig,
        publicKey: SimplePublicKey(key, type: KeyPairType.ed25519),
      ),
    );
  } catch (_) {
    // Puntos que no pertenecen a la curva.
    return false;
  }
}

enum Purpose { pair, connect, login }

/// Texto que se firma. Fija propósito, rol, ambos extremos y ambos nonces, así
/// que una firma no sirve en otra sesión, en el otro sentido ni para otra cosa.
String transcript({
  required Purpose purpose,
  required Role role,
  required String deviceId,
  required String hostKey,
  required String viewerKey,
  required String hostNonce,
  required String viewerNonce,
  required String name,
  String sdp = '',
}) => [
  'remoto-auth-v2',
  purpose.name,
  role.name,
  deviceId,
  hostKey,
  viewerKey,
  hostNonce,
  viewerNonce,
  hash.sha256.convert(utf8.encode(jsonEncode([name, sdp]))),
].join('\n');

String _proof(List<int> secret, String message) =>
    hash.Hmac(hash.sha256, secret).convert(utf8.encode(message)).toString();

/// Compromiso del celular con su llave y su nonce, antes de mostrarlos.
String _commitment(String viewerKey, String viewerNonce) => hash.sha256
    .convert(utf8.encode('remoto-compromiso\n$viewerKey\n$viewerNonce'))
    .toString();

String _commitText(
  String deviceId,
  String hostKey,
  String hostNonce,
  String commit,
) => 'remoto-compromiso\n$deviceId\n$hostKey\n$hostNonce\n$commit';

/// Número que ambas pantallas muestran al emparejar. Si alguien más alcanzó a
/// escanear el QR, no coincidirá con el del celular propio.
///
/// Son solo 6 dígitos, así que nadie debe poder probar valores hasta que
/// coincidan: el celular se compromete con los suyos antes de conocer
/// [hostNonce], y el computador elige [hostNonce] antes de conocerlos.
String comparisonCode({
  required String hostKey,
  required String viewerKey,
  required String viewerNonce,
  required String hostNonce,
}) {
  final h = hash.sha256
      .convert(
        utf8.encode(
          'remoto-codigo-v2\n$hostKey\n$viewerKey\n$viewerNonce\n$hostNonce',
        ),
      )
      .bytes;
  final n = (h[0] << 24 | h[1] << 16 | h[2] << 8 | h[3]) % 1000000;
  final s = n.toString().padLeft(6, '0');
  return '${s.substring(0, 3)} ${s.substring(3)}';
}

/// Contenido del QR.
class PairingCode {
  const PairingCode({
    required this.server,
    required this.deviceId,
    required this.hostKey,
    required this.secret,
  });

  final String server, deviceId, hostKey, secret;

  String encode() => Uri(
    scheme: 'remoto',
    host: 'pair',
    queryParameters: {
      'v': '2',
      's': server,
      'i': deviceId,
      'k': hostKey,
      'x': secret,
    },
  ).toString();

  static PairingCode? parse(String text) {
    final uri = text.length > 1000 ? null : Uri.tryParse(text.trim());
    if (uri == null || uri.scheme != 'remoto' || uri.host != 'pair') {
      return null;
    }
    final Map<String, String> q;
    try {
      q = uri.queryParameters;
    } catch (_) {
      return null;
    }
    final server = Uri.tryParse(q['s'] ?? '');
    final id = parseDeviceId(q['i'] ?? '');
    if (q['v'] != '2' ||
        server == null ||
        server.host.isEmpty ||
        !const {'ws', 'wss'}.contains(server.scheme) ||
        id == null ||
        !isPublicKey(q['k']) ||
        _decode(q['x'], 16) == null) {
      return null;
    }
    return PairingCode(
      server: server.toString(),
      deviceId: id,
      hostKey: q['k']!,
      secret: q['x']!,
    );
  }
}

/// Invitación vigente en el computador: vence y se gasta con el primer uso.
class PairingInvite {
  PairingInvite({
    this.lifetime = const Duration(minutes: 2),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    expiresAt = _now().add(lifetime);
  }

  final Duration lifetime;
  final DateTime Function() _now;
  late final DateTime expiresAt;
  final _secret = randomBytes(16);
  bool _used = false;

  String get secret => _encode(_secret);
  bool get used => _used;
  bool get valid => !_used && _now().isBefore(expiresAt);

  /// La invalida, por ejemplo al cerrar la ventana del QR.
  void cancel() => _used = true;
}

enum AuthError {
  /// Mensaje mal formado, firma que no calza o SDP alterado.
  signature,

  /// El desafío de esta sesión ya se usó.
  replay,

  /// No hay invitación vigente que corresponda.
  invite,

  /// El dispositivo no está emparejado, o fue revocado.
  unpaired,
}

typedef AuthResult = ({String? viewerKey, AuthError? error});

/// Un desafío del computador. Admite un solo intento de respuesta.
class HostChallenge {
  HostChallenge({required this.deviceId, required this.hostKey});

  final String deviceId, hostKey;
  final nonce = randomHex(16);
  bool _answered = false;

  /// Nonce propio del emparejamiento. Se entrega recién en [acceptCommit].
  final pairNonce = randomHex(16);
  String? _commit;

  static AuthResult _fail(AuthError e) => (viewerKey: null, error: e);

  /// Primer paso para emparejar: el compromiso del celular, con la prueba de
  /// que leyó el QR. Si devuelve `null`, se le puede entregar [pairNonce].
  ///
  /// El QR se gasta aquí y no al revelar. Si no, quien lo tenga podría abrir
  /// sesiones hasta que una le diera el número que busca.
  AuthError? acceptCommit(
    Map<String, dynamic> m, {
    required PairingInvite? invite,
  }) {
    if (_answered) return AuthError.replay;
    _answered = true;
    final commit = m['commit'];
    if (commit is! String || commit.length != 64) return AuthError.signature;
    if (invite == null || !invite.valid) return AuthError.invite;
    final text = _commitText(deviceId, hostKey, nonce, commit);
    if (!sameMac(_proof(invite._secret, text), m['proof'])) {
      return AuthError.invite;
    }
    invite._used = true;
    _commit = commit;
    return null;
  }

  /// Segundo paso: el celular revela su llave y su nonce.
  Future<AuthResult> verifyPair(Map<String, dynamic> m) async {
    final commit = _commit;
    if (commit == null) return _fail(AuthError.replay);
    _commit = null;
    final text = _transcriptOf(m, Purpose.pair, '');
    if (text == null) return _fail(AuthError.signature);
    final key = m['pub'] as String;
    if (!sameMac(_commitment(key, m['nonce'] as String), commit)) {
      return _fail(AuthError.signature);
    }
    return await verifySignature(key, text, m['sig'])
        ? (viewerKey: key, error: null)
        : _fail(AuthError.signature);
  }

  Future<AuthResult> verifyConnect(
    Map<String, dynamic> m, {
    required bool Function(String viewerKey) isPaired,
  }) async {
    if (_answered) return _fail(AuthError.replay);
    _answered = true;
    final sdp = m['sdp'];
    if (sdp is! String || !sdp.contains('a=fingerprint:')) {
      return _fail(AuthError.signature);
    }
    final text = _transcriptOf(m, Purpose.connect, sdp);
    if (text == null) return _fail(AuthError.signature);
    final key = m['pub'] as String;
    if (!isPaired(key)) return _fail(AuthError.unpaired);
    if (!await verifySignature(key, text, m['sig'])) {
      return _fail(AuthError.signature);
    }
    // Pudo revocarse mientras se verificaba.
    return isPaired(key)
        ? (viewerKey: key, error: null)
        : _fail(AuthError.unpaired);
  }

  String _nonceFor(Purpose p) => p == Purpose.pair ? pairNonce : nonce;

  String? _transcriptOf(Map<String, dynamic> m, Purpose purpose, String sdp) {
    final pub = m['pub'], viewerNonce = m['nonce'], name = m['name'];
    if (!isPublicKey(pub) || !isNonce(viewerNonce) || name is! String) {
      return null;
    }
    return transcript(
      purpose: purpose,
      role: Role.viewer,
      deviceId: deviceId,
      hostKey: hostKey,
      viewerKey: pub as String,
      hostNonce: _nonceFor(purpose),
      viewerNonce: viewerNonce as String,
      name: name,
      sdp: sdp,
    );
  }

  /// Respuesta firmada, que prueba al celular que este es su computador.
  Future<String> signReply(
    DeviceSigner signer, {
    required Purpose purpose,
    required String viewerKey,
    required String viewerNonce,
    required String name,
    String sdp = '',
  }) => signer.sign(
    transcript(
      purpose: purpose,
      role: Role.host,
      deviceId: deviceId,
      hostKey: hostKey,
      viewerKey: viewerKey,
      hostNonce: _nonceFor(purpose),
      viewerNonce: viewerNonce,
      name: name,
      sdp: sdp,
    ),
  );
}

/// El lado del celular en una sesión.
class ViewerAuth {
  ViewerAuth({
    required this.signer,
    required this.deviceId,
    required this.hostKey,
    required this.hostNonce,
    required this.name,
  });

  final DeviceSigner signer;
  final String deviceId, hostKey, hostNonce, name;
  final nonce = randomHex(16);

  /// El que entregó el computador tras recibir el compromiso.
  String? _pairNonce;

  String _text(Purpose p, Role r, String name, String sdp) => transcript(
    purpose: p,
    role: r,
    deviceId: deviceId,
    hostKey: hostKey,
    viewerKey: signer.publicKey,
    hostNonce: p == Purpose.pair ? _pairNonce! : hostNonce,
    viewerNonce: nonce,
    name: name,
    sdp: sdp,
  );

  Map<String, dynamic> _message(String sig) => {
    'pub': signer.publicKey,
    'nonce': nonce,
    'name': name,
    'sig': sig,
  };

  Map<String, dynamic> commitMessage(String secret) {
    final commit = _commitment(signer.publicKey, nonce);
    final text = _commitText(deviceId, hostKey, hostNonce, commit);
    return {'commit': commit, 'proof': _proof(_decode(secret, 16)!, text)};
  }

  /// Revela lo comprometido. Una sola vez: con dos respuestas distintas, el
  /// servidor podría elegir el número.
  Future<Map<String, dynamic>> pairMessage(String pairNonce) async {
    if (_pairNonce != null) throw StateError('Ya se reveló');
    _pairNonce = pairNonce;
    return _message(
      await signer.sign(_text(Purpose.pair, Role.viewer, name, '')),
    );
  }

  /// Válido después de [pairMessage].
  String get comparison => comparisonCode(
    hostKey: hostKey,
    viewerKey: signer.publicKey,
    viewerNonce: nonce,
    hostNonce: _pairNonce!,
  );

  Future<Map<String, dynamic>> connectMessage(String sdp) async => {
    ..._message(
      await signer.sign(_text(Purpose.connect, Role.viewer, name, sdp)),
    ),
    'sdp': sdp,
  };

  Future<bool> verifyReply(
    Object? signature, {
    required Purpose purpose,
    required String hostName,
    String sdp = '',
  }) => verifySignature(
    hostKey,
    _text(purpose, Role.host, hostName, sdp),
    signature,
  );
}
