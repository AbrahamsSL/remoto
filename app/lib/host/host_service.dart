import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:remoto_protocol/pairing.dart';
import 'package:remoto_protocol/remoto_protocol.dart';

import '../core/audio_check.dart';
import '../core/settings.dart';
import '../core/signaling.dart';
import 'host_awake.dart';
import 'host_session.dart';
import 'input/injector.dart';

enum HostStatus { off, connecting, online, noServer, replaced, rejected }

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
  HostService(
    this.settings, {
    bool Function()? audioReady,
    Injector? injector,
    HostAwake? awake,
  }) : audioReady = audioReady ?? (() => audioAvailable),
       _injector = injector,
       _injectorReady = injector != null,
       _awake = awake ?? createHostAwake() {
    _loginFailures.addAll(settings.readLoginFailures());
    settings.addListener(_onSettings);
    _onSettings();
  }

  final Settings settings;
  final bool Function() audioReady;
  final HostAwake _awake;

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
  Completer<void>? _retryWake;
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
    _wakePendingRetry();
    _signaling?.close();
    _endAll();
    if (wanted == null) {
      _resting.clear();
      _grace.clear();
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
      // La que se está yendo cierra sola, después de confirmarle al celular.
      if (s.verified && !s.leaving && !s.stillAllowed) {
        unawaited(s.close(manual: true, reason: 'revoked'));
      }
    }
    _resting.removeWhere((key, _) => !settings.isPaired(key));
    _grace.removeWhere(
      (key, _) => !settings.isPaired(key) || settings.isLocked(key),
    );
  }

  /// Cuánto dura una sesión en reposo.
  static const restFor = Duration(hours: 8);

  /// Gracia para reconectar sin pedir aceptación tras un corte involuntario.
  static const graceFor = Duration(minutes: 2);

  final _resting = <String, ({String name, DateTime until})>{};
  final _grace = <String, DateTime>{};
  final _disconnectLog = <({DateTime at, String viewer, String reason})>[];

  /// Últimas desconexiones registradas localmente para diagnóstico.
  List<({DateTime at, String viewer, String reason})> get disconnectLog =>
      List.unmodifiable(_disconnectLog);

  void recordDisconnect(String viewer, String reason) {
    _disconnectLog.add((at: now(), viewer: viewer, reason: reason));
    if (_disconnectLog.length > 30) _disconnectLog.removeAt(0);
    notifyListeners();
  }

  void clearDisconnectLog() {
    if (_disconnectLog.isEmpty) return;
    _disconnectLog.clear();
    notifyListeners();
  }

  /// Reintenta de inmediato si estaba esperando backoff tras un fallo de red o
  /// suspensión, sin interrumpir conexiones ya establecidas.
  void wakeUp() => _wakePendingRetry();

  void _wakePendingRetry() {
    final wake = _retryWake;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  /// Reemplaza al reloj en las pruebas.
  @visibleForTesting
  DateTime Function() now = DateTime.now;

  /// Sesiones en reposo: su celular vuelve sin que nadie acepte aquí, las veces
  /// que haga falta: la red puede cortarse justo al volver. Solo viven en
  /// memoria; al salir de Remoto se olvidan.
  List<({String key, String name, DateTime until})> get resting {
    final now = this.now();
    return [
      for (final MapEntry(:key, :value) in _resting.entries)
        if (value.until.isAfter(now))
          (key: key, name: value.name, until: value.until),
    ];
  }

  void rest(HostSession session) {
    _resting[session.viewerKey!] = (
      name: session.viewerName,
      until: now().add(restFor),
    );
    notifyListeners();
  }

  void endRest(String key) {
    final removedRest = _resting.remove(key) != null;
    final removedGrace = _grace.remove(key) != null;
    if (removedRest || removedGrace) notifyListeners();
  }

  bool _isResting(HostSession s) => resting.any((r) => r.key == s.viewerKey);

  void grantGrace(String key) {
    _grace[key] = now().add(graceFor);
  }

  void clearGrace(String key) {
    _grace.remove(key);
  }

  bool _inGrace(HostSession s) {
    final key = s.viewerKey;
    if (key == null) return false;
    final until = _grace[key];
    return until != null && until.isAfter(now());
  }

  /// Si alguien tendrá que aceptar aquí a [session].
  bool willAsk(HostSession session) =>
      !settings.unattended &&
      !session.loggedIn &&
      !_isResting(session) &&
      !_inGrace(session);

  final _loginFailures = <String, ({int count, DateTime until})>{};

  /// Demasiadas contraseñas equivocadas seguidas desde ese dispositivo.
  bool loginBlocked(String key) =>
      _loginFailures[key]?.until.isAfter(now()) ?? false;

  /// Se anota como error antes de comprobar la respuesta, y se borra si estaba
  /// bien: así no sirve abrir varias conexiones para probar más a la vez.
  void countLoginTry(String key) {
    final count = (_loginFailures[key]?.count ?? 0) + 1;
    // Desde el quinto error: 1, 2, 4… minutos, hasta una hora.
    final wait = count < 5 ? 0 : min(60, 1 << min(count - 5, 6));
    _loginFailures[key] = (
      count: count,
      until: now().add(Duration(minutes: wait)),
    );
    unawaited(settings.writeLoginFailures(_loginFailures));
  }

  void clearLoginTries(String key) {
    if (_loginFailures.remove(key) != null) {
      unawaited(settings.writeLoginFailures(_loginFailures));
    }
  }

  final _closing = <Future<void>>{};

  /// Para que [shutdown] espere también las sesiones que ya se cerraban.
  void trackClosing(Future<void> done) {
    _closing.add(done);
    done.whenComplete(() => _closing.remove(done)).ignore();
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
        final nonce = s.serverNonce;
        if (nonce != null) {
          final sig = await settings.signer.sign(
            hostRegisterTranscript(settings.deviceId, nonce),
          );
          if (run != _run) return s.close();
          s.send({
            't': 'host',
            'id': settings.deviceId,
            'pub': settings.signer.publicKey,
            'sig': sig,
          });
        } else {
          s.send({'t': 'host', 'secret': settings.deviceSecret});
        }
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
        if (s.closeCode == 4002) {
          _setStatus(HostStatus.rejected);
          return;
        }
      } catch (e) {
        debugPrint('Servidor no disponible: $e');
      }
      if (run != _run) return;
      _setStatus(HostStatus.connecting);
      final wait = min(30, 1 << min(failures++, 5));
      final wake = _retryWake = Completer<void>();
      final timer = Timer(Duration(seconds: wait), () {
        if (!wake.isCompleted) wake.complete();
      });
      await wake.future;
      timer.cancel();
      if (identical(_retryWake, wake)) _retryWake = null;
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
      // Para ID y clave (sin viewerKey), solo se permite reemplazar si la
      // sesión saliente ya está cayendo y ambas son de ID y clave.
      final bothLegacy = active.viewerKey == null && session.viewerKey == null;
      if (active.connected &&
          !session.sameDevice(active) &&
          !(active.dropping && bothLegacy)) {
        return false;
      }
      await active.close(reason: 'replaced');
    }
    return !willAsk(session) || await ask(session);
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
    _awake.acquire();
    notifyListeners();
    return true;
  }

  void onSessionClosed(HostSession session) {
    _sessions.remove(session.sid);
    if (identical(_active, session)) {
      _active = null;
      _awake.release();
    }
    notifyListeners();
  }

  void retry() {
    _runningWith = null;
    _onSettings();
  }

  /// Lo saca quien está en este equipo: tampoco debe volver sin que acepten.
  void disconnectViewer() {
    final active = _active;
    if (active == null) return;
    final key = active.viewerKey ?? '';
    endRest(key);
    clearGrace(key);
    unawaited(active.close(manual: true, reason: 'manual'));
  }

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
    _wakePendingRetry();
    invite?.cancel();
    invite = null;
    pending?.answer(false);
    _signaling?.close();
    _signaling = null;
    _endAll();
    // Un fallo al cerrar una no debe impedir esperar el resto.
    await Future.wait([for (final c in _closing) c.catchError((_) {})]);
    _awake.release();
    await _injector?.close();
  }

  @override
  void dispose() {
    settings.removeListener(_onSettings);
    _run++;
    _wakePendingRetry();
    invite?.cancel();
    invite = null;
    pending?.answer(false);
    _signaling?.close();
    _signaling = null;
    _endAll();
    _awake.release();
    _injector?.dispose();
    super.dispose();
  }
}
