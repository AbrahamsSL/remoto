/// Servidor de encuentro: presenta a dos equipos y retransmite sus mensajes de
/// negociación. El video y el control viajan directo entre ellos, cifrados.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:remoto_protocol/pairing.dart';
import 'package:remoto_protocol/remoto_protocol.dart';

const _maxMessage = 64 * 1024;
const _maxSessionsPerHost = 5;
const _turnTtlSeconds = 2 * 3600;
const _csp =
    "default-src 'self'; "
    "script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval'; "
    "style-src 'self' 'unsafe-inline'; "
    "connect-src 'self' ws: wss:; "
    "img-src 'self' data: blob:; "
    "font-src 'self' data:; "
    "frame-ancestors 'none'; "
    "base-uri 'self'";

/// La configuración no permite arrancar. El mensaje es para quien lo instala.
class ServerStartException implements Exception {
  const ServerStartException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ServerConfig {
  const ServerConfig({
    this.port = 8080,
    this.listenAddress,
    this.webRoot,
    this.trustProxy = false,
    this.stunUrls = const ['stun:stun.l.google.com:19302'],
    this.turnUrls = const [],
    this.turnSecret,
    this.joinsPerMinute = 20,
    this.connectionsPerIp = 50,
    this.maxHosts = 5000,
    this.maxSessionsPerIpPerHost = 2,
  });

  factory ServerConfig.fromEnv(Map<String, String> env) {
    List<String>? list(String k) => env[k]
        ?.split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    final turn = list('TURN_URLS') ?? const <String>[];
    final secret = env['TURN_SECRET'] ?? '';
    if (turn.isNotEmpty && secret.isEmpty) {
      throw ArgumentError('TURN_URLS necesita TURN_SECRET');
    }
    final address = (env['LISTEN_ADDRESS'] ?? '').trim();
    if (address.isNotEmpty && InternetAddress.tryParse(address) == null) {
      throw ServerStartException(
        'LISTEN_ADDRESS debe ser una dirección IP y no "$address".',
      );
    }
    return ServerConfig(
      listenAddress: address.isEmpty ? null : address,
      port: int.parse(env['PORT'] ?? '8080'),
      webRoot: env['WEB_ROOT'],
      trustProxy: env['TRUST_PROXY'] == '1',
      stunUrls: list('STUN_URLS') ?? const ['stun:stun.l.google.com:19302'],
      turnUrls: turn,
      turnSecret: secret.isEmpty ? null : secret,
    );
  }

  final int port;

  /// IP donde escuchar. `null` es en todas las interfaces, con IPv4.
  final String? listenAddress;
  final String? webRoot;

  /// Usar X-Forwarded-For. Solo si hay un proxy propio delante.
  final bool trustProxy;
  final List<String> stunUrls;
  final List<String> turnUrls;
  final String? turnSecret;
  final int joinsPerMinute;
  final int connectionsPerIp;
  final int maxHosts;
  final int maxSessionsPerIpPerHost;

  bool get hasTurn => turnSecret != null && turnUrls.isNotEmpty;

  List<Map<String, Object>> iceServers(DateTime now, {bool includeTurn = true}) {
    final secret = turnSecret;
    return [
      if (stunUrls.isNotEmpty) {'urls': stunUrls},
      if (includeTurn && secret != null && turnUrls.isNotEmpty)
        _turn(secret, now),
    ];
  }

  // Credenciales temporales de coturn (use-auth-secret): válidas 2 horas,
  // con identificador único por emisión para que --user-quota aplique por par.
  Map<String, Object> _turn(String secret, DateTime now) {
    final user =
        '${now.millisecondsSinceEpoch ~/ 1000 + _turnTtlSeconds}:remoto-${randomHex(4)}';
    final mac = Hmac(sha1, utf8.encode(secret)).convert(utf8.encode(user));
    return {
      'urls': turnUrls,
      'username': user,
      'credential': base64.encode(mac.bytes),
    };
  }
}

class _Session {
  _Session(this.id, this.host, this.viewer);
  final String id;
  final _Conn host, viewer;
}

class _Conn {
  _Conn(this.socket, this.ip, this.nonce);
  final WebSocket socket;
  final String ip;
  final String nonce;
  String? hostId;
  String? hostKey;
  String? hostSecretHash;
  bool registering = false;
  final sessions = <String, _Session>{};

  bool _closed = false;

  void send(Map<String, Object?> m) {
    if (_closed || socket.readyState != WebSocket.open) return;
    try {
      socket.add(jsonEncode(m));
    } on StateError {
      // readyState puede seguir "open" con el envío ya cerrado.
      _closed = true;
    }
  }

  void close(int code, [String? reason]) {
    _closed = true;
    unawaited(socket.close(code, reason));
  }
}

class RemotoServer {
  RemotoServer._(this.config, this._http);

  final ServerConfig config;
  final HttpServer _http;
  final _hosts = <String, _Conn>{};
  final _hostsByKey = <String, _Conn>{};
  final _connsByIp = <String, int>{};
  final _joins = <String, List<DateTime>>{};
  final _open = <_Conn>{};
  late final Timer _sweeper;

  int get port => _http.port;
  InternetAddress get address => _http.address;

  static Future<RemotoServer> start(ServerConfig config) async {
    final address = config.listenAddress;
    final HttpServer http;
    try {
      http = await HttpServer.bind(
        address ?? InternetAddress.anyIPv4,
        config.port,
      );
    } on SocketException catch (e) {
      // EADDRNOTAVAIL en Linux, macOS y Windows.
      if (address != null &&
          const {99, 49, 10049}.contains(e.osError?.errorCode)) {
        throw ServerStartException(
          'Este equipo no tiene la dirección $address (LISTEN_ADDRESS). Si es '
          'de una VPN como Tailscale, revisa que esté conectada.',
        );
      }
      throw ServerStartException(
        'No se pudo escuchar en ${address ?? 'el equipo'}, puerto '
        '${config.port}: ${e.osError?.message ?? e.message}',
      );
    }
    final server = RemotoServer._(config, http);
    server._sweeper = Timer.periodic(
      const Duration(minutes: 1),
      (_) => server._sweep(),
    );
    http.listen((r) => unawaited(server._handle(r)));
    return server;
  }

  Future<void> stop() async {
    _sweeper.cancel();
    for (final c in _open.toList()) {
      c.close(WebSocketStatus.goingAway);
    }
    await _http.close(force: true);
  }

  void _sweep() {
    final limit = DateTime.now().subtract(const Duration(minutes: 1));
    _joins.removeWhere((_, times) => times.every((t) => t.isBefore(limit)));
  }

  String _ipOf(HttpRequest r) {
    if (config.trustProxy) {
      // El último valor lo agrega nuestro proxy; los anteriores los pudo
      // inventar el cliente.
      final fwd = r.headers['x-forwarded-for']?.last.split(',').last.trim();
      if (fwd != null && fwd.isNotEmpty) return fwd;
    }
    return r.connectionInfo?.remoteAddress.address ?? '?';
  }

  Future<void> _handle(HttpRequest r) async {
    try {
      switch (r.uri.path) {
        case '/ws' when WebSocketTransformer.isUpgradeRequest(r):
          await _accept(r);
        case '/health':
          r.response.write('ok');
          await r.response.close();
        default:
          await _static(r);
      }
    } catch (e) {
      stderr.writeln('Error atendiendo ${r.uri.path}: $e');
      try {
        r.response.statusCode = 500;
        await r.response.close();
      } catch (_) {
        // La respuesta ya había comenzado o el cliente se fue.
      }
    }
  }

  Future<void> _accept(HttpRequest r) async {
    final ip = _ipOf(r);
    if ((_connsByIp[ip] ?? 0) >= config.connectionsPerIp) {
      r.response.statusCode = HttpStatus.tooManyRequests;
      await r.response.close();
      return;
    }
    _connsByIp[ip] = (_connsByIp[ip] ?? 0) + 1;
    final WebSocket socket;
    try {
      socket = await WebSocketTransformer.upgrade(r);
    } catch (_) {
      _releaseIp(ip);
      rethrow;
    }
    socket.pingInterval = const Duration(seconds: 20);
    final conn = _Conn(socket, ip, randomHex(16));
    _open.add(conn);
    // Sin credenciales TURN antes de autenticar/unirse: evita cosecha anónima.
    conn.send({
      't': 'ice',
      'servers': config.iceServers(DateTime.now(), includeTurn: false),
      'nonce': conn.nonce,
    });
    socket.listen(
      (data) => unawaited(_onData(conn, data)),
      onDone: () => _drop(conn),
      onError: (_) {},
      cancelOnError: false,
    );
  }

  void _releaseIp(String ip) {
    final n = (_connsByIp[ip] ?? 1) - 1;
    n <= 0 ? _connsByIp.remove(ip) : _connsByIp[ip] = n;
  }

  Future<void> _onData(_Conn c, Object? data) async {
    if (data is! String || data.length > _maxMessage) {
      c.close(WebSocketStatus.messageTooBig);
      return;
    }
    final Object? m;
    try {
      m = jsonDecode(data);
    } on FormatException {
      c.close(WebSocketStatus.unsupportedData);
      return;
    }
    if (m is! Map) return;
    switch (m) {
      case {
            't': 'host',
            'id': final String id,
            'pub': final String pub,
            'sig': final String sig,
          }
          when parseDeviceId(id) == id && isPublicKey(pub):
        await _registerSignedHost(c, id, pub, sig);
      case {'t': 'host', 'secret': final String secret}
          when secret.length >= 32 && secret.length <= 128:
        _registerHost(c, secret);
      case {'t': 'join', 'id': final String id}:
        final hostKey = m['hostKey'];
        _join(c, id, hostKey: hostKey is String ? hostKey : null);
      case {'t': 'signal', 'sid': final String sid, 'data': final Map data}:
        final s = c.sessions[sid];
        if (s == null) return;
        final other = identical(s.host, c) ? s.viewer : s.host;
        other.send({'t': 'signal', 'sid': sid, 'data': data});
      case {'t': 'end', 'sid': final String sid}:
        final s = c.sessions[sid];
        if (s != null) _end(s, c);
    }
  }

  Future<void> _registerSignedHost(
    _Conn c,
    String id,
    String pub,
    String sig,
  ) async {
    if (c.hostId != null || c.hostKey != null || c.registering) return;
    c.registering = true;
    final ok = await verifySignature(
      pub,
      hostRegisterTranscript(id, c.nonce),
      sig,
    );
    c.registering = false;
    if (!ok || c._closed || !_open.contains(c) || c.hostId != null || c.hostKey != null) {
      if (!c._closed && _open.contains(c)) {
        c.send({'t': 'error', 'code': 'signature'});
        c.close(4002, 'signature');
      }
      return;
    }
    final oldByKey = _hostsByKey[pub];
    final oldById = _hosts[id];
    final idTakenByOther = oldById != null && oldById.hostKey != pub;
    // Si el ID está libre o pertenece a esta misma llave, reclamarlo también;
    // si otro lo ocupó, igualmente registrar por llave pública para que todos
    // los dispositivos emparejados puedan conectar sin interrupción.
    if (oldByKey == null && _hostsByKey.length >= config.maxHosts) {
      c.send({'t': 'error', 'code': 'busy'});
      return;
    }
    _hostsByKey[pub] = c;
    c.hostKey = pub;
    if (!idTakenByOther) {
      _hosts[id] = c;
      c.hostId = id;
    }
    if (oldByKey != null && !identical(oldByKey, c)) {
      oldByKey.close(4001, 'replaced');
    } else if (!idTakenByOther && oldById != null && !identical(oldById, c)) {
      oldById.close(4001, 'replaced');
    }
    c.send({'t': 'registered', 'id': id});
    if (config.hasTurn) {
      c.send({'t': 'ice', 'servers': config.iceServers(DateTime.now())});
    }
  }

  void _registerHost(_Conn c, String secret) {
    if (c.hostId != null || c.hostKey != null || c.registering) return;
    final id = deviceIdFromSecret(secret);
    final secretHash = sha256.convert(utf8.encode(secret)).toString();
    final old = _hosts[id];
    // Impide desplazar un host legítimo probando otro secreto que colisione
    // en los 9 dígitos del ID, o sobre un ID ya registrado con llave Ed25519.
    if (old != null &&
        (old.hostSecretHash == null ||
            !sameMac(old.hostSecretHash!, secretHash))) {
      c.send({'t': 'error', 'code': 'id_taken'});
      c.close(4002, 'id_taken');
      return;
    }
    if (old == null && _hosts.length >= config.maxHosts) {
      c.send({'t': 'error', 'code': 'busy'});
      return;
    }
    _hosts[id] = c;
    c.hostId = id;
    c.hostSecretHash = secretHash;
    // Mismo equipo que se reconectó: la conexión anterior ya no sirve.
    if (old != null) {
      old.close(4001, 'replaced');
    }
    c.send({'t': 'registered', 'id': id});
    if (config.hasTurn) {
      c.send({'t': 'ice', 'servers': config.iceServers(DateTime.now())});
    }
  }

  void _join(_Conn c, String id, {String? hostKey}) {
    final now = DateTime.now();
    final recent = _joins.putIfAbsent(c.ip, () => [])
      ..removeWhere((t) => now.difference(t) > const Duration(minutes: 1));
    if (recent.length >= config.joinsPerMinute) {
      c.send({'t': 'error', 'code': 'rate'});
      return;
    }
    recent.add(now);
    _Conn? host;
    if (hostKey != null) {
      host = _hostsByKey[hostKey];
      // Solo respaldar con `_hosts[id]` si es un host legado sin `hostKey`;
      // nunca entregar un host registrado con otra llave pública.
      if (host == null) {
        final legacy = _hosts[id];
        if (legacy != null && legacy.hostKey == null) host = legacy;
      }
    } else {
      host = _hosts[id];
    }
    if (host == null) {
      c.send({'t': 'error', 'code': 'offline'});
      return;
    }
    final sameIpOnHost =
        host.sessions.values.where((s) => s.viewer.ip == c.ip).length;
    if (host.sessions.length >= _maxSessionsPerHost ||
        sameIpOnHost >= config.maxSessionsPerIpPerHost ||
        c.sessions.isNotEmpty) {
      c.send({'t': 'error', 'code': 'busy'});
      return;
    }
    final s = _Session(randomHex(16), host, c);
    host.sessions[s.id] = s;
    c.sessions[s.id] = s;
    c.send({'t': 'joined', 'sid': s.id});
    if (config.hasTurn) {
      final freshIce = {'t': 'ice', 'servers': config.iceServers(now)};
      c.send(freshIce);
      // Renueva también las credenciales TURN del host antes de `peer`.
      host.send(freshIce);
    }
    host.send({'t': 'peer', 'sid': s.id});
  }

  void _end(_Session s, _Conn by) {
    s.host.sessions.remove(s.id);
    s.viewer.sessions.remove(s.id);
    final other = identical(s.host, by) ? s.viewer : s.host;
    other.send({'t': 'end', 'sid': s.id});
  }

  void _drop(_Conn c) {
    if (!_open.remove(c)) return;
    _releaseIp(c.ip);
    if (c.hostId != null && identical(_hosts[c.hostId], c)) {
      _hosts.remove(c.hostId);
    }
    if (c.hostKey != null && identical(_hostsByKey[c.hostKey], c)) {
      _hostsByKey.remove(c.hostKey);
    }
    for (final s in c.sessions.values.toList()) {
      _end(s, c);
    }
  }

  static const _types = {
    'html': 'text/html; charset=utf-8',
    'js': 'text/javascript; charset=utf-8',
    'mjs': 'text/javascript; charset=utf-8',
    'json': 'application/json',
    'wasm': 'application/wasm',
    'css': 'text/css; charset=utf-8',
    'png': 'image/png',
    'ico': 'image/x-icon',
    'svg': 'image/svg+xml',
    'ttf': 'font/ttf',
    'otf': 'font/otf',
    'woff2': 'font/woff2',
  };

  Future<void> _static(HttpRequest r) async {
    final root = config.webRoot;
    final res = r.response;
    if (root == null || (r.method != 'GET' && r.method != 'HEAD')) {
      res.statusCode = HttpStatus.notFound;
      return res.close();
    }
    final rootPath = Directory(root).resolveSymbolicLinksSync();
    final String decodedPath;
    try {
      decodedPath = Uri.decodeComponent(r.uri.path);
    } on FormatException {
      res.statusCode = HttpStatus.badRequest;
      return res.close();
    } on ArgumentError {
      res.statusCode = HttpStatus.badRequest;
      return res.close();
    }
    var file = File('$rootPath$decodedPath');
    if (r.uri.path.endsWith('/')) file = File('${file.path}index.html');
    if (!file.existsSync() ||
        !file.resolveSymbolicLinksSync().startsWith('$rootPath/')) {
      res.statusCode = HttpStatus.notFound;
      return res.close();
    }
    final ext = file.path.split('.').last;
    res.headers
      ..set('content-type', _types[ext] ?? 'application/octet-stream')
      ..set('x-content-type-options', 'nosniff')
      ..set('x-frame-options', 'DENY')
      ..set('referrer-policy', 'no-referrer')
      ..set('content-security-policy', _csp)
      ..set('cache-control', 'no-cache')
      ..contentLength = file.lengthSync();
    if (r.method == 'GET') await res.addStream(file.openRead());
    return res.close();
  }
}
