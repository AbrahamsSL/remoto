import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:remoto_protocol/pairing.dart';

import '../core/settings.dart';

/// Crea o cambia el usuario y contraseña que se piden tras cortar la sesión.
class LoginDialog extends StatefulWidget {
  const LoginDialog({super.key, required this.settings});
  final Settings settings;

  @override
  State<LoginDialog> createState() => _LoginDialogState();
}

class _LoginDialogState extends State<LoginDialog> {
  late final _user = TextEditingController(text: widget.settings.login?.user);
  final _password = TextEditingController(), _again = TextEditingController();
  String? _userError, _passwordError, _againError;
  bool _saving = false;

  @override
  void dispose() {
    _user.dispose();
    _password.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final password = _password.text;
    setState(() {
      _userError = _user.text.trim().isEmpty ? 'Escribe un usuario' : null;
      _passwordError = password.length < loginPasswordMinLength
          ? 'Usa al menos $loginPasswordMinLength caracteres'
          : null;
      _againError = _again.text != password ? 'No coincide' : null;
    });
    if (_userError != null || _passwordError != null || _againError != null) {
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.settings.setLogin(
        await compute(LoginCredentials.create, (
          user: _user.text,
          password: password,
          deviceId: widget.settings.deviceId,
        )),
      );
      if (mounted) Navigator.pop(context);
    } catch (e) {
      debugPrint('Usuario y contraseña: $e');
      if (mounted) {
        setState(() {
          _saving = false;
          _againError = 'No se pudo guardar en el almacén seguro.';
        });
      }
    }
  }

  Widget _secret(TextEditingController c, String label, String? error) =>
      TextField(
        controller: c,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: label,
          errorText: error,
          border: const OutlineInputBorder(),
        ),
      );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Usuario y contraseña'),
    content: SizedBox(
      width: 420,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Se piden en el celular para volver después de cortar la sesión. '
              'Son solo de Remoto: no uses la contraseña de este computador.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _user,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Usuario',
                errorText: _userError,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            _secret(_password, 'Contraseña', _passwordError),
            const SizedBox(height: 12),
            _secret(_again, 'Repite la contraseña', _againError),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _saving ? null : () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(
        onPressed: _saving ? null : _save,
        child: Text(_saving ? 'Guardando…' : 'Guardar'),
      ),
    ],
  );
}
