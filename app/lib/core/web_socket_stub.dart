import 'package:web_socket_channel/web_socket_channel.dart';

/// El navegador no permite enviar pings: responde solo a los del servidor.
WebSocketChannel openWebSocket(Uri uri, {required Duration pingInterval}) =>
    WebSocketChannel.connect(uri);
