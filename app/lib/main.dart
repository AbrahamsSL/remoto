import 'package:material_ui/material_ui.dart';

import 'core/settings.dart';
import 'host/host_service.dart';
import 'ui/home_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = await Settings.load();
  runApp(RemotoApp(settings: settings, host: HostService(settings)));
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
