import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';
import 'package:remoto_protocol/pairing.dart';

import '../host/host_service.dart';
import 'request_card.dart';

/// Muestra el QR de emparejamiento. Al cerrarse, el código deja de servir.
class InviteDialog extends StatefulWidget {
  const InviteDialog({super.key, required this.host});
  final HostService host;

  @override
  State<InviteDialog> createState() => _InviteDialogState();
}

class _InviteDialogState extends State<InviteDialog> {
  late PairingInvite _invite;
  final _opened = DateTime.now();
  late final Timer _tick;
  String? _pairedName;

  @override
  void initState() {
    super.initState();
    _invite = PairingInvite()..cancel();
    // Crear la invitación avisa a la pantalla de inicio, que está dibujándose.
    WidgetsBinding.instance.addPostFrameCallback((_) => _renew());
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    widget.host.settings.addListener(_onSettings);
    widget.host.addListener(_refresh);
  }

  @override
  void dispose() {
    _tick.cancel();
    widget.host.settings.removeListener(_onSettings);
    widget.host.removeListener(_refresh);
    widget.host.cancelInvite();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _renew() => _invite = widget.host.newInvite();

  void _onSettings() {
    for (final d in widget.host.settings.paired) {
      if (!d.since.isBefore(_opened)) _pairedName = d.name;
    }
    _refresh();
  }

  static bool _onlyLocal(String server) =>
      const {'localhost', '127.0.0.1', '::1'}.contains(Uri.parse(server).host);

  @override
  Widget build(BuildContext context) {
    final host = widget.host;
    final request = host.pending;
    final name = _pairedName;
    final Widget body;
    if (name != null) {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.check_circle_outline, size: 56),
          const SizedBox(height: 12),
          Text('"$name" ya puede conectarse a este equipo.'),
        ],
      );
    } else if (request?.pairingCode != null) {
      body = RequestCard(request: request!);
    } else if (_onlyLocal(host.settings.serverUrl)) {
      body = const Text(
        'El servidor está configurado como "localhost", que otros equipos no '
        'pueden encontrar. En Ajustes, usa la dirección IP de este computador.',
      );
    } else if (host.status != HostStatus.online) {
      body = const Text('Esperando al servidor de encuentro…');
    } else {
      body = _qr(context);
    }
    return AlertDialog(
      title: const Text('Emparejar un dispositivo'),
      content: SizedBox(width: 340, child: body),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(name == null ? 'Cancelar' : 'Listo'),
        ),
      ],
    );
  }

  Widget _qr(BuildContext context) {
    final left = _invite.expiresAt.difference(DateTime.now()).inSeconds;
    if (!_invite.valid) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('El código venció o ya se usó.'),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => setState(_renew),
            child: const Text('Mostrar uno nuevo'),
          ),
        ],
      );
    }
    final code = widget.host.pairingCode(_invite);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          'En el celular, abre Remoto, toca "Emparejar" y apunta la cámara '
          'aquí.',
        ),
        const SizedBox(height: 16),
        Semantics(
          label: 'Código QR de emparejamiento',
          child: SizedBox.square(
            dimension: 280,
            child: CustomPaint(painter: _QrPainter(code)),
          ),
        ),
        const SizedBox(height: 12),
        Text('Sirve una sola vez. Vence en $left s.'),
        TextButton.icon(
          onPressed: () =>
              Clipboard.setData(ClipboardData(text: code)).ignore(),
          icon: const Icon(Icons.copy),
          label: const Text('Copiar como texto'),
        ),
      ],
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.data)
    : _image = QrImage(QrCode(payload: QrPayload.fromString(data)));

  final String data;
  final QrImage _image;

  @override
  void paint(Canvas canvas, Size size) {
    // Siempre negro sobre blanco y con margen, también en tema oscuro.
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final n = _image.moduleCount;
    final cell = size.width / (n + 8);
    final ink = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (_image.isDark(y, x)) {
          canvas.drawRect(
            Rect.fromLTWH((x + 4) * cell, (y + 4) * cell, cell, cell),
            ink,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.data != data;
}
