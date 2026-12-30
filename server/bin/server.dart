import 'dart:io';

import 'package:remoto_server/server.dart';

Future<void> main() async {
  final config = ServerConfig.fromEnv(Platform.environment);
  final server = await RemotoServer.start(config);
  stdout.writeln('Remoto escuchando en el puerto ${server.port}');
  if (config.turnUrls.isEmpty) {
    stdout.writeln(
      'Aviso: sin TURN, algunas redes (4G/5G, empresas) no podrán conectar.',
    );
  }
}
