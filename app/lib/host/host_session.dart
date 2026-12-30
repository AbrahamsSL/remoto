import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:remoto_protocol/remoto_protocol.dart';

import '../core/audio_check.dart';
import '../core/signaling.dart';
import 'capture.dart';
import 'host_service.dart';
import 'input_receiver.dart';
import 'sdp_bitrate.dart';

/// Un equipo que intenta conectarse a este. No se captura la pantalla ni se
/// abre ningún enlace hasta comprobar la clave.
class HostSession {
  HostSession({
    required this.service,
    required this.signaling,
    required this.sid,
  });

  final HostService service;
  final Signaling signaling;
  final String sid;

  final _nonce = randomHex(16);
  final _closed = Completer<void>();
  Future<void> get closed => _closed.future;

  String viewerName = '';
  bool connected = false;

  bool _gotOffer = false;
  Timer? _timeout, _dropTimer;
  RTCPeerConnection? _pc;
  RTCDataChannel? _channel;
  RTCRtpSender? _sender;
  MediaStream? _stream;
  InputReceiver? _input;
  final _candidates = <RTCIceCandidate>[];
  bool _remoteSet = false;
  List<Monitor> _monitors = const [];
  String _monitor = '';

  void start() {
    _timeout = Timer(const Duration(seconds: 30), close);
    signaling.signal(sid, {'k': 'hello', 'nonce': _nonce});
  }

  Future<void> onSignal(Json m) async {
    try {
      switch (m['k']) {
        case 'offer':
          await _onOffer(m);
        case 'ice':
          final c = m['c'];
          if (c is! Json || _candidates.length > 100) return;
          final candidate = RTCIceCandidate(
            c['candidate'] as String?,
            c['sdpMid'] as String?,
            c['sdpMLineIndex'] as int?,
          );
          _remoteSet
              ? await _pc?.addCandidate(candidate)
              : _candidates.add(candidate);
      }
    } catch (e, st) {
      debugPrint('Falló la conexión entrante: $e\n$st');
      _fail(e is CaptureException ? 'capture' : 'error');
    }
  }

  void _fail(String code) {
    if (_closed.isCompleted) return;
    signaling.signal(sid, {'k': 'fail', 'code': code});
    unawaited(close());
  }

  Future<void> _onOffer(Json m) async {
    if (_gotOffer) return;
    _gotOffer = true;
    final sdp = m['sdp'], nonce = m['nonce'], name = m['name'];
    if (sdp is! String || !isNonce(nonce) || name is! String) {
      return _fail('error');
    }
    final key = await service.sessionKey();
    String sign(Role role, String text) => signSdp(
      key: key,
      role: role,
      deviceId: service.settings.deviceId,
      hostNonce: _nonce,
      viewerNonce: nonce as String,
      sdp: text,
    );
    if (!sameMac(sign(Role.viewer, '$sdp\n$name'), m['mac'])) {
      return _fail('key');
    }

    if (!audioAvailable) return _fail('audio');

    _timeout?.cancel();
    viewerName = name.length > 60 ? name.substring(0, 60) : name;
    if (!service.settings.unattended) signaling.signal(sid, {'k': 'wait'});
    if (!await service.authorize(this, viewerName)) return _fail('denied');
    if (_closed.isCompleted) return;
    if (!service.activate(this)) return _fail('denied');
    _timeout = Timer(const Duration(seconds: 90), close);

    _monitors = await listMonitors();
    if (_monitors.isEmpty) {
      throw const CaptureException('No se encontró ninguna pantalla.');
    }
    _monitor = _monitors.first.id;
    final stream = await captureMonitor(_monitor);
    if (_closed.isCompleted) return stopCapture(stream);
    _stream = stream;

    final pc = await createPeerConnection({
      'iceServers': signaling.iceServers,
      'sdpSemantics': 'unified-plan',
    });
    if (_closed.isCompleted) return pc.dispose();
    _pc = pc;
    pc.onIceCandidate = (c) =>
        signaling.signal(sid, {'k': 'ice', 'c': c.toMap()});
    pc.onConnectionState = _onConnectionState;
    pc.onDataChannel = _onChannel;
    await pc.setRemoteDescription(
      RTCSessionDescription(withStartBitrate(sdp), 'offer'),
    );
    _remoteSet = true;
    for (final c in _candidates) {
      await pc.addCandidate(c);
    }
    _sender = await pc.addTrack(stream.getVideoTracks().first, stream);
    await _tuneQuality();
    final answer = await pc.createAnswer();
    await pc.setLocalDescription(answer);
    signaling.signal(sid, {
      'k': 'answer',
      'sdp': answer.sdp,
      'mac': sign(Role.host, answer.sdp!),
    });
  }

  /// En un escritorio importa más leer el texto que la fluidez.
  Future<void> _tuneQuality() async {
    try {
      final p = _sender!.parameters;
      p.degradationPreference = RTCDegradationPreference.MAINTAIN_RESOLUTION;
      for (final e in p.encodings ?? <RTCRtpEncoding>[]) {
        e.maxBitrate = 10 * 1000 * 1000;
        e.maxFramerate = 30;
      }
      await _sender!.setParameters(p);
    } catch (e) {
      debugPrint('No se pudo ajustar la calidad: $e');
    }
  }

  void _onConnectionState(RTCPeerConnectionState s) {
    _dropTimer?.cancel();
    switch (s) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        connected = true;
        _timeout?.cancel();
        // Recién aquí existen todos los parámetros de envío.
        unawaited(_tuneQuality());
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        // Un corte breve de red se recupera solo; soltar teclas por si acaso.
        _input?.releaseAll();
        _dropTimer = Timer(const Duration(seconds: 10), close);
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
      case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
        unawaited(close());
      default:
    }
  }

  void _onChannel(RTCDataChannel channel) {
    if (_channel != null) return;
    _channel = channel;
    final injector = service.injector;
    if (injector != null) {
      injector.selectMonitor(_monitor);
      _input = InputReceiver(injector);
    }
    channel.onMessage = (m) {
      if (m.isBinary) return;
      try {
        final j = jsonDecode(m.text);
        if (j is Json) _onControl(j);
      } catch (e) {
        debugPrint('Mensaje de control inválido: $e');
      }
    };
    channel.onDataChannelState = (s) {
      if (s == RTCDataChannelState.RTCDataChannelOpen) unawaited(_sendInfo());
      if (s == RTCDataChannelState.RTCDataChannelClosed) unawaited(close());
    };
    if (channel.state == RTCDataChannelState.RTCDataChannelOpen) {
      unawaited(_sendInfo());
    }
  }

  void _send(Json m) =>
      _channel?.send(RTCDataChannelMessage(jsonEncode(m))).ignore();

  Future<void> _sendInfo() async => _send({
    't': 'info',
    'name': service.settings.deviceName,
    'os': defaultTargetPlatform.name,
    'problem': await service.injector?.problem(),
    'monitors': [
      for (final m in _monitors) {'id': m.id, 'name': m.name},
    ],
    'monitor': _monitor,
  });

  void _onControl(Json m) {
    switch (m['t']) {
      case 'monitor':
        unawaited(_switchMonitor(m['id']));
      case 'clip':
        final s = m['s'];
        if (s is String) Clipboard.setData(ClipboardData(text: s)).ignore();
      case 'getclip':
        unawaited(_sendClipboard());
      default:
        _input?.handle(m);
    }
  }

  Future<void> _sendClipboard() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    // WebRTC limita el tamaño de cada mensaje.
    _send({'t': 'clip', 's': text.length > 50000 ? '' : text});
  }

  Future<void> _switchMonitor(Object? id) async {
    if (id == _monitor || !_monitors.any((m) => m.id == id)) return;
    try {
      final next = await captureMonitor(id as String);
      if (_closed.isCompleted) return await stopCapture(next);
      final old = _stream;
      await _sender?.replaceTrack(next.getVideoTracks().first);
      _stream = next;
      _monitor = id;
      service.injector?.selectMonitor(id);
      if (old != null) await stopCapture(old);
    } catch (e) {
      debugPrint('No se pudo cambiar de pantalla: $e');
    }
    await _sendInfo();
  }

  Future<void> close() async {
    if (_closed.isCompleted) return;
    _closed.complete();
    connected = false;
    _timeout?.cancel();
    _dropTimer?.cancel();
    _input?.releaseAll();
    service.onSessionClosed(this);
    signaling.end(sid);
    try {
      final stream = _stream;
      if (stream != null) await stopCapture(stream);
      await _channel?.close();
      await _pc?.close();
      await _pc?.dispose();
    } catch (e) {
      debugPrint('Al cerrar la sesión: $e');
    }
  }
}
