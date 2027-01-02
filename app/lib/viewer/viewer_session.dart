import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:remoto_protocol/pairing.dart';
import 'package:remoto_protocol/remoto_protocol.dart';

import '../core/audio_check.dart';
import '../core/settings.dart';
import '../core/signaling.dart';
import '../core/video_quality.dart';

enum ViewerPhase { connecting, waiting, login, connected, ended }

/// Cómo se deja una sesión al salir.
enum LeaveMode {
  /// Se vuelve sin contraseña y sin que nadie acepte allá.
  rest,

  /// Para volver hay que dar usuario y contraseña.
  lock,
}

class RemoteInfo {
  RemoteInfo(Json j)
    : name = '${j['name']}',
      os = '${j['os']}',
      problem = j['problem'] as String?,
      monitor = '${j['monitor']}',
      canLeave = j['leave'] == true,
      hasLogin = j['login'] == true,
      monitors = [
        for (final m in j['monitors'] as List)
          (id: '${(m as Map)['id']}', name: '${m['name']}'),
      ];

  final String name, os, monitor;

  /// Si el otro equipo sabe dejar la sesión en reposo o cortarla.
  final bool canLeave;

  /// Si allá hay un usuario y contraseña creados.
  final bool hasLogin;

  /// Por qué solo se puede mirar, si es el caso.
  final String? problem;
  final List<({String id, String name})> monitors;
}

/// Una conexión desde este equipo hacia otro.
class ViewerSession extends ChangeNotifier {
  ViewerSession({
    required this.serverUrl,
    required this.device,
    required this.signer,
    required this.myName,
    VideoQuality initialQuality = VideoQuality.auto,
  }) : _quality = initialQuality {
    unawaited(_run());
  }

  final String serverUrl, myName;
  final SavedDevice device;
  final DeviceSigner signer;

  String get deviceId => device.id;

  /// Una conexión nueva hacia el mismo equipo.
  ViewerSession again() => ViewerSession(
    serverUrl: serverUrl,
    device: device,
    signer: signer,
    myName: myName,
    initialQuality: _quality,
  );

  final renderer = RTCVideoRenderer();
  ViewerPhase phase = ViewerPhase.connecting;
  String? error;

  VideoQuality _quality;
  VideoQuality get quality => _quality;

  ConnectionStats? stats;
  Timer? _statsTimer;
  int? _lastStatsBytes;
  int? _lastStatsMs;

  /// Si terminó por la red o porque el otro equipo aún no vuelve, y no porque
  /// alguien lo decidiera: tiene sentido volver a intentar.
  bool retryable = false;

  /// Si llegó a conectar.
  bool wasConnected = false;
  RemoteInfo? info;

  /// Se llama al recibir el portapapeles del otro equipo.
  void Function(String text)? onClipboard;

  /// Presente si el equipo está emparejado; si no, se usa la clave.
  ViewerAuth? _auth;

  final _nonce = randomHex(16);
  Uint8List? _key;
  String? _hostNonce, _sid;
  Signaling? _signaling;
  RTCPeerConnection? _pc;
  RTCDataChannel? _channel;
  final _candidates = <RTCIceCandidate>[];
  final _localCandidates = <RTCIceCandidate>[];
  bool _remoteSet = false, _offerSent = false, _disposed = false;
  bool _remoteManualClose = false;
  bool _peerSupportsPing = false;
  Timer? _timeout, _dropTimer, _pingTimer;
  final _lastPongWatch = Stopwatch();

  static const errors = {
    'offline':
        'Ese equipo no está disponible. Revisa el ID y que Remoto esté abierto '
        'y compartiendo allá.',
    'unpaired':
        'Este dispositivo no está autorizado en el otro equipo. Emparéjalo con '
        'el código QR.',
    'invite': 'El código QR venció o ya se usó. Genera uno nuevo.',
    'signature':
        'No se pudo comprobar la identidad de este dispositivo. La conexión se '
        'canceló por seguridad.',
    'key': 'La clave de acceso no es correcta.',
    'login': 'Usuario o contraseña incorrectos.',
    'login_rate':
        'Demasiadas contraseñas equivocadas. Espera unos minutos antes de '
        'volver a intentar.',
    'login_missing':
        'La sesión está cortada y el otro equipo ya no tiene usuario y '
        'contraseña. Créalos allá o empareja de nuevo con el código QR.',
    'denied': 'El otro equipo rechazó la conexión o ya está en uso.',
    'busy': 'El otro equipo tiene demasiados intentos en curso.',
    'rate': 'Demasiados intentos seguidos. Espera un minuto.',
    'capture':
        'El otro equipo no pudo mostrar su pantalla. Revisa allá el permiso de '
        'grabación de pantalla.',
    'portal_denied':
        'En el otro equipo no se autorizó compartir el escritorio, o nadie '
        'respondió a su aviso.',
    'portal_missing':
        'El escritorio del otro equipo no permite controlarlo a distancia. '
        'Revisa allá el aviso en Remoto.',
    'audio':
        'El otro equipo (Linux) no tiene un servicio de audio activo, y sin él '
        'no se puede compartir. Instala allá PipeWire o PulseAudio.',
  };

  Future<void> _run() async {
    try {
      if (!audioAvailable) {
        return _end(
          'Este equipo no tiene un servicio de audio activo y Remoto lo '
          'necesita. Instala PipeWire o PulseAudio.',
        );
      }
      await renderer.initialize();
      final accessKey = device.accessKey;
      if (device.hostKey == null && accessKey != null) {
        _key = await compute(deriveSessionKey, (accessKey, deviceId));
      }
      if (_disposed) return;
      final s = await Signaling.connect(serverUrl);
      if (_disposed) return s.close();
      _signaling = s;
      _timeout = Timer(const Duration(seconds: 30), () {
        _end('El otro equipo no respondió a tiempo.', retry: true);
      });
      s.send({
        't': 'join',
        'id': deviceId,
        if (device.hostKey != null) 'hostKey': device.hostKey,
      });
      await for (final m in s.messages) {
        await _onMessage(m);
      }
      if (phase != ViewerPhase.connected) {
        _end('Se perdió la conexión con el servidor.', retry: true);
      }
    } catch (e) {
      debugPrint('Error al conectar: $e');
      _end(
        _signaling == null
            ? 'No se pudo llegar al servidor $serverUrl.'
            : 'No se pudo establecer la conexión.',
        retry: _signaling == null,
      );
    }
  }

  Future<void> _onMessage(Json m) async {
    if (phase == ViewerPhase.ended) return;
    switch (m['t']) {
      case 'joined':
        _sid = m['sid'] as String;
      case 'error':
        _end(
          errors[m['code']] ?? 'El servidor rechazó la conexión.',
          retry: m['code'] == 'offline' || m['code'] == 'busy',
        );
      case 'end':
        if (phase != ViewerPhase.connected) {
          _end('El otro equipo cerró la conexión.');
        }
      case 'signal' when m['sid'] == _sid && m['data'] is Json:
        await _onSignal(m['data'] as Json);
    }
  }

  Future<void> _onSignal(Json m) async {
    switch (m['k']) {
      case 'hello' when _hostNonce == null && isNonce(m['nonce']):
        _hostNonce = m['nonce'] as String;
        await _offer();
      case 'wait':
        _timeout?.cancel();
        _timeout = Timer(const Duration(seconds: 70), () {
          _end('Nadie aceptó la conexión en el otro equipo.');
        });
        phase = ViewerPhase.waiting;
        notifyListeners();
      case 'login':
        await _onLoginRequest(m);
      case 'fail':
        _end(errors[m['code']] ?? 'El otro equipo no pudo conectarse.');
      case 'answer' when !_remoteSet && _pc != null:
        final sdp = m['sdp'];
        if (sdp is! String || !await _verifyHost(sdp, m)) {
          return _end(
            'No se pudo comprobar la identidad del otro equipo. La conexión se '
            'canceló por seguridad.',
          );
        }
        _timeout?.cancel();
        _timeout = Timer(const Duration(seconds: 25), () {
          _end(
            'Las redes de ambos equipos no permiten una conexión directa. El '
            'servidor necesita TURN configurado.',
          );
        });
        await _pc!.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
        _remoteSet = true;
        for (final c in _candidates) {
          await _pc!.addCandidate(c);
        }
      case 'ice' when m['c'] is Json:
        final c = m['c'] as Json;
        final candidate = RTCIceCandidate(
          c['candidate'] as String?,
          c['sdpMid'] as String?,
          c['sdpMLineIndex'] as int?,
        );
        _remoteSet
            ? await _pc?.addCandidate(candidate)
            : _candidates.add(candidate);
    }
  }

  Json? _loginRequest;

  /// El intento anterior no sirvió.
  bool loginWrong = false;

  Future<void> _onLoginRequest(Json m) async {
    final auth = _auth;
    if (auth == null || _remoteSet) return;
    if (!await auth.verifyLoginRequest(m)) {
      return _end(
        'No se pudo comprobar la identidad del otro equipo. La conexión se '
        'canceló por seguridad.',
      );
    }
    if (phase == ViewerPhase.ended) return;
    _loginRequest = m;
    loginWrong = m['wrong'] == true;
    phase = ViewerPhase.login;
    _timeout?.cancel();
    _timeout = Timer(const Duration(minutes: 3), () {
      _end('Pasó demasiado tiempo sin escribir la contraseña.');
    });
    notifyListeners();
  }

  /// Responde a la petición en curso. La contraseña no sale de este equipo.
  Future<void> submitLogin(String user, String password) async {
    final request = _loginRequest, auth = _auth;
    if (request == null || auth == null || phase != ViewerPhase.login) return;
    _loginRequest = null;
    phase = ViewerPhase.connecting;
    notifyListeners();
    try {
      final key = await compute(deriveLoginKey, (
        user: user,
        password: password,
        deviceId: deviceId,
        salt: request['salt'] as String,
      ));
      final answer = await auth.loginMessage(request, key);
      if (phase == ViewerPhase.ended || _disposed) return;
      _timeout?.cancel();
      _timeout = Timer(const Duration(seconds: 30), () {
        _end('El otro equipo no respondió a tiempo.', retry: true);
      });
      _signaling!.signal(_sid!, {'k': 'login', ...answer});
    } catch (e) {
      debugPrint('Al responder con la contraseña: $e');
      _end('No se pudo establecer la conexión.');
    }
  }

  Completer<bool>? _left;

  /// Pide al otro equipo dejar la sesión en reposo o cortarla. `true` solo si
  /// lo confirmó.
  Future<bool> leave(LeaveMode mode) async {
    if (phase != ViewerPhase.connected) return false;
    final left = _left = Completer<bool>();
    send({'t': 'leave', 'mode': mode.name});
    return left.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => false,
    );
  }

  Future<bool> _verifyHost(String sdp, Json m) async {
    final auth = _auth;
    if (auth == null) return sameMac(_sign(Role.host, sdp), m['mac']);
    final name = m['name'];
    return name is String &&
        await auth.verifyReply(
          m['sig'],
          purpose: Purpose.connect,
          hostName: name,
          sdp: sdp,
        );
  }

  Future<Json> _signOffer(String sdp) async {
    final hostKey = device.hostKey;
    if (hostKey == null) {
      return {
        'sdp': sdp,
        'name': myName,
        'nonce': _nonce,
        'mac': _sign(Role.viewer, '$sdp\n$myName'),
      };
    }
    final auth = _auth = ViewerAuth(
      signer: signer,
      deviceId: deviceId,
      hostKey: hostKey,
      hostNonce: _hostNonce!,
      name: myName,
    );
    return auth.connectMessage(sdp);
  }

  String _sign(Role role, String text) => signSdp(
    key: _key!,
    role: role,
    deviceId: deviceId,
    hostNonce: _hostNonce!,
    viewerNonce: _nonce,
    sdp: text,
  );

  Future<void> _offer() async {
    final signaling = _signaling!, sid = _sid!;
    final pc = _pc = await createPeerConnection({
      'iceServers': signaling.iceServers,
      'sdpSemantics': 'unified-plan',
    });
    pc.onIceCandidate = (c) => _offerSent
        ? signaling.signal(sid, {'k': 'ice', 'c': c.toMap()})
        : _localCandidates.add(c);
    pc.onTrack = (e) {
      if (e.track.kind == 'video' && e.streams.isNotEmpty) {
        renderer.srcObject = e.streams.first;
      }
    };
    pc.onConnectionState = _onConnectionState;
    final channel = _channel = await pc.createDataChannel(
      'control',
      RTCDataChannelInit(),
    );
    channel.onMessage = (m) {
      if (!m.isBinary) _onControl(jsonDecode(m.text) as Json);
    };
    channel.onDataChannelState = (s) {
      if (s == RTCDataChannelState.RTCDataChannelOpen) {
        send({'t': 'quality', 'mode': _quality.code});
        _startHeartbeat();
      }
      if (s == RTCDataChannelState.RTCDataChannelClosed) {
        // Si el otro equipo cerró manualmente ("Desconectar"), no reintentar;
        // si fue un corte de red o cierre inesperado, reintentar si conectó.
        _end(
          'El otro equipo cerró la conexión.',
          retry: !_remoteManualClose && wasConnected,
        );
      }
    };
    await pc.addTransceiver(
      kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
      init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
    );
    final offer = await pc.createOffer();
    await pc.setLocalDescription(offer);
    signaling.signal(sid, {'k': 'offer', ...await _signOffer(offer.sdp!)});
    _offerSent = true;
    for (final c in _localCandidates) {
      signaling.signal(sid, {'k': 'ice', 'c': c.toMap()});
    }
  }

  void _onConnectionState(RTCPeerConnectionState s) {
    _dropTimer?.cancel();
    switch (s) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        _timeout?.cancel();
        if (phase == ViewerPhase.ended) return;
        if (_peerSupportsPing) {
          _lastPongWatch
            ..reset()
            ..start();
        }
        phase = ViewerPhase.connected;
        wasConnected = true;
        _startStats();
        notifyListeners();
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        _dropTimer = Timer(const Duration(seconds: 10), () {
          _end('Se perdió la conexión.', retry: true);
        });
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        _end('Se perdió la conexión.', retry: true);
      default:
    }
  }

  void _onControl(Json m) {
    if (_peerSupportsPing) {
      _lastPongWatch
        ..reset()
        ..start();
    }
    switch (m['t']) {
      case 'ping':
        _peerSupportsPing = true;
        _lastPongWatch
          ..reset()
          ..start();
        send({'t': 'pong', if (m['id'] != null) 'id': m['id']});
      case 'pong':
        _peerSupportsPing = true;
        _lastPongWatch
          ..reset()
          ..start();
      case 'bye' when m['reason'] == 'manual':
        _remoteManualClose = true;
      case 'info':
        info = RemoteInfo(m);
        notifyListeners();
      case 'left':
        _finishLeave(m['ok'] == true);
      case 'clip' when m['s'] is String:
        onClipboard?.call(m['s'] as String);
    }
  }

  void _startHeartbeat() {
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (phase != ViewerPhase.connected || _disposed) return;
      if (_peerSupportsPing &&
          _lastPongWatch.elapsed > const Duration(seconds: 15)) {
        _end('La conexión dejó de responder.', retry: true);
        return;
      }
      send({'t': 'ping'});
    });
  }

  void _finishLeave(bool ok) {
    final left = _left;
    _left = null;
    if (left != null && !left.isCompleted) left.complete(ok);
  }

  void setQuality(VideoQuality next) {
    if (_quality == next) return;
    _quality = next;
    send({'t': 'quality', 'mode': next.code});
    notifyListeners();
  }

  void _startStats() {
    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_pollStats()),
    );
  }

  Future<void> _pollStats() async {
    final pc = _pc;
    if (pc == null || phase != ViewerPhase.connected || _disposed) return;
    try {
      final reports = await pc.getStats();
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final next = parseConnectionStats(
        reports,
        previousBytes: _lastStatsBytes,
        previousTimestampMs: _lastStatsMs,
        nowMs: nowMs,
      );
      _lastStatsBytes = next.bytesReceived;
      _lastStatsMs = nowMs;
      stats = next;
      notifyListeners();
    } catch (_) {
      // Ignorar errores transitorios al cerrar el enlace.
    }
  }

  void send(Json m) {
    final c = _channel;
    if (c?.state != RTCDataChannelState.RTCDataChannelOpen) return;
    c!.send(RTCDataChannelMessage(jsonEncode(m))).ignore();
  }

  Future<bool> sendClipboard() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text == null || text.isEmpty || text.length > 50000) return false;
    send({'t': 'clip', 's': text});
    return true;
  }

  void _end(String message, {bool retry = false}) {
    if (phase == ViewerPhase.ended || _disposed) return;
    if (retry && wasConnected) {
      send({'t': 'bye', 'reason': 'drop'});
    }
    _finishLeave(false);
    phase = ViewerPhase.ended;
    error = message;
    retryable = retry;
    notifyListeners();
    unawaited(_cleanup());
  }

  Future<void> _cleanup() async {
    _timeout?.cancel();
    _dropTimer?.cancel();
    _statsTimer?.cancel();
    _pingTimer?.cancel();
    final sid = _sid;
    if (sid != null) _signaling?.end(sid);
    _signaling?.close();
    final pc = _pc;
    _pc = null;
    try {
      await _channel?.close();
      await pc?.close();
      await pc?.dispose();
    } catch (e) {
      debugPrint('Al cerrar: $e');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(() async {
      if (phase != ViewerPhase.ended) await _cleanup();
      try {
        renderer.srcObject = null;
        await renderer.dispose();
      } catch (_) {
        // Se cerró antes de terminar de iniciar.
      }
    }());
    super.dispose();
  }
}
