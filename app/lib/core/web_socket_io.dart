import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Si el servidor no responde a un ping, la conexión se da por cerrada.
WebSocketChannel openWebSocket(Uri uri, {required Duration pingInterval}) =>
    IOWebSocketChannel.connect(uri, pingInterval: pingInterval);
