import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:remoto_protocol/pairing.dart';
import 'package:remoto_protocol/remoto_protocol.dart';

import '../core/settings.dart';
import '../core/signaling.dart';
import '../core/video_quality.dart';
import 'capture.dart';
import 'host_service.dart';
import 'input_receiver.dart';
import 'sdp_bitrate.dart';

/// Un equipo que intenta conectarse a este. No se captura la pantalla ni se
/// abre ningún enlace hasta comprobar su identidad.
class HostSession {
  HostSession({
    required this.service,
    required this.signaling,
    required this.sid,
  });

  final HostService service;
  final Signaling signaling;
  final String sid;

  late final _challenge = HostChallenge(
    deviceId: service.settings.deviceId,
    hostKey: service.settings.signer.publicKey,
  );
  final _closed = Completer<void>();
  Future<void> get closed => _closed.future;

  String viewerName = '';
  bool connected = false;

  /// Llegó a estar conectado alguna vez (distinto de intentos fallidos).
  bool wasConnected = false;

  /// Cerrada explícitamente desde este equipo o por revocación: no da gracia.
  bool manualDisconnect = false;

  /// En espera de corte tras `Disconnected` (permite reemplazo rápido).
  bool get dropping => _dropTimer?.isActive ?? false;

  /// Ya demostró quién es, con su llave ([viewerKey]) o con la clave.
  bool verified = false;
  String? viewerKey;

  bool get stillAllowed {
    final key = viewerKey;
    return key != null
        ? service.settings.isPaired(key) && !service.settings.isLocked(key)
        : service.settings.allowAccessKey;
  }

  bool sameDevice(HostSession other) =>
      viewerKey != null && viewerKey == other.viewerKey;

  /// El celular ya eligió dejarla en reposo o cortarla: no se le hace más caso.
  bool leaving = false;
  Timer? _leaveTimer;

  /// Dio usuario y contraseña en esta conexión.
  bool loggedIn = false;

  /// Espera la respuesta a una petición de usuario y contraseña.
  Completer<Json?>? _login;

  bool _answered = false;
  bool _committed = false;
  Timer? _timeout, _dropTimer, _pingTimer;
  bool _peerSupportsPing = false;
  final _lastPongWatch = Stopwatch();
  String _closeReason = 'drop';

  static const _graceReasons = {'drop', 'failed', 'timeout', 'replaced'};
  RTCPeerConnection? _pc;
  RTCDataChannel? _channel;
  RTCRtpSender? _sender;
  ScreenShare? _share;
  MediaStream? _stream;
  InputReceiver? _input;
  final _candidates = <RTCIceCandidate>[];
  bool _remoteSet = false;
  String _monitor = '';
  VideoQuality _quality = VideoQuality.auto;

  void start() {
    _timeout = Timer(const Duration(seconds: 30), close);
    signaling.signal(sid, {'k': 'hello', 'nonce': _challenge.nonce});
  }

  Future<void> onSignal(Json m) async {
    try {
      switch (m['k']) {
        case 'commit' when !_answered:
          _answered = true;
          final error = _challenge.acceptCommit(m, invite: service.invite);
          if (error != null) return _fail(_errorCodes[error]!);
          _committed = true;
          signaling.signal(sid, {'k': 'reveal', 'nonce': _challenge.pairNonce});
        case 'pair' when _committed:
          _committed = false;
          await _onPair(m);
        case 'offer' when !_answered:
          _answered = true;
          await _onOffer(m);
        case 'login':
          final login = _login;
          _login = null;
          login?.complete(m);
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
      _fail(e is CaptureException ? e.code : 'error');
    }
  }

  void _fail(String code) {
    if (_closed.isCompleted) return;
    signaling.signal(sid, {'k': 'fail', 'code': code});
    unawaited(close());
  }

  static String _clean(Object? name) {
    final s = '$name'.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ').trim();
    return s.length > 60 ? s.substring(0, 60) : s;
  }

  static const _errorCodes = {
    AuthError.signature: 'signature',
    AuthError.replay: 'signature',
    AuthError.invite: 'invite',
    AuthError.unpaired: 'unpaired',
  };

  static const _loginTries = 3;

  /// Pide usuario y contraseña a un celular que cortó su sesión. La llave ya se
  /// comprobó. Devuelve `false` si no los dio.
  Future<bool> _askLogin(String key, String viewerNonce) async {
    final settings = service.settings;
    for (var i = 0; i < _loginTries; i++) {
      final credentials = settings.login;
      if (credentials == null) {
        _fail('login_missing');
        return false;
      }
      if (service.loginBlocked(key)) {
        _fail('login_rate');
        return false;
      }
      final challenge = await LoginChallenge.create(
        host: _challenge,
        signer: settings.signer,
        credentials: credentials,
        viewerKey: key,
        viewerNonce: viewerNonce,
      );
      if (_closed.isCompleted) return false;
      final answer = _login = Completer<Json?>();
      _timeout?.cancel();
      _timeout = Timer(const Duration(minutes: 3), close);
      signaling.signal(sid, {
        'k': 'login',
        ...challenge.message,
        if (i > 0) 'wrong': true,
      });
      final m = await Future.any([
        answer.future,
        closed.then<Json?>((_) => null),
      ]);
      if (m == null) return false;
      if (service.loginBlocked(key)) {
        _fail('login_rate');
        return false;
      }
      service.countLoginTry(key);
      if (await challenge.verify(m)) {
        service.clearLoginTries(key);
        // Pudieron revocarlo mientras escribía.
        if (!settings.isPaired(key)) {
          _fail('unpaired');
          return false;
        }
        loggedIn = true;
        await settings.unlockDevice(key);
        // Si la conexión falla desde aquí, que pueda reintentar.
        service.rest(this);
        return !_closed.isCompleted;
      }
    }
    _fail('login');
    return false;
  }

  Future<void> _onPair(Json m) async {
    final r = await _challenge.verifyPair(m);
    final key = r.viewerKey;
    if (key == null) return _fail(_errorCodes[r.error]!);
    _timeout?.cancel();
    viewerName = _clean(m['name']);
    final viewerNonce = m['nonce'] as String;
    signaling.signal(sid, {'k': 'wait'});
    final settings = service.settings;
    final allowed = await service.ask(
      this,
      pairingCode: comparisonCode(
        hostKey: settings.signer.publicKey,
        viewerKey: key,
        viewerNonce: viewerNonce,
        hostNonce: _challenge.pairNonce,
      ),
    );
    if (!allowed) return _fail('denied');
    final name = settings.deviceName;
    final sig = await _challenge.signReply(
      settings.signer,
      purpose: Purpose.pair,
      viewerKey: key,
      viewerNonce: viewerNonce,
      name: name,
    );
    await settings.addPaired(
      PairedDevice(publicKey: key, name: viewerName, since: DateTime.now()),
    );
    signaling.signal(sid, {'k': 'paired', 'name': name, 'sig': sig});
    await close();
  }

  /// Comprueba quién llama y devuelve cómo firmar la respuesta, o `null` si
  /// se rechazó.
  Future<Future<Json> Function(String sdp)?> _verifyOffer(Json m) async {
    final settings = service.settings;
    final nonce = m['nonce'];
    if (m['pub'] != null) {
      final r = await _challenge.verifyConnect(m, isPaired: settings.isPaired);
      final key = r.viewerKey;
      if (key == null) {
        _fail(_errorCodes[r.error]!);
        return null;
      }
      viewerKey = key;
      viewerName = _clean(m['name']);
      if (settings.isLocked(key) && !await _askLogin(key, nonce as String)) {
        return null;
      }
      final name = settings.deviceName;
      return (sdp) async => {
        'name': name,
        'sig': await _challenge.signReply(
          settings.signer,
          purpose: Purpose.connect,
          viewerKey: key,
          viewerNonce: nonce as String,
          name: name,
          sdp: sdp,
        ),
      };
    }

    // Respaldo con ID y clave, solo si está activado.
    if (!settings.allowAccessKey) {
      _fail('unpaired');
      return null;
    }
    final sdp = m['sdp'], name = m['name'];
    if (sdp is! String || !isNonce(nonce) || name is! String) {
      _fail('error');
      return null;
    }
    final key = await service.sessionKey();
    String sign(Role role, String text) => signSdp(
      key: key,
      role: role,
      deviceId: settings.deviceId,
      hostNonce: _challenge.nonce,
      viewerNonce: nonce as String,
      sdp: text,
    );
    if (!sameMac(sign(Role.viewer, '$sdp\n$name'), m['mac'])) {
      _fail('key');
      return null;
    }
    return (sdp) async => {'mac': sign(Role.host, sdp)};
  }

  Future<void> _onOffer(Json m) async {
    final reply = await _verifyOffer(m);
    if (reply == null) return;
    final sdp = m['sdp'] as String;
    verified = true;
    if (!service.audioReady()) return _fail('audio');

    _timeout?.cancel();
    viewerName = _clean(m['name']);
    if (service.willAsk(this)) signaling.signal(sid, {'k': 'wait'});
    if (!await service.authorize(this)) return _fail('denied');
    if (_closed.isCompleted) return;
    if (!stillAllowed) return _fail('unpaired');
    if (!service.activate(this)) return _fail('denied');
    _timeout = Timer(const Duration(seconds: 90), close);

    final injector = service.injector!;
    if (await injector.willAsk) signaling.signal(sid, {'k': 'wait'});
    final share = await injector.openScreens(cancelled: closed);
    if (_closed.isCompleted) return share.close();
    _share = share;
    share.ended
        ?.then((_) => close(manual: true, reason: 'capture_ended'))
        .ignore();
    if (share.monitors.isEmpty) {
      throw const CaptureException('No se encontró ninguna pantalla.');
    }
    _monitor = share.monitors.first.id;
    final stream = await share.start(_monitor);
    if (_closed.isCompleted) return share.stop(stream);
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
      ...await reply(answer.sdp!),
    });
  }

  /// Ajusta bitrate, cuadros por segundo y escala según el modo elegido.
  Future<void> _tuneQuality() async {
    try {
      final sender = _sender;
      if (sender == null) return;
      final p = sender.parameters;
      p.degradationPreference = _quality.degradationPreference;
      for (final e in p.encodings ?? <RTCRtpEncoding>[]) {
        e.maxBitrate = _quality.maxBitrate;
        e.maxFramerate = _quality.maxFramerate;
        e.scaleResolutionDownBy = _quality.scaleResolutionDownBy;
      }
      await sender.setParameters(p);
    } catch (e) {
      debugPrint('No se pudo ajustar la calidad: $e');
    }
  }

  void _onConnectionState(RTCPeerConnectionState s) {
    _dropTimer?.cancel();
    switch (s) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        connected = true;
        wasConnected = true;
        _timeout?.cancel();
        if (_peerSupportsPing) {
          _lastPongWatch
            ..reset()
            ..start();
        }
        _startHeartbeat();
        // Recién aquí existen todos los parámetros de envío.
        unawaited(_tuneQuality());
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        // Un corte breve de red se recupera solo; soltar teclas por si acaso.
        _stopHeartbeat();
        _input?.releaseAll();
        _dropTimer = Timer(
          const Duration(seconds: 10),
          () => unawaited(close(reason: 'drop')),
        );
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
      case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
        unawaited(close(reason: 'failed'));
      default:
    }
  }

  void _startHeartbeat() {
    if (_channel?.state != RTCDataChannelState.RTCDataChannelOpen) return;
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_closed.isCompleted || !connected) return;
      // Solo aplica corte por silencio si el otro extremo demostró soportar
      // ping/pong (evita cortar sesiones con versiones anteriores).
      if (_peerSupportsPing &&
          _lastPongWatch.elapsed > const Duration(seconds: 15)) {
        unawaited(close(reason: 'timeout'));
        return;
      }
      _send({'t': 'ping'});
    });
  }

  void _stopHeartbeat() {
    _pingTimer?.cancel();
    _pingTimer = null;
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
        if (j is Json) onControl(j);
      } catch (e) {
        debugPrint('Mensaje de control inválido: $e');
      }
    };
    channel.onDataChannelState = (s) {
      if (s == RTCDataChannelState.RTCDataChannelOpen) {
        unawaited(_sendInfo());
        if (connected) _startHeartbeat();
      }
      if (s == RTCDataChannelState.RTCDataChannelClosed) {
        unawaited(close(reason: 'channel_closed'));
      }
    };
    if (channel.state == RTCDataChannelState.RTCDataChannelOpen) {
      unawaited(_sendInfo());
      if (connected) _startHeartbeat();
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
      for (final m in _share!.monitors) {'id': m.id, 'name': m.name},
    ],
    'monitor': _monitor,
    // Reposo y corte van por dispositivo: con ID y clave no se sabe cuál es.
    if (viewerKey != null) 'leave': true,
    'login': service.settings.login != null,
  });

  /// El celular sale: `rest` la deja en reposo y `lock` exige usuario y
  /// contraseña para volver. Confirma recién cuando quedó guardado.
  Future<void> _onLeave(Object? mode) async {
    final key = viewerKey;
    if (leaving || key == null) return;
    leaving = true;
    _input?.releaseAll();
    var ok = true;
    try {
      if (mode == 'lock' && service.settings.login != null) {
        service.endRest(key);
        service.clearGrace(key);
        await service.settings.lockDevice(key);
      } else if (mode == 'rest') {
        service.rest(this);
      } else {
        ok = false;
      }
    } catch (e) {
      debugPrint('No se pudo cortar la sesión: $e');
      ok = false;
    }
    _send({'t': 'left', 'ok': ok});
    if (!ok) {
      leaving = false;
      return;
    }
    // Cierra el celular al recibir la confirmación; si no llega, cierra este.
    if (!_closed.isCompleted) {
      _leaveTimer = Timer(const Duration(seconds: 2), close);
    }
  }

  @visibleForTesting
  void onControl(Json m) {
    if (_peerSupportsPing) {
      _lastPongWatch
        ..reset()
        ..start();
    }
    if (leaving) return;
    switch (m['t']) {
      case 'ping':
        _peerSupportsPing = true;
        _lastPongWatch
          ..reset()
          ..start();
        _send({'t': 'pong', if (m['id'] != null) 'id': m['id']});
      case 'pong':
        _peerSupportsPing = true;
        _lastPongWatch
          ..reset()
          ..start();
      case 'bye' when m['reason'] == 'drop':
        unawaited(close(reason: 'drop'));
      case 'leave':
        unawaited(_onLeave(m['mode']));
      case 'monitor':
        unawaited(_switchMonitor(m['id']));
      case 'quality':
        _quality = VideoQuality.fromCode(m['mode']);
        unawaited(_tuneQuality());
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
    final share = _share;
    if (share == null || id == _monitor) return;
    if (!share.monitors.any((m) => m.id == id)) return;
    try {
      final next = await share.start(id as String);
      if (_closed.isCompleted) return await share.stop(next);
      final old = _stream;
      await _sender?.replaceTrack(next.getVideoTracks().first);
      _stream = next;
      _monitor = id;
      service.injector?.selectMonitor(id);
      if (old != null) await share.stop(old);
    } catch (e) {
      debugPrint('No se pudo cambiar de pantalla: $e');
    }
    await _sendInfo();
  }

  Future<void>? _closing;

  /// Termina cuando todo quedó cerrado, también si otro ya la estaba cerrando.
  Future<void> close({bool manual = false, String reason = 'drop'}) {
    if (manual) manualDisconnect = true;
    if (_closed.isCompleted) return _closing ?? Future.value();
    _closeReason = manual ? 'manual' : reason;
    if (manual && _channel?.state == RTCDataChannelState.RTCDataChannelOpen) {
      _send({'t': 'bye', 'reason': 'manual'});
    }
    final done = _closing = _close();
    service.trackClosing(done);
    return done;
  }

  Future<void> _close() async {
    _closed.complete();
    final hadConnected = connected || wasConnected;
    connected = false;
    _leaveTimer?.cancel();
    _timeout?.cancel();
    _dropTimer?.cancel();
    _stopHeartbeat();
    _input?.releaseAll();
    if (hadConnected) {
      final finalReason = manualDisconnect ? 'manual' : _closeReason;
      service.recordDisconnect(viewerName, finalReason);
      final key = viewerKey;
      if (key != null &&
          !manualDisconnect &&
          !leaving &&
          stillAllowed &&
          _graceReasons.contains(_closeReason)) {
        service.grantGrace(key);
      }
    }
    service.onSessionClosed(this);
    signaling.end(sid);
    try {
      final stream = _stream;
      if (stream != null) await _share?.stop(stream);
      await _channel?.close();
      await _pc?.close();
      await _pc?.dispose();
    } catch (e) {
      debugPrint('Al cerrar la sesión: $e');
    } finally {
      await _share?.close();
    }
  }
}
