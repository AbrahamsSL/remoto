import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:remoto_protocol/pairing.dart';
import 'package:remoto_protocol/remoto_protocol.dart';

import '../core/settings.dart';
import '../core/signaling.dart';
import 'viewer_session.dart';

/// Escanea el QR de un computador y se empareja con él. Devuelve el equipo
/// guardado, o `null` si se canceló.
class PairingPage extends StatefulWidget {
  const PairingPage({super.key, required this.settings});
  final Settings settings;

  static bool get canScan =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  @override
  State<PairingPage> createState() => _PairingPageState();
}

class _PairingPageState extends State<PairingPage> {
  final _text = TextEditingController();
  Signaling? _signaling;
  Timer? _timeout;
  bool _busy = false;
  String? _error, _comparison;
  SavedDevice? _done;

  @override
  void dispose() {
    _timeout?.cancel();
    _signaling?.close();
    _text.dispose();
    super.dispose();
  }

  void _use(String text) {
    if (_busy || _done != null) return;
    final code = PairingCode.parse(text);
    if (code == null) {
      return setState(() => _error = 'Ese no es un código de Remoto.');
    }
    if (code.hostKey == widget.settings.signer.publicKey) {
      return setState(() => _error = 'Ese código es de este mismo equipo.');
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    unawaited(_pair(code));
  }

  Future<void> _pair(PairingCode code) async {
    String? error;
    try {
      error = await _handshake(code);
    } catch (e) {
      debugPrint('Falló el emparejamiento: $e');
      error = _signaling == null
          ? 'No se pudo llegar al servidor ${code.server}. ¿Están en la misma '
                'red?'
          : 'No se pudo completar el emparejamiento.';
    }
    _timeout?.cancel();
    _signaling?.close();
    _signaling = null;
    if (!mounted) return;
    setState(() {
      _busy = false;
      _comparison = null;
      _error = error;
    });
  }

  /// Devuelve el error para mostrar, o `null` si quedó emparejado.
  Future<String?> _handshake(PairingCode code) async {
    final settings = widget.settings;
    final s = await Signaling.connect(code.server);
    if (!mounted) {
      s.close();
      return null;
    }
    _signaling = s;
    // Cerrar termina el ciclo de abajo.
    _timeout = Timer(const Duration(seconds: 75), s.close);
    s.send({'t': 'join', 'id': code.deviceId, 'hostKey': code.hostKey});
    String? sid;
    ViewerAuth? auth;
    var revealed = false;
    await for (final m in s.messages) {
      if (!mounted) return null;
      if (m['t'] == 'error') {
        return ViewerSession.errors[m['code']] ?? 'El servidor lo rechazó.';
      }
      if (m['t'] == 'end') return 'El computador cerró la conexión.';
      if (m['t'] == 'joined') sid = m['sid'] as String;
      final data = m['data'];
      if (m['t'] != 'signal' || m['sid'] != sid || data is! Json) continue;
      switch (data['k']) {
        case 'hello' when auth == null && isNonce(data['nonce']):
          auth = ViewerAuth(
            signer: settings.signer,
            deviceId: code.deviceId,
            hostKey: code.hostKey,
            hostNonce: data['nonce'] as String,
            name: settings.deviceName,
          );
          s.signal(sid!, {'k': 'commit', ...auth.commitMessage(code.secret)});
        case 'reveal' when auth != null && !revealed && isNonce(data['nonce']):
          revealed = true;
          final reveal = await auth.pairMessage(data['nonce'] as String);
          s.signal(sid!, {'k': 'pair', ...reveal});
        case 'wait' when auth != null && revealed && mounted:
          final number = auth.comparison;
          setState(() => _comparison = number);
        case 'fail':
          return data['code'] == 'denied'
              ? 'El computador rechazó el emparejamiento.'
              : ViewerSession.errors[data['code']] ?? 'No se pudo emparejar.';
        case 'paired' when auth != null && revealed:
          final name = data['name'];
          if (name is! String ||
              !await auth.verifyReply(
                data['sig'],
                purpose: Purpose.pair,
                hostName: name,
              )) {
            return 'La respuesta no viene del computador que mostró el código. '
                'Se canceló por seguridad.';
          }
          final device = SavedDevice(
            id: code.deviceId,
            name: name,
            server: code.server,
            hostKey: code.hostKey,
          );
          await settings.saveDevice(device);
          if (settings.serverUrl.isEmpty) await settings.setServer(code.server);
          if (mounted) setState(() => _done = device);
          return null;
      }
    }
    return 'El computador no respondió a tiempo.';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Emparejar con un computador')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: _done != null
                ? _success(context, _done!)
                : _busy
                ? _waiting(context)
                : _form(context),
          ),
        ),
      ),
    ),
  );

  Widget _success(BuildContext context, SavedDevice d) => Column(
    mainAxisAlignment: MainAxisAlignment.center,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Icon(Icons.check_circle_outline, size: 56),
      const SizedBox(height: 16),
      Text(
        'Emparejado con ${d.name}',
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.titleLarge,
      ),
      const SizedBox(height: 24),
      FilledButton(
        onPressed: () => Navigator.pop(context, d),
        child: const Text('Conectar ahora'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Listo'),
      ),
    ],
  );

  Widget _waiting(BuildContext context) {
    final number = _comparison;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (number == null) ...[
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 20),
          const Text('Contactando al computador…', textAlign: TextAlign.center),
        ] else ...[
          Text(
            number,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.displayMedium,
          ),
          const SizedBox(height: 16),
          const Text(
            'Acepta en el computador solo si muestra este mismo número.',
            textAlign: TextAlign.center,
          ),
        ],
        const SizedBox(height: 20),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
      ],
    );
  }

  Widget _form(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text(
        'En el computador, abre Remoto y elige "Emparejar un dispositivo".',
      ),
      const SizedBox(height: 16),
      if (PairingPage.canScan)
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: MobileScanner(
              onDetect: (c) {
                for (final b in c.barcodes) {
                  final v = b.rawValue;
                  if (v != null) return _use(v);
                }
              },
              errorBuilder: (_, e) => ColoredBox(
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      e.errorCode == MobileScannerErrorCode.permissionDenied
                          ? 'Falta el permiso de cámara. Actívalo en los '
                                'ajustes del teléfono o pega el código abajo.'
                          : 'No se pudo abrir la cámara. Pega el código abajo.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      if (PairingPage.canScan) const SizedBox(height: 16),
      TextField(
        controller: _text,
        autocorrect: false,
        enableSuggestions: false,
        onSubmitted: _use,
        decoration: InputDecoration(
          labelText: PairingPage.canScan
              ? 'O pega el código'
              : 'Código de emparejamiento',
          hintText: 'remoto://pair…',
          errorText: _error,
          errorMaxLines: 4,
          border: const OutlineInputBorder(),
          suffixIcon: IconButton(
            tooltip: 'Pegar',
            icon: const Icon(Icons.content_paste),
            onPressed: () async {
              final d = await Clipboard.getData(Clipboard.kTextPlain);
              if (mounted) _text.text = d?.text ?? '';
            },
          ),
        ),
      ),
      const SizedBox(height: 12),
      FilledButton(
        onPressed: () => _use(_text.text),
        child: const Text('Emparejar'),
      ),
    ],
  );
}
