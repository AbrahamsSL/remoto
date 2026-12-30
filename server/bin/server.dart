import 'dart:io';

import 'package:remoto_server/server.dart';

Future<void> main() async {
  final RemotoServer server;
  try {
    server = await RemotoServer.start(
      ServerConfig.fromEnv(Platform.environment),
    );
  } on ServerStartException catch (e) {
    stderr.writeln('No se pudo iniciar Remoto. $e');
    exitCode = 1;
    return;
  }
  stdout.writeln(
    'Remoto escuchando en ${server.address.address}, puerto ${server.port}',
  );
  if (server.config.turnUrls.isEmpty) {
    stdout.writeln(
      'Aviso: sin TURN, algunas redes (4G/5G, empresas) no podrán conectar.',
    );
  }
}
