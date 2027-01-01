import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'web_socket.dart';

typedef Json = Map<String, dynamic>;

/// Una conexión al servidor de encuentro. No se reconecta sola: eso lo decide
/// quien la usa.
class Signaling {
  Signaling._(
    this._channel,
    this.iceServers,
    this.messages, {
    this.serverNonce,
  });

  final WebSocketChannel _channel;
  List<Json> iceServers;

  /// Desafío enviado por el servidor al abrir el enlace, si lo soporta.
  final String? serverNonce;

  /// Termina cuando la conexión se cierra.
  final Stream<Json> messages;

  int? get closeCode => _channel.closeCode;

  static Future<Signaling> connect(
    String url, {
    Duration timeout = const Duration(seconds: 10),
    // Tras suspender el equipo o cambiar de red, la conexión puede quedar muerta
    // sin aviso: se vería "Listo" y nadie podría entrar.
    Duration pingInterval = const Duration(seconds: 20),
  }) async {
    final channel = openWebSocket(Uri.parse(url), pingInterval: pingInterval);
    final messages = StreamController<Json>();
    final ice = Completer<(List<Json>, String?)>();
    Signaling? instance;
    channel.stream.listen(
      (data) {
        final m = data is String ? jsonDecode(data) : null;
        if (m is! Json) return;
        if (m['t'] == 'ice') {
          final servers = (m['servers'] as List).cast<Json>();
          if (!ice.isCompleted) {
            ice.complete((servers, m['nonce'] as String?));
          } else {
            instance?.iceServers = servers;
          }
        } else {
          messages.add(m);
        }
      },
      onError: (Object e) {
        if (!ice.isCompleted) ice.completeError(e);
      },
      onDone: () {
        instance?._closed = true;
        if (!ice.isCompleted) ice.completeError(StateError('cerrado'));
        messages.close();
      },
    );
    // Los fallos de conexión llegan por ambas vías; basta con una.
    channel.ready.ignore();
    try {
      final (servers, nonce) = await ice.future.timeout(timeout);
      return instance = Signaling._(
        channel,
        servers,
        messages.stream,
        serverNonce: nonce,
      );
    } catch (_) {
      channel.sink.close().ignore();
      rethrow;
    }
  }

  bool _closed = false;

  /// Si la conexión ya se cerró, el mensaje se descarta: quien termina una
  /// sesión no debe fallar por no poder avisar.
  void send(Json message) {
    if (!_closed) _channel.sink.add(jsonEncode(message));
  }

  void signal(String sid, Json data) =>
      send({'t': 'signal', 'sid': sid, 'data': data});

  void end(String sid) => send({'t': 'end', 'sid': sid});

  void close() {
    _closed = true;
    _channel.sink.close().ignore();
  }
}

/// Acepta "midominio.cl", "http://192.168.1.5:8080" o una URL ws(s) completa y
/// devuelve la URL del WebSocket, o `null` si no se entiende.
String? normalizeServerUrl(String input) {
  var s = input.trim();
  if (s.isEmpty) return null;
  if (!s.contains('://')) {
    final host = s.split(RegExp('[:/]')).first;
    final local =
        host == 'localhost' ||
        !host.contains('.') ||
        RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(host);
    s = '${local ? 'ws' : 'wss'}://$s';
  }
  final uri = Uri.tryParse(s);
  if (uri == null || uri.host.isEmpty) return null;
  final scheme = switch (uri.scheme) {
    'ws' || 'http' => 'ws',
    'wss' || 'https' => 'wss',
    _ => null,
  };
  if (scheme == null) return null;
  final path = uri.path.isEmpty || uri.path == '/' ? '/ws' : uri.path;
  return Uri(
    scheme: scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: path,
  ).toString();
}

/// `true` si [url] usa WebSocket sin cifrar (`ws://`) fuera de `localhost` y
/// de Tailscale (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`, `*.ts.net`).
bool isInsecureServerUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'ws') return false;
  final h = uri.host.toLowerCase();
  if (h == 'localhost' ||
      h == '127.0.0.1' ||
      h == '::1' ||
      h.endsWith('.ts.net') ||
      h.startsWith('fd7a:115c:a1e0:')) {
    return false;
  }
  final parts = h.split('.');
  if (parts.length == 4) {
    final a = int.tryParse(parts[0]);
    final b = int.tryParse(parts[1]);
    if (a == 100 && b != null && b >= 64 && b <= 127) return false;
  }
  return true;
}
