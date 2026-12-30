import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:remoto_protocol/remoto_protocol.dart';

import '../core/settings.dart';
import '../core/signaling.dart';
import 'host_session.dart';
import 'input/injector.dart';

enum HostStatus { off, connecting, online, noServer, replaced }

class PendingRequest {
  PendingRequest(this.name, this._answer);
  final String name;
  final Completer<bool> _answer;
  void answer(bool allow) {
    if (!_answer.isCompleted) _answer.complete(allow);
  }
}

/// Mantiene este equipo disponible y atiende una conexión a la vez.
class HostService extends ChangeNotifier {
  HostService(this.settings) {
    settings.addListener(_onSettings);
    _onSettings();
  }

  final Settings settings;

  /// iOS no permite que una app controle ni capture el resto del sistema sin
  /// una extensión aparte; en la web pasa lo mismo.
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform != TargetPlatform.iOS;

  final Injector? injector = supported ? Injector.create() : null;

  HostStatus status = HostStatus.off;
  PendingRequest? pending;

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

  /// Autoriza una sesión cuya clave ya se comprobó.
  Future<bool> authorize(HostSession session, String name) async {
    if (pending != null) return false;
    final active = _active;
    if (active != null) {
      if (active.connected) return false;
      await active.close();
    }
    if (settings.unattended) return true;
    final answer = Completer<bool>();
    final request = pending = PendingRequest(name, answer);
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

  @override
  void dispose() {
    settings.removeListener(_onSettings);
    _run++;
    _signaling?.close();
    _endAll();
    injector?.dispose();
    super.dispose();
  }
}
