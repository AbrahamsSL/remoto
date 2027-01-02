import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:remoto_protocol/remoto_protocol.dart';

import '../core/app_version.dart';
import '../core/autostart.dart';
import '../core/settings.dart';
import '../core/signaling.dart';
import '../host/host_service.dart';
import '../viewer/pairing_page.dart';
import '../viewer/viewer_page.dart';
import '../viewer/viewer_session.dart';
import 'invite_dialog.dart';
import 'login_dialog.dart';
import 'request_card.dart';

class HomePage extends StatelessWidget {
  const HomePage({super.key, required this.settings, required this.host});

  final Settings settings;
  final HostService host;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([settings, host]),
    builder: (context, _) {
      final connect = _ConnectCard(settings: settings);
      final share = HostService.supported
          ? _ShareCard(settings: settings, host: host)
          : null;
      return Scaffold(
        appBar: AppBar(
          title: const Text('Remoto'),
          actions: [
            IconButton(
              tooltip: 'Ajustes',
              onPressed: () => _openSettings(context, settings),
              icon: const Icon(Icons.settings_outlined),
            ),
            const SizedBox(width: 8),
          ],
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: share == null ? 520 : 960),
              child: LayoutBuilder(
                builder: (context, box) => SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (settings.serverUrl.isEmpty)
                        _Notice(
                          text:
                              'Falta indicar el servidor de encuentro para '
                              'poder conectarse.',
                          action: 'Configurar',
                          onPressed: () => _openSettings(context, settings),
                        )
                      else if (isInsecureServerUrl(settings.serverUrl))
                        _Notice(
                          text:
                              'El servidor usa ws:// sin cifrar fuera de '
                              'Tailscale. En redes abiertas conviene usar '
                              'wss:// o conectar por Tailscale.',
                          action: 'Cambiar',
                          onPressed: () => _openSettings(context, settings),
                        ),
                      if (host.pending case final request?)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: RequestCard(request: request),
                        ),
                      if (share != null && box.maxWidth >= 760)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: connect),
                            const SizedBox(width: 16),
                            Expanded(child: share),
                          ],
                        )
                      else ...[
                        connect,
                        if (share != null) ...[
                          const SizedBox(height: 16),
                          share,
                        ],
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

String _date(DateTime d) =>
    '${'${d.day}'.padLeft(2, '0')}-${'${d.month}'.padLeft(2, '0')}-${d.year}';

String _time(DateTime d) =>
    '${'${d.hour}'.padLeft(2, '0')}:${'${d.minute}'.padLeft(2, '0')}';

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 16),
          ...children,
        ],
      ),
    ),
  );
}

class _Notice extends StatelessWidget {
  const _Notice({required this.text, this.action, this.onPressed});
  final String text;
  final String? action;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.tertiaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text, style: TextStyle(color: colors.onTertiaryContainer)),
          if (action != null)
            TextButton(onPressed: onPressed, child: Text(action!)),
        ],
      ),
    );
  }
}

class _ConnectCard extends StatefulWidget {
  const _ConnectCard({required this.settings});
  final Settings settings;

  @override
  State<_ConnectCard> createState() => _ConnectCardState();
}

class _ConnectCardState extends State<_ConnectCard> {
  final _id = TextEditingController(), _key = TextEditingController();
  bool _remember = true;
  String? _idError, _keyError;

  @override
  void dispose() {
    _id.dispose();
    _key.dispose();
    super.dispose();
  }

  void _submit() {
    final id = parseDeviceId(_id.text), key = parseAccessKey(_key.text);
    setState(() {
      _idError = id == null ? 'El ID son 9 números' : null;
      _keyError = key == null ? 'La clave tiene 12 letras y números' : null;
    });
    if (id == null || key == null) return;
    _open(
      SavedDevice(id: id, name: 'Equipo', accessKey: key),
      remember: _remember,
    );
  }

  Future<void> _pair() async {
    final device = await Navigator.push(
      context,
      MaterialPageRoute<SavedDevice>(
        builder: (_) => PairingPage(settings: widget.settings),
      ),
    );
    if (device != null && mounted) _open(device);
  }

  Future<void> _forget(SavedDevice d) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('¿Olvidar ${d.name}?'),
        content: Text(
          d.hostKey == null
              ? 'Para volver a entrar tendrás que escribir su ID y su clave.'
              : 'Para volver a entrar tendrás que emparejarlo de nuevo, frente a '
                    'ese equipo.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Olvidar'),
          ),
        ],
      ),
    );
    if (ok ?? false) await widget.settings.removeDevice(d.id);
  }

  void _open(SavedDevice device, {bool remember = false}) {
    final server = device.server ?? widget.settings.serverUrl;
    if (server.isEmpty) {
      _openSettings(context, widget.settings);
      return;
    }
    unawaited(
      Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => ViewerPage(
            settings: widget.settings,
            remember: remember,
            session: ViewerSession(
              serverUrl: server,
              device: device,
              signer: widget.settings.signer,
              myName: widget.settings.deviceName,
              initialQuality: widget.settings.videoQuality,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final devices = widget.settings.devices;
    return _Section(
      title: 'Controlar otro equipo',
      children: [
        for (final d in devices)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.computer),
            title: Text(d.name),
            subtitle: Text(d.hostKey == null ? 'Con ID y clave' : 'Emparejado'),
            onTap: () => _open(d),
            trailing: IconButton(
              tooltip: 'Olvidar ${d.name}',
              onPressed: () => _forget(d),
              icon: const Icon(Icons.delete_outline),
            ),
          ),
        if (devices.isNotEmpty) const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _pair,
          icon: const Icon(Icons.qr_code_scanner),
          label: const Text('Emparejar con un computador'),
        ),
        const SizedBox(height: 8),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          shape: const Border(),
          title: const Text('Usar ID y clave'),
          children: [
            const SizedBox(height: 8),
            TextField(
              controller: _id,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: 'ID del equipo',
                hintText: '123 456 789',
                errorText: _idError,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _key,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.characters,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: 'Clave de acceso',
                hintText: 'XXXX-XXXX-XXXX',
                errorText: _keyError,
                border: const OutlineInputBorder(),
              ),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _remember,
              onChanged: (v) => setState(() => _remember = v ?? false),
              title: const Text('Recordar este equipo'),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: _submit,
                child: const Text('Conectar'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ShareCard extends StatelessWidget {
  const _ShareCard({required this.settings, required this.host});
  final Settings settings;
  final HostService host;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final viewer = host.connectedTo;
    final (status, color) = switch (host.status) {
      HostStatus.off => ('Desactivado', theme.colorScheme.outline),
      HostStatus.connecting => (
        'Buscando el servidor…',
        theme.colorScheme.tertiary,
      ),
      HostStatus.online => ('Listo para recibir conexiones', Colors.green),
      HostStatus.noServer => (
        'Falta configurar el servidor',
        theme.colorScheme.error,
      ),
      HostStatus.replaced => (
        'Remoto se abrió dos veces en este equipo. Cierra la otra ventana.',
        theme.colorScheme.error,
      ),
      HostStatus.rejected => (
        'El servidor rechazó el registro de este equipo. Reintenta más tarde.',
        theme.colorScheme.error,
      ),
    };
    return _Section(
      title: 'Este equipo',
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: settings.hosting,
          onChanged: settings.setHosting,
          title: const Text('Permitir que lo controlen'),
          subtitle: Row(
            children: [
              Icon(Icons.circle, size: 10, color: color),
              const SizedBox(width: 6),
              Expanded(child: Text(status)),
            ],
          ),
        ),
        if (host.status == HostStatus.replaced ||
            host.status == HostStatus.rejected)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: host.retry,
              child: const Text('Reintentar'),
            ),
          ),
        if (viewer != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _Notice(
              text: '$viewer está conectado a este equipo.',
              action: 'Desconectar',
              onPressed: host.disconnectViewer,
            ),
          ),
        for (final r in host.resting)
          if (viewer == null || r.name != viewer)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _Notice(
                text:
                    '${r.name} dejó su sesión en reposo. Puede volver sin que '
                    'nadie acepte aquí hasta las ${_time(r.until)}.',
                action: 'Terminar reposo',
                onPressed: () => host.endRest(r.key),
              ),
            ),
        if (settings.hosting) ...[
          _PermissionNotice(host: host),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => InviteDialog(host: host),
            ),
            icon: const Icon(Icons.qr_code),
            label: const Text('Emparejar un dispositivo'),
          ),
          const SizedBox(height: 16),
          Text('Dispositivos autorizados', style: theme.textTheme.titleSmall),
          if (settings.paired.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('Ninguno. Empareja tu celular para controlarlo.'),
            ),
          for (final d in settings.paired)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.smartphone),
              title: Text(d.name),
              subtitle: Text(
                settings.isLocked(d.publicKey)
                    ? 'Sesión cortada: pedirá usuario y contraseña'
                    : 'Desde el ${_date(d.since)}',
              ),
              trailing: TextButton(
                onPressed: () => settings.revoke(d.publicKey),
                child: const Text('Revocar'),
              ),
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Usuario y contraseña'),
            subtitle: Text(
              settings.login == null
                  ? 'Créalos para poder exigirlos al cortar la sesión desde el '
                        'celular.'
                  : 'Usuario: ${settings.login!.user}. Se piden después de '
                        'cortar la sesión.',
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (settings.login != null)
                  IconButton(
                    tooltip: 'Quitar usuario y contraseña',
                    onPressed: () => _confirmNoLogin(context),
                    icon: const Icon(Icons.delete_outline),
                  ),
                TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => LoginDialog(settings: settings),
                  ),
                  child: Text(settings.login == null ? 'Crear' : 'Cambiar'),
                ),
              ],
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: settings.unattended,
            onChanged: settings.setUnattended,
            title: const Text('Entrar sin aceptar aquí'),
            subtitle: Text(
              settings.unattended
                  ? 'Los dispositivos autorizados entran directamente.'
                  : 'Alguien debe aceptar cada conexión en este equipo.',
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: settings.allowAccessKey,
            onChanged: settings.setAllowAccessKey,
            title: const Text('Aceptar también ID y clave'),
            subtitle: const Text(
              'Menos seguro: entra cualquiera que los tenga, sin emparejar ni '
              'pasar por el bloqueo de sesión.',
            ),
          ),
          if (settings.allowAccessKey) ...[
            _Copyable(label: 'ID', value: formatDeviceId(settings.deviceId)),
            _Copyable(
              label: 'Clave de acceso',
              value: formatAccessKey(settings.accessKey),
              secret: true,
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => _confirmNewKey(context),
                child: const Text('Cambiar la clave'),
              ),
            ),
          ],
          if (!settings.secureStorageWorks)
            const _Notice(
              text:
                  'Este equipo no tiene un almacén seguro activo (GNOME Keyring o '
                  'KWallet): las llaves quedan sin cifrar en tu carpeta de '
                  'usuario.',
            ),
          if (host.disconnectLog.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _openDisconnectLog(context, host),
                icon: const Icon(Icons.history, size: 18),
                label: Text(
                  'Registro de conexiones (${host.disconnectLog.length})',
                ),
              ),
            ),
        ],
      ],
    );
  }

  Future<void> _confirmNoLogin(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('¿Quitar usuario y contraseña?'),
        content: const Text(
          'Los dispositivos autorizados que cortaron su sesión volverán a '
          'entrar sin escribirlos.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Quitar'),
          ),
        ],
      ),
    );
    if (ok ?? false) await settings.setLogin(null);
  }

  Future<void> _confirmNewKey(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('¿Cambiar la clave?'),
        content: const Text(
          'Los equipos que la tengan guardada dejarán de poder entrar.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Cambiar'),
          ),
        ],
      ),
    );
    if (ok ?? false) {
      host.disconnectViewer();
      await settings.regenerateAccessKey();
    }
  }
}

/// Avisa si falta un permiso del sistema, y vuelve a revisar al regresar a la
/// app desde los ajustes.
class _PermissionNotice extends StatefulWidget {
  const _PermissionNotice({required this.host});
  final HostService host;

  @override
  State<_PermissionNotice> createState() => _PermissionNoticeState();
}

class _PermissionNoticeState extends State<_PermissionNotice> {
  String? _problem;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        widget.host.wakeUp();
        unawaited(_check());
      },
    );
    unawaited(_check());
  }

  @override
  void didUpdateWidget(_PermissionNotice old) {
    super.didUpdateWidget(old);
    unawaited(_check());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    final p = await widget.host.injector?.problem();
    if (mounted && p != _problem) setState(() => _problem = p);
  }

  @override
  Widget build(BuildContext context) {
    final p = _problem;
    if (p == null) return const SizedBox.shrink();
    final injector = widget.host.injector;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: _Notice(
        text: p,
        action: injector?.permissionAction,
        onPressed: () async {
          await injector?.openPermissionSettings();
          await _check();
        },
      ),
    );
  }
}

class _Copyable extends StatefulWidget {
  const _Copyable({
    required this.label,
    required this.value,
    this.secret = false,
  });
  final String label, value;
  final bool secret;

  @override
  State<_Copyable> createState() => _CopyableState();
}

class _CopyableState extends State<_Copyable> {
  late bool _hidden = widget.secret;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(widget.label, style: Theme.of(context).textTheme.labelMedium),
    subtitle: Text(
      _hidden ? '••••-••••-••••' : widget.value,
      style: Theme.of(context).textTheme.titleLarge
          ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
    ),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.secret)
          IconButton(
            tooltip: _hidden ? 'Mostrar' : 'Ocultar',
            onPressed: () => setState(() => _hidden = !_hidden),
            icon: Icon(
              _hidden
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
            ),
          ),
        IconButton(
          tooltip: 'Copiar ${widget.label}',
          onPressed: () {
            Clipboard.setData(ClipboardData(text: widget.value)).ignore();
            ScaffoldMessenger.of(context)
              ..clearSnackBars()
              ..showSnackBar(
                SnackBar(content: Text('${widget.label}: copiado')),
              );
          },
          icon: const Icon(Icons.copy),
        ),
      ],
    ),
  );
}

void _openSettings(BuildContext context, Settings settings) {
  unawaited(
    showDialog<void>(
      context: context,
      builder: (_) => _SettingsDialog(settings: settings),
    ),
  );
}

String _reasonLabel(String reason) => switch (reason) {
  'drop' => 'Corte de red',
  'manual' => 'Desconectado desde este equipo',
  'timeout' => 'Sin respuesta (latido)',
  'failed' => 'Fallo del enlace WebRTC',
  'capture_ended' => 'Se dejó de compartir pantalla',
  'revoked' => 'Acceso revocado',
  'replaced' => 'Reemplazada por reconexión',
  'channel_closed' => 'El otro equipo cerró el canal',
  _ => reason,
};

void _openDisconnectLog(BuildContext context, HostService host) {
  unawaited(
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Registro de conexiones'),
        content: SizedBox(
          width: 420,
          child: host.disconnectLog.isEmpty
              ? const Text('Sin desconexiones registradas.')
              : ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final e in host.disconnectLog.reversed)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            e.viewer.isEmpty ? 'Dispositivo' : e.viewer,
                          ),
                          subtitle: Text(_reasonLabel(e.reason)),
                          trailing: Text(_time(e.at)),
                        ),
                    ],
                  ),
                ),
        ),
        actions: [
          if (host.disconnectLog.isNotEmpty) ...[
            TextButton(
              onPressed: () {
                final text = [
                  for (final e in host.disconnectLog.reversed)
                    '${_date(e.at)} ${_time(e.at)} | ${e.viewer} | '
                        '${_reasonLabel(e.reason)} (${e.reason})',
                ].join('\n');
                Clipboard.setData(ClipboardData(text: text)).ignore();
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    const SnackBar(content: Text('Registro copiado')),
                  );
              },
              child: const Text('Copiar'),
            ),
            TextButton(
              onPressed: () {
                host.clearDisconnectLog();
                Navigator.pop(context);
              },
              child: const Text('Limpiar'),
            ),
          ],
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    ),
  );
}

class _SettingsDialog extends StatefulWidget {
  const _SettingsDialog({required this.settings});
  final Settings settings;

  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  late final _server = TextEditingController(text: widget.settings.serverUrl);
  late final _name = TextEditingController(text: widget.settings.deviceName);
  late final Future<String> _version = readAppVersion();
  bool? _autostart;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (Autostart.supported) {
      unawaited(
        Autostart.isEnabled().then((v) {
          if (mounted) setState(() => _autostart = v);
        }),
      );
    }
  }

  @override
  void dispose() {
    _server.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final url = normalizeServerUrl(_server.text);
    if (url == null) {
      return setState(() => _error = 'No parece una dirección válida');
    }
    await widget.settings.setServer(url);
    final name = _name.text.trim();
    if (name.isNotEmpty) await widget.settings.setDeviceName(name);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Ajustes'),
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _server,
            autocorrect: false,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: 'Servidor de encuentro',
              hintText: 'remoto.midominio.cl o 192.168.1.10:8080',
              helperText: 'Debe ser el mismo en todos tus equipos.',
              errorText: _error,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _name,
            decoration: const InputDecoration(
              labelText: 'Nombre de este equipo',
              border: OutlineInputBorder(),
            ),
          ),
          if (Autostart.supported) ...[
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _autostart ?? false,
              onChanged: _autostart == null
                  ? null
                  : (v) async {
                      setState(() => _autostart = v);
                      try {
                        await Autostart.setEnabled(v);
                      } catch (e) {
                        debugPrint('Arranque automático: $e');
                        if (!mounted) return;
                        setState(() {
                          _autostart = !v;
                          _error = 'No se pudo cambiar el arranque automático.';
                        });
                      }
                    },
              title: const Text('Abrir al iniciar sesión'),
              subtitle: const Text(
                'Inicia Remoto automáticamente al encender este equipo.',
              ),
            ),
          ],
          const SizedBox(height: 16),
          FutureBuilder<String>(
            future: _version,
            builder: (context, snap) {
              final text = snap.data;
              if (text == null || text.isEmpty) return const SizedBox.shrink();
              return Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Versión $text',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              );
            },
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(onPressed: _save, child: const Text('Guardar')),
    ],
  );
}
