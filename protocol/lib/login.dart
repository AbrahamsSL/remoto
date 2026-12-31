part of 'pairing.dart';

/// Usuario y contraseña para volver a entrar después de cortar la sesión.
///
/// Se piden además de la llave del celular, no en su lugar. La contraseña no
/// viaja: el celular demuestra que la conoce. La prueba mezcla un secreto X25519
/// efímero, cuya mitad firma el computador, para que el servidor de encuentro
/// no pueda guardarla y adivinar la contraseña con calma.

final _x25519 = DartX25519();
const _loginIterations = 150000;
const loginPasswordMinLength = 8;

/// Sin distinguir mayúsculas: el teclado del celular suele poner la primera.
String normalizeLoginUser(String user) => user.trim().toLowerCase();

/// Tarda décimas de segundo: llamar desde un isolate.
Uint8List deriveLoginKey(
  ({String user, String password, String deviceId, String salt}) a,
) => pbkdf2(
  utf8.encode(a.password),
  utf8.encode(
    jsonEncode([
      'remoto-login-v1',
      a.deviceId,
      normalizeLoginUser(a.user),
      a.salt,
    ]),
  ),
  _loginIterations,
);

/// Lo que guarda el computador. No contiene la contraseña.
class LoginCredentials {
  const LoginCredentials._(this.user, this.salt, this._key);

  /// Tarda lo mismo que [deriveLoginKey].
  factory LoginCredentials.create(
    ({String user, String password, String deviceId}) a,
  ) {
    final salt = _encode(randomBytes(16));
    return LoginCredentials._(
      a.user.trim(),
      salt,
      deriveLoginKey((
        user: a.user,
        password: a.password,
        deviceId: a.deviceId,
        salt: salt,
      )),
    );
  }

  factory LoginCredentials.fromJson(Map<String, dynamic> j) {
    final key = _decode(j['key'], 32), salt = j['salt'];
    if (key == null || _decode(salt, 16) == null) {
      throw const FormatException('Credenciales dañadas');
    }
    return LoginCredentials._(j['user'] as String, salt as String, key);
  }

  final String user, salt;
  final Uint8List _key;

  Map<String, dynamic> toJson() => {
    'user': user,
    'salt': salt,
    'key': _encode(_key),
  };
}

String _loginProof({
  required List<int> key,
  required List<int> shared,
  required String deviceId,
  required String hostKey,
  required String viewerKey,
  required String hostNonce,
  required String viewerNonce,
  required String hostEphemeral,
  required String viewerEphemeral,
}) => _proof(
  [...key, ...shared],
  [
    'remoto-login-v1',
    deviceId,
    hostKey,
    viewerKey,
    hostNonce,
    viewerNonce,
    hostEphemeral,
    viewerEphemeral,
  ].join('\n'),
);

Future<List<int>> _shared(List<int> seed, List<int> remote) async {
  final secret = await _x25519.sharedSecretKey(
    keyPair: await _x25519.newKeyPairFromSeed(seed),
    remotePublicKey: SimplePublicKey(remote, type: KeyPairType.x25519),
  );
  return secret.extractBytes();
}

Future<String> _ephemeralPublic(List<int> seed) async {
  final pair = await _x25519.newKeyPairFromSeed(seed);
  return _encode((await pair.extractPublicKey()).bytes);
}

/// Una petición de usuario y contraseña. Admite una sola respuesta.
class LoginChallenge {
  LoginChallenge._(
    this._host,
    this._credentials,
    this._viewerKey,
    this._viewerNonce,
    this._seed,
    this._ephemeral,
    this.message,
  );

  static Future<LoginChallenge> create({
    required HostChallenge host,
    required DeviceSigner signer,
    required LoginCredentials credentials,
    required String viewerKey,
    required String viewerNonce,
  }) async {
    final seed = randomBytes(32);
    final ephemeral = await _ephemeralPublic(seed);
    final salt = credentials.salt;
    return LoginChallenge._(
      host,
      credentials,
      viewerKey,
      viewerNonce,
      seed,
      ephemeral,
      {
        'salt': salt,
        'eph': ephemeral,
        // Sin esta firma, el servidor podría pedir la contraseña él mismo.
        'sig': await host.signReply(
          signer,
          purpose: Purpose.login,
          viewerKey: viewerKey,
          viewerNonce: viewerNonce,
          name: '$salt\n$ephemeral',
        ),
      },
    );
  }

  final HostChallenge _host;
  final LoginCredentials _credentials;
  final String _viewerKey, _viewerNonce, _ephemeral;
  final List<int> _seed;
  bool _used = false;

  /// Lo que se envía al celular.
  final Map<String, dynamic> message;

  Future<bool> verify(Map<String, dynamic> m) async {
    if (_used) return false;
    _used = true;
    final remote = _decode(m['eph'], 32);
    if (remote == null) return false;
    return sameMac(
      _loginProof(
        key: _credentials._key,
        shared: await _shared(_seed, remote),
        deviceId: _host.deviceId,
        hostKey: _host.hostKey,
        viewerKey: _viewerKey,
        hostNonce: _host.nonce,
        viewerNonce: _viewerNonce,
        hostEphemeral: _ephemeral,
        viewerEphemeral: m['eph'] as String,
      ),
      m['proof'],
    );
  }
}

/// El lado del celular.
extension ViewerLogin on ViewerAuth {
  /// Si la petición viene de verdad del computador emparejado.
  Future<bool> verifyLoginRequest(Map<String, dynamic> m) async {
    final salt = m['salt'], ephemeral = m['eph'];
    return _decode(salt, 16) != null &&
        _decode(ephemeral, 32) != null &&
        await verifyReply(
          m['sig'],
          purpose: Purpose.login,
          hostName: '$salt\n$ephemeral',
        );
  }

  /// [request] ya comprobado; [key] sale de [deriveLoginKey] con su `salt`.
  Future<Map<String, dynamic>> loginMessage(
    Map<String, dynamic> request,
    List<int> key,
  ) async {
    final seed = randomBytes(32);
    final mine = await _ephemeralPublic(seed);
    final theirs = request['eph'] as String;
    return {
      'eph': mine,
      'proof': _loginProof(
        key: key,
        shared: await _shared(seed, _decode(theirs, 32)!),
        deviceId: deviceId,
        hostKey: hostKey,
        viewerKey: signer.publicKey,
        hostNonce: hostNonce,
        viewerNonce: nonce,
        hostEphemeral: theirs,
        viewerEphemeral: mine,
      ),
    };
  }
}
