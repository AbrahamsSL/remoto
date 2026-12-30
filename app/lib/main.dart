import 'package:material_ui/material_ui.dart';

import 'core/settings.dart';
import 'host/host_service.dart';
import 'ui/home_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _start();
}

Future<void> _start() async {
  try {
    final settings = await Settings.load();
    runApp(RemotoApp(settings: settings, host: HostService(settings)));
  } on SecretsUnavailable {
    runApp(const _LockedApp());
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
class _LockedApp extends StatelessWidget {
  const _LockedApp();

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: RemotoApp._theme(Brightness.light),
    darkTheme: RemotoApp._theme(Brightness.dark),
    home: const Scaffold(
      body: Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'No se pudo abrir el almacén seguro del sistema, donde está la '
                'identidad de este equipo. Desbloquéalo y reintenta.',
                textAlign: TextAlign.center,
              ),
              SizedBox(height: 16),
              FilledButton(onPressed: _start, child: Text('Reintentar')),
            ],
          ),
        ),
      ),
    ),
  );
}
