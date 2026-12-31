import 'package:material_ui/material_ui.dart';

import 'viewer_session.dart';

/// Pregunta cómo dejar la sesión. `null` si se quiere seguir en ella.
Future<LeaveMode?> showLeaveDialog(
  BuildContext context, {
  required bool hasLogin,
}) => showDialog<LeaveMode>(
  context: context,
  builder: (context) => SimpleDialog(
    title: const Text('¿Cómo quieres salir?'),
    children: [
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 24),
        leading: const Icon(Icons.bedtime_outlined),
        title: const Text('Dejar en reposo'),
        subtitle: const Text(
          'Se detiene el video. Durante 8 horas vuelves directo, sin '
          'contraseña.',
        ),
        onTap: () => Navigator.pop(context, LeaveMode.rest),
      ),
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 24),
        leading: const Icon(Icons.lock_outline),
        title: const Text('Cortar la sesión'),
        subtitle: Text(
          hasLogin
              ? 'Para volver tendrás que escribir tu usuario y contraseña.'
              : 'Al volver no se pedirá contraseña: aún no la has creado. '
                    'Hazlo en Remoto, en el otro equipo.',
        ),
        onTap: () => Navigator.pop(context, LeaveMode.lock),
      ),
      Align(
        alignment: Alignment.centerRight,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Seguir conectado'),
          ),
        ),
      ),
    ],
  ),
);

/// El otro equipo no confirmó el corte. `true` para salir de todos modos.
Future<bool> showLockFailedDialog(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('No se confirmó el corte'),
        content: const Text(
          'El otro equipo no respondió. Si sales ahora, es posible que este '
          'celular pueda volver a entrar sin contraseña.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Salir igual'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Seguir conectado'),
          ),
        ],
      ),
    ) ??
    false;
