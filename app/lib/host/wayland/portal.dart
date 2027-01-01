import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:remoto_protocol/remoto_protocol.dart';

enum PortalError {
  /// El escritorio no ofrece control remoto por portal.
  missing,

  /// El usuario dijo que no, o no contestó a tiempo.
  denied,

  failed,
}

class PortalException implements Exception {
  const PortalException(this.error, [this.detail = '']);
  final PortalError error;
  final String detail;
  @override
  String toString() => 'Portal: ${error.name} $detail';
}

/// Permiso guardado para no volver a preguntar. Sirve una vez: cada sesión
/// entrega el siguiente.
abstract interface class PortalTokenStore {
  Future<String?> read();

  /// `null` lo borra.
  Future<void> write(String? token);
}

/// Una pantalla compartida.
class PortalStream {
  const PortalStream(this.node, this.size);

  /// Nodo de PipeWire que entrega el video.
  final int node;

  /// Tamaño lógico: ya descuenta la escala. Es la unidad en que el portal
  /// recibe la posición del mouse.
  final Size size;
}

/// Sesión de control remoto de xdg-desktop-portal, con pantalla, mouse y
/// teclado en un solo permiso.
class PortalSession {
  PortalSession._(this._bus, [this._grace = Duration.zero]);

  static const _name = 'org.freedesktop.portal.Desktop';
  static const _remote = 'org.freedesktop.portal.RemoteDesktop';
  static const _screen = 'org.freedesktop.portal.ScreenCast';
  static const _base = '/org/freedesktop/portal/desktop';

  static const _keyboard = 1, _pointer = 2;

  final DBusClient _bus;

  /// Cuánto esperar al portal si se cancela con un permiso guardado en uso.
  final Duration _grace;

  /// El permiso guardado ya se entregó y falta recibir el siguiente. Cortar
  /// ahora lo perdería, y el escritorio volvería a preguntar en pantalla.
  bool _restoring = false;
  bool _closeLater = false;

  /// Turnos para usar el permiso guardado: quien se reconecta de inmediato
  /// debe leer el nuevo y no el que se acaba de gastar.
  static final _turns = Expando<Future<void>>();
  late final _portal = DBusRemoteObject(
    _bus,
    name: _name,
    path: DBusObjectPath(_base),
  );
  DBusObjectPath? _session;
  StreamSubscription<DBusSignal>? _closedSignal;

  final _closed = Completer<void>();

  /// Termina cuando se cierra, aquí o desde el escritorio.
  Future<void> get closed => _closed.future;
  bool get isClosed => _closed.isCompleted;

  List<PortalStream> streams = const [];
  bool canPoint = false, canType = false;

  /// `true` si este escritorio permite controlarlo por portal.
  static Future<bool> available(DBusClient bus) async {
    final s = PortalSession._(bus);
    return await s._version(_remote) > 0 && await s._version(_screen) > 0;
  }

  /// Pide permiso, salvo que el guardado en [tokens] siga vigente. Devuelve la
  /// sesión de inmediato para poder cancelarla con [close] mientras se espera;
  /// está lista cuando termina [ready].
  static PortalSession start(
    DBusClient bus,
    PortalTokenStore tokens, {
    Duration timeout = const Duration(seconds: 60),
    Duration grace = const Duration(seconds: 5),
  }) {
    final s = PortalSession._(bus, grace);
    s.ready = s._start(tokens, timeout).onError<Object>((e, st) async {
      await s.close();
      if (s._closeLater) await s._closeRemote(s._session!);
      Error.throwWithStackTrace(
        e is PortalException ? e : PortalException(PortalError.failed, '$e'),
        st,
      );
    });
    // Quien cierra sin esperar no debe provocar un error suelto.
    s.ready.ignore();
    return s;
  }

  late final Future<void> ready;

  Future<int> _version(String interface) async {
    try {
      return (await _portal.getProperty(interface, 'version')).asUint32();
    } on Exception {
      return 0;
    }
  }

  Future<void> _start(PortalTokenStore tokens, Duration timeout) async {
    final version = await _version(_remote);
    if (version == 0 || await _version(_screen) == 0) {
      throw const PortalException(PortalError.missing);
    }

    final created = await _ask(
      _remote,
      'CreateSession',
      [],
      options: {'session_handle_token': DBusString('remoto${randomHex(8)}')},
      timeout: timeout,
    );
    // El portal lo entrega como texto y no como ruta.
    final session = DBusObjectPath(created['session_handle']!.asString());
    _session = session;
    if (isClosed) {
      await _closeRemote(session);
      throw const PortalException(PortalError.denied, 'cancelado');
    }
    _closedSignal = DBusSignalStream(
      _bus,
      sender: _name,
      interface: 'org.freedesktop.portal.Session',
      name: 'Closed',
      path: session,
    ).listen((_) => unawaited(close()));

    final canPersist = version >= 2;
    final result = canPersist
        ? await _restore(session, tokens, timeout)
        : await _askPermission(session, false, null, timeout);
    if (isClosed) throw const PortalException(PortalError.denied, 'cancelado');

    final devices = result['devices']?.asUint32() ?? 0;
    canPoint = devices & _pointer != 0;
    canType = devices & _keyboard != 0;
    streams = [
      for (final s in result['streams']?.asArray() ?? const <DBusValue>[])
        ?_stream(s.asStruct()),
    ];
    if (streams.isEmpty) {
      throw const PortalException(PortalError.denied, 'sin pantallas');
    }
  }

  /// Pide permiso con el guardado, si hay, y guarda el siguiente aunque
  /// entretanto se haya cancelado.
  Future<Map<String, DBusValue>> _restore(
    DBusObjectPath session,
    PortalTokenStore tokens,
    Duration timeout,
  ) async {
    final before = _turns[tokens] ?? Future<void>.value();
    final done = Completer<void>();
    _turns[tokens] = done.future;
    try {
      await Future.any([before, closed]);
      final token = await tokens.read();
      if (isClosed) {
        throw const PortalException(PortalError.denied, 'cancelado');
      }
      _restoring = token != null;
      try {
        final result = await _askPermission(session, true, token, timeout);
        await tokens.write(result['restore_token']?.asString());
        return result;
      } catch (e) {
        // Solo borra el permiso si el usuario/portal lo rechazó explícitamente
        // o si se canceló tras agotarse la gracia (salió el diálogo). Ante
        // errores transitorios o sin respuesta, conservarlo evita reautorizar.
        if (token != null && _shouldClearToken(e)) await tokens.write(null);
        rethrow;
      }
    } finally {
      _restoring = false;
      done.complete(before);
    }
  }

  static bool _shouldClearToken(Object e) =>
      e is PortalException &&
      e.error == PortalError.denied &&
      e.detail != 'sin respuesta';

  Future<Map<String, DBusValue>> _askPermission(
    DBusObjectPath session,
    bool canPersist,
    String? token,
    Duration timeout,
  ) async {
    await _ask(
      _remote,
      'SelectDevices',
      [session],
      options: {
        'types': const DBusUint32(_keyboard | _pointer),
        // Vigente hasta que el usuario lo revoque.
        if (canPersist) 'persist_mode': const DBusUint32(2),
        if (token != null) 'restore_token': DBusString(token),
      },
      timeout: timeout,
    );
    await _ask(
      _screen,
      'SelectSources',
      [session],
      options: {
        'types': const DBusUint32(1), // pantallas completas
        'multiple': const DBusBoolean(true),
        if (await _embedsCursor()) 'cursor_mode': const DBusUint32(2),
      },
      timeout: timeout,
    );
    return _ask(_remote, 'Start', [
      session,
      const DBusString(''),
    ], timeout: timeout);
  }

  static PortalStream? _stream(List<DBusValue> s) {
    final size = s[1].asStringVariantDict()['size']?.asStruct();
    if (size == null) return null;
    return PortalStream(
      s[0].asUint32(),
      Size(size[0].asInt32().toDouble(), size[1].asInt32().toDouble()),
    );
  }

  Future<bool> _embedsCursor() async {
    try {
      final modes = await _portal.getProperty(_screen, 'AvailableCursorModes');
      return modes.asUint32() & 2 != 0;
    } on Exception {
      return false;
    }
  }

  /// Momento de abandonar una pregunta. Con un permiso guardado el portal
  /// contesta solo, salvo que ya no sirva y haya mostrado el aviso.
  late final Future<void> _abandoned = closed.then(
    (_) => _restoring ? Future<void>.delayed(_grace) : null,
  );

  /// Llama a un método que contesta con una señal en un objeto aparte.
  Future<Map<String, DBusValue>> _ask(
    String interface,
    String method,
    List<DBusValue> args, {
    Map<String, DBusValue> options = const {},
    required Duration timeout,
  }) async {
    if (_bus.uniqueName.isEmpty) await _bus.ping();
    final token = 'remoto${randomHex(8)}';
    final sender = _bus.uniqueName.substring(1).replaceAll('.', '_');
    final path = DBusObjectPath('$_base/request/$sender/$token');
    // Escuchar antes de llamar: la respuesta puede llegar primero.
    final response = Completer<DBusSignal>();
    final signals =
        DBusSignalStream(
          _bus,
          sender: _name,
          interface: 'org.freedesktop.portal.Request',
          name: 'Response',
          path: path,
        ).listen((s) {
          if (!response.isCompleted) response.complete(s);
        });
    try {
      await _portal.callMethod(interface, method, [
        ...args,
        DBusDict.stringVariant({'handle_token': DBusString(token), ...options}),
      ], replySignature: DBusSignature('o'));
      final signal = await Future.any([
        response.future,
        _abandoned.then<DBusSignal>(
          (_) => throw const PortalException(PortalError.denied, 'cancelado'),
        ),
      ]).timeout(timeout);
      final code = signal.values[0].asUint32();
      if (code != 0) {
        throw PortalException(
          code == 1 ? PortalError.denied : PortalError.failed,
          '$method: $code',
        );
      }
      return signal.values[1].asStringVariantDict();
    } on TimeoutException {
      throw const PortalException(PortalError.denied, 'sin respuesta');
    } finally {
      await signals.cancel();
      if (!response.isCompleted) await _closeRemote(path, request: true);
    }
  }

  /// Conexión a PipeWire limitada a las pantallas autorizadas.
  Future<ResourceHandle> openPipeWire() async {
    final r = await _portal.callMethod(_screen, 'OpenPipeWireRemote', [
      _session!,
      DBusDict.stringVariant({}),
    ], replySignature: DBusSignature('h'));
    return r.values.single.asUnixFd();
  }

  // Los avisos de mouse y teclado salen en orden por la misma conexión, así
  // que no hace falta esperar cada uno.
  void _notify(String method, List<DBusValue> args) {
    final session = _session;
    if (isClosed || session == null) return;
    _portal
        .callMethod(_remote, method, [
          session,
          DBusDict.stringVariant({}),
          ...args,
        ])
        .then<void>(
          (_) {},
          onError: (Object e) => debugPrint('Portal, $method: $e'),
        );
  }

  /// [position] va de 0 a 1 dentro de [stream].
  void move(PortalStream stream, Offset position) {
    if (!canPoint) return;
    _notify('NotifyPointerMotionAbsolute', [
      DBusUint32(stream.node),
      DBusDouble(position.dx * (stream.size.width - 1)),
      DBusDouble(position.dy * (stream.size.height - 1)),
    ]);
  }

  /// [button] es un código evdev.
  void button(int button, bool down) {
    if (!canPoint) return;
    _notify('NotifyPointerButton', [
      DBusInt32(button),
      DBusUint32(down ? 1 : 0),
    ]);
  }

  /// Positivo es hacia abajo o a la derecha.
  void wheel(int steps, {required bool horizontal}) {
    if (!canPoint) return;
    _notify('NotifyPointerAxisDiscrete', [
      DBusUint32(horizontal ? 1 : 0),
      DBusInt32(steps),
    ]);
  }

  /// [code] es un código evdev.
  void keycode(int code, bool down) {
    if (!canType) return;
    _notify('NotifyKeyboardKeycode', [
      DBusInt32(code),
      DBusUint32(down ? 1 : 0),
    ]);
  }

  void keysym(int keysym, bool down) {
    if (!canType) return;
    _notify('NotifyKeyboardKeysym', [
      DBusInt32(keysym),
      DBusUint32(down ? 1 : 0),
    ]);
  }

  /// Cierra la sesión. Si el aviso de permiso sigue en pantalla, [_ask] lo
  /// retira.
  Future<void> close() async {
    if (isClosed) return;
    _closed.complete();
    await _closedSignal?.cancel();
    final session = _session;
    if (session == null) return;
    // Con un permiso en uso la cierra [start], al recibir el siguiente.
    if (_restoring) {
      _closeLater = true;
    } else {
      await _closeRemote(session);
    }
  }

  Future<void> _closeRemote(DBusObjectPath path, {bool request = false}) async {
    try {
      await DBusRemoteObject(_bus, name: _name, path: path).callMethod(
        'org.freedesktop.portal.${request ? 'Request' : 'Session'}',
        'Close',
        [],
      );
    } on Exception {
      // Ya no existía.
    }
  }
}
