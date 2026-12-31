import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:remoto_protocol/pairing.dart';
import 'package:remoto_protocol/remoto_protocol.dart';

import '../core/audio_check.dart';
import '../core/settings.dart';
import '../core/signaling.dart';
import 'host_session.dart';
import 'input/injector.dart';

enum HostStatus { off, connecting, online, noServer, replaced }

class PendingRequest {
  PendingRequest(this.name, this._answer, {this.pairingCode});
  final String name;

  /// Número que debe mostrar el celular, si pide emparejarse.
  final String? pairingCode;
  final Completer<bool> _answer;
  void answer(bool allow) {
    if (!_answer.isCompleted) _answer.complete(allow);
  }
}

/// Mantiene este equipo disponible y atiende una conexión a la vez.
class HostService extends ChangeNotifier {
  /// [injector] reemplaza al del sistema, para no depender del escritorio.
  HostService(this.settings, {bool Function()? audioReady, Injector? injector})
    : audioReady = audioReady ?? (() => audioAvailable),
      _injector = injector,
      _injectorReady = injector != null {
    settings.addListener(_onSettings);
    _onSettings();
  }

  final Settings settings;
  final bool Function() audioReady;

  /// iOS no permite que una app controle ni capture el resto del sistema sin
  /// una extensión aparte; en la web pasa lo mismo.
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform != TargetPlatform.iOS;

  Injector? _injector;
  bool _injectorReady;
  Injector? get injector {
    if (!_injectorReady) {
      _injectorReady = true;
      _injector = supported ? Injector.create(settings) : null;
    }
    return _injector;
  }

  HostStatus status = HostStatus.off;
  PendingRequest? pending;

  /// QR en pantalla, si hay uno.
  PairingInvite? invite;

  HostSession? _active;
  String? get connectedTo => _active?.viewerName;

  Signaling? _signaling;
  final _sessions = <String, HostSession>{};
  String? _runningWith;
  int _run = 0;
  Future<Uint8List>? _key;
  String? _keyFor;

  /// Llave derivada de la clave de acceso; se calcula una vez por clave.
  Future<Uint8List> sessionKey() {
    if (_keyFor != settings.accessKey) {
      _keyFor = settings.accessKey;
      _key = compute(deriveSessionKey, (settings.accessKey, settings.deviceId));
    }
    return _key!;
  }

  void _onSettings() {
    _dropUnauthorized();
    final wanted = supported && settings.hosting ? settings.serverUrl : null;
    if (wanted == _runningWith) return;
    _runningWith = wanted;
    _run++;
    _signaling?.close();
    _endAll();
    if (wanted == null) {
      _setStatus(HostStatus.off);
    } else if (wanted.isEmpty) {
      _setStatus(HostStatus.noServer);
    } else {
      unawaited(_loop(_run, wanted));
    }
  }

  /// Corta en el acto a quien se revocó o entró con un acceso ya desactivado.
  void _dropUnauthorized() {
    for (final s in _sessions.values.toList()) {
      if (s.verified && !s.stillAllowed) unawaited(s.close());
    }
  }

  /// Muestra un QR nuevo; el anterior deja de servir.
  PairingInvite newInvite() {
    invite?.cancel();
    final i = invite = PairingInvite();
    notifyListeners();
    return i;
  }

  void cancelInvite() {
    invite?.cancel();
    invite = null;
  }

  String pairingCode(PairingInvite i) => PairingCode(
    server: settings.serverUrl,
    deviceId: settings.deviceId,
    hostKey: settings.signer.publicKey,
    secret: i.secret,
  ).encode();

  void _setStatus(HostStatus s) {
    status = s;
    notifyListeners();
  }

  Future<void> _loop(int run, String url) async {
    var failures = 0;
    while (run == _run) {
      _setStatus(HostStatus.connecting);
      try {
        final s = await Signaling.connect(url);
        if (run != _run) return s.close();
        _signaling = s;
        s.send({'t': 'host', 'secret': settings.deviceSecret});
        await for (final m in s.messages) {
          if (m['t'] == 'registered') {
            failures = 0;
            _setStatus(HostStatus.online);
          } else {
            _onMessage(s, m);
          }
        }
        if (run != _run) return;
        // Las sesiones ya conectadas siguen: no dependen del servidor.
        for (final h in _sessions.values.toList()) {
          if (!h.connected) unawaited(h.close());
        }
        if (s.closeCode == 4001) {
          _setStatus(HostStatus.replaced);
          return;
        }
      } catch (e) {
        debugPrint('Servidor no disponible: $e');
      }
      if (run != _run) return;
      _setStatus(HostStatus.connecting);
      final wait = min(30, 1 << min(failures++, 5));
      await Future<void>.delayed(Duration(seconds: wait));
    }
  }

  void _onMessage(Signaling s, Json m) {
    final sid = m['sid'];
    if (sid is! String) return;
    switch (m['t']) {
      case 'peer':
        final session = HostSession(service: this, signaling: s, sid: sid);
        _sessions[sid] = session;
        session.start();
      case 'signal' when m['data'] is Json:
        unawaited(_sessions[sid]?.onSignal(m['data'] as Json));
      case 'end':
        final session = _sessions[sid];
        // Conectados, manda el estado del enlace directo y no el servidor.
        if (session != null && !session.connected) unawaited(session.close());
    }
  }

  /// Autoriza una sesión cuya identidad ya se comprobó.
  Future<bool> authorize(HostSession session) async {
    if (pending != null) return false;
    final active = _active;
    if (active != null) {
      // Quien vuelve tras un corte reemplaza su propia sesión anterior.
      if (active.connected && !session.sameDevice(active)) return false;
      await active.close();
    }
    return settings.unattended || await ask(session);
  }

  /// Pregunta en pantalla. Emparejar siempre pasa por aquí.
  Future<bool> ask(HostSession session, {String? pairingCode}) async {
    if (pending != null) return false;
    final answer = Completer<bool>();
    final request = pending = PendingRequest(
      session.viewerName,
      answer,
      pairingCode: pairingCode,
    );
    notifyListeners();
    final allowed = await Future.any([
      answer.future,
      session.closed.then((_) => false),
      Future<bool>.delayed(const Duration(seconds: 60), () => false),
    ]);
    if (identical(pending, request)) pending = null;
    notifyListeners();
    return allowed;
  }

  bool activate(HostSession session) {
    if (_active != null) return false;
    _active = session;
    notifyListeners();
    return true;
  }

  void onSessionClosed(HostSession session) {
    _sessions.remove(session.sid);
    if (identical(_active, session)) _active = null;
    notifyListeners();
  }

  void retry() {
    _runningWith = null;
    _onSettings();
  }

  void disconnectViewer() => unawaited(_active?.close());

  void _endAll() {
    for (final s in _sessions.values.toList()) {
      unawaited(s.close());
    }
  }

  Future<void>? _shuttingDown;

  /// Cierra sesiones activas o en curso, el enlace con el servidor y el
  /// inyector antes de terminar la app.
  Future<void> shutdown() => _shuttingDown ??= _shutdown();

  Future<void> _shutdown() async {
    settings.removeListener(_onSettings);
    _run++;
    invite?.cancel();
    invite = null;
    pending?.answer(false);
    _signaling?.close();
    _signaling = null;
    final sessions = _sessions.values.toList();
    await Future.wait([for (final s in sessions) s.close()]);
    await _injector?.close();
  }

  @override
  void dispose() {
    settings.removeListener(_onSettings);
    _run++;
    invite?.cancel();
    invite = null;
    pending?.answer(false);
    _signaling?.close();
    _signaling = null;
    _endAll();
    _injector?.dispose();
    super.dispose();
  }
}
