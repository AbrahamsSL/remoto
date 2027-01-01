import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'core/autostart.dart';
import 'core/settings.dart';
import 'core/tray_controller.dart';
import 'core/tray_platform.dart';
import 'host/host_service.dart';
import 'ui/home_page.dart';

TrayController? _trayController;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _start();
  if (kReleaseMode) {
    Autostart.refresh().catchError((Object e) {
      debugPrint('Arranque automático: $e');
    }).ignore();
  }
}

Future<void> _start() async {
  try {
    final settings = await Settings.load();
    final host = HostService(settings);
    await _trayController?.dispose();
    _trayController = createDesktopTrayController(settings, host);
    unawaited(_trayController?.start());
    runApp(RemotoApp(settings: settings, host: host));
  } on SecretsUnavailable {
    runApp(const LockedApp());
  }
}

class RemotoApp extends StatelessWidget {
  const RemotoApp({super.key, required this.settings, required this.host});

  final Settings settings;
  final HostService host;

  static ThemeData _theme(Brightness b) => ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xFF0B6E6E),
      brightness: b,
    ),
  );

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Remoto',
    debugShowCheckedModeBanner: false,
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    home: HomePage(settings: settings, host: host),
  );
}

/// El almacén seguro tiene la identidad de este equipo, pero está cerrado.
class LockedApp extends StatelessWidget {
  const LockedApp({super.key});

  // En el teléfono no hay nada que desbloquear a mano. Si la llave del sistema
  // se perdió, empezar de nuevo es decisión del usuario, no de la app.
  static String get _help => switch (defaultTargetPlatform) {
    TargetPlatform.android =>
      'Reinicia el teléfono y reintenta. Si sigue igual, borra los datos de '
          'Remoto en los ajustes de Android y vuelve a emparejar tus equipos.',
    TargetPlatform.iOS => 'Reinicia el dispositivo y reintenta.',
    _ => 'Desbloquéalo y reintenta.',
  };

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: RemotoApp._theme(Brightness.light),
    darkTheme: RemotoApp._theme(Brightness.dark),
    home: Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'No se pudo abrir el almacén seguro del sistema, donde está la '
                'identidad de este equipo. $_help',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              const FilledButton(onPressed: _start, child: Text('Reintentar')),
            ],
          ),
        ),
      ),
    ),
  );
}
