import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:remoto/host/wayland/portal.dart';

/// Portal simulado sobre un D-Bus real y privado, con las reglas de
/// xdg-desktop-portal que nos importan.
class FakePortal extends DBusObject {
  FakePortal._(this._dir, this._server, this._bus, this.address)
    : super(DBusObjectPath('/org/freedesktop/portal/desktop'));

  static Future<FakePortal> start({bool published = true}) async {
    final dir = await Directory.systemTemp.createTemp('portal');
    final server = DBusServer();
    final address = await server.listenAddress(
      DBusAddress.unix(path: '${dir.path}/bus'),
    );
    final portal = FakePortal._(dir, server, DBusClient(address), address);
    await portal._bus.registerObject(portal);
    if (published) {
      await portal._bus.requestName('org.freedesktop.portal.Desktop');
    }
    return portal;
  }

  final Directory _dir;
  final DBusServer _server;
  final DBusClient _bus;
  final DBusAddress address;

  DBusClient connect() => DBusClient(address);

  /// Qué contesta el usuario; `null` deja el aviso en pantalla.
  int? answer = 0;
  int version = 2, dialogs = 0, devices = 3;
  bool remember = true;
  String? validToken;
  int _tokens = 0;
  final log = <String>[];

  /// Si está, `Start` espera a que se complete antes de contestar.
  Completer<void>? startGate;
  int starts = 0;
  bool _restored = false;
  final openSessions = <DBusObjectPath>{};
  Map<String, DBusValue> deviceOptions = {}, sourceOptions = {};
  final closedRequests = <DBusObjectPath>[];

  static const _remote = 'org.freedesktop.portal.RemoteDesktop';
  static const _screen = 'org.freedesktop.portal.ScreenCast';

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async =>
      switch ((interface, name)) {
        (_remote, 'version') => DBusGetPropertyResponse(DBusUint32(version)),
        (_screen, 'version') => DBusGetPropertyResponse(const DBusUint32(5)),
        (_screen, 'AvailableCursorModes') => DBusGetPropertyResponse(
          const DBusUint32(7),
        ),
        _ => DBusMethodErrorResponse.unknownProperty(),
      };

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    final args = call.values;
    if (call.name.startsWith('Notify')) {
      if (!openSessions.contains(args[0])) {
        return DBusMethodErrorResponse.failed('sesión cerrada');
      }
      log.add(
        '${call.name.substring(6)} '
        '${args.skip(2).map((a) => a.toNative()).join(' ')}',
      );
      return DBusMethodSuccessResponse();
    }
    if (call.name == 'OpenPipeWireRemote') {
      final f = await File('${_dir.path}/pw').open(mode: FileMode.write);
      return DBusMethodSuccessResponse([
        DBusUnixFd(ResourceHandle.fromFile(f)),
      ]);
    }

    final options = args.last.asStringVariantDict();
    final sender = call.sender!.substring(1).replaceAll('.', '_');
    final request = DBusObjectPath(
      '/org/freedesktop/portal/desktop/request/$sender/'
      '${options['handle_token']!.asString()}',
    );
    Future<void> respond(int code, [Map<String, DBusValue> r = const {}]) =>
        _bus.emitSignal(
          path: request,
          interface: 'org.freedesktop.portal.Request',
          name: 'Response',
          values: [DBusUint32(code), DBusDict.stringVariant(r)],
        );

    switch (call.name) {
      case 'CreateSession':
        final session = DBusObjectPath(
          '/org/freedesktop/portal/desktop/session/$sender/'
          '${options['session_handle_token']!.asString()}',
        );
        openSessions.add(session);
        await _bus.registerObject(
          _Closable(session, () {
            openSessions.remove(session);
          }),
        );
        await respond(0, {'session_handle': DBusString(session.value)});
      case 'SelectDevices':
        deviceOptions = options;
        // Como el portal real, lo gasta aquí y no en `Start`.
        final token = options['restore_token']?.asString();
        _restored = token != null && token == validToken;
        if (token != null) validToken = null;
        await respond(0);
      case 'SelectSources':
        // El portal real rechaza guardar el permiso aquí.
        if (options.containsKey('persist_mode')) {
          return DBusMethodErrorResponse.invalidArgs();
        }
        sourceOptions = options;
        await respond(0);
      case 'Start':
        starts++;
        if (startGate != null) {
          unawaited(startGate!.future.then((_) => _answerStart(args, respond)));
          break;
        }
        if (!_restored) {
          dialogs++;
          await _bus.registerObject(
            _Closable(request, () => closedRequests.add(request)),
          );
          if (answer == null) break;
          if (answer != 0) {
            await respond(answer!);
            break;
          }
        }
        await _answerStart(args, respond);
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
    return DBusMethodSuccessResponse([request]);
  }

  Future<void> _answerStart(
    List<DBusValue> args,
    Future<void> Function(int, [Map<String, DBusValue>]) respond,
  ) async {
    // Con la sesión cerrada ya no entrega otro permiso.
    if (!openSessions.contains(args[0])) return respond(2);
    validToken = remember && version >= 2 ? 'permiso-${++_tokens}' : null;
    await respond(0, {
      'devices': DBusUint32(devices),
      'streams': DBusArray(DBusSignature('(ua{sv})'), [
        _stream(41, 1536, 864),
        _stream(42, 1920, 1080),
      ]),
      if (validToken != null) 'restore_token': DBusString(validToken!),
    });
  }

  static DBusValue _stream(int node, int w, int h) => DBusStruct([
    DBusUint32(node),
    DBusDict.stringVariant({
      'position': DBusStruct([const DBusInt32(0), const DBusInt32(0)]),
      'size': DBusStruct([DBusInt32(w), DBusInt32(h)]),
      'source_type': const DBusUint32(1),
    }),
  ]);

  /// El usuario pulsa "dejar de compartir" en el escritorio.
  Future<void> closeSessions() async {
    for (final s in openSessions.toList()) {
      openSessions.remove(s);
      await _bus.emitSignal(
        path: s,
        interface: 'org.freedesktop.portal.Session',
        name: 'Closed',
      );
    }
  }

  /// Publica en el mismo bus lo que Remoto le pregunta a KDE.
  Future<FakeKde> addKde(String version, int layout) async {
    final kde = FakeKde._(version, layout);
    for (final path in ['/KWin', '/Layouts']) {
      await _bus.registerObject(_KdeObject(DBusObjectPath(path), kde));
    }
    await _bus.requestName('org.kde.KWin');
    await _bus.requestName('org.kde.keyboard');
    return kde.._bus = _bus;
  }

  Future<void> stop() async {
    await _bus.close();
    await _server.close();
    await _dir.delete(recursive: true);
  }
}

class FakeKde {
  FakeKde._(this.version, this.layout);
  final String version;
  int layout;
  late DBusClient _bus;

  Future<void> switchLayout(int l) {
    layout = l;
    return _bus.emitSignal(
      path: DBusObjectPath('/Layouts'),
      interface: 'org.kde.KeyboardLayouts',
      name: 'layoutChanged',
      values: [DBusUint32(l)],
    );
  }
}

class _KdeObject extends DBusObject {
  _KdeObject(super.path, this.kde);
  final FakeKde kde;

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async =>
      switch (call.name) {
        'supportInformation' => DBusMethodSuccessResponse([
          DBusString(
            'KWin Support Information\nKWin version: ${kde.version}\n',
          ),
        ]),
        'getLayout' => DBusMethodSuccessResponse([DBusUint32(kde.layout)]),
        _ => DBusMethodErrorResponse.unknownMethod(),
      };
}

class _Closable extends DBusObject {
  _Closable(super.path, this.onClose);
  final void Function() onClose;

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.name != 'Close') return DBusMethodErrorResponse.unknownMethod();
    onClose();
    return DBusMethodSuccessResponse();
  }
}

class MemoryTokens implements PortalTokenStore {
  String? token;
  @override
  Future<String?> read() async => token;
  @override
  Future<void> write(String? t) async => token = t;
}

/// Avisa en el momento en que llega un permiso nuevo.
class SlowTokens implements PortalTokenStore {
  SlowTokens(this._inner, this._onWrite);
  final PortalTokenStore _inner;
  final Future<void> Function() _onWrite;
  @override
  Future<String?> read() => _inner.read();
  @override
  Future<void> write(String? t) async {
    await _onWrite();
    await _inner.write(t);
  }
}
