import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:remoto_protocol/pairing.dart';
import 'package:remoto_protocol/remoto_protocol.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'secrets/secret_store.dart';
import 'signaling.dart';
import 'video_quality.dart';

const _builtInServer = String.fromEnvironment('REMOTO_SERVER');

/// Un equipo que se puede controlar desde aquí. Tiene [hostKey] si se
/// emparejó, o [accessKey] si se guardó con ID y clave.
class SavedDevice {
  const SavedDevice({
    required this.id,
    required this.name,
    this.server,
    this.hostKey,
    this.accessKey,
  });

  factory SavedDevice.fromJson(Json j) => SavedDevice(
    id: j['id'] as String,
    name: j['name'] as String,
    server: j['server'] as String?,
    hostKey: j['hostKey'] as String?,
    accessKey: j['key'] as String?,
  );

  final String id, name;
  final String? server, hostKey, accessKey;

  Json toJson() => {
    'id': id,
    'name': name,
    'server': ?server,
    'hostKey': ?hostKey,
    'key': ?accessKey,
  };
}

/// Un dispositivo autorizado a controlar este equipo.
class PairedDevice {
  const PairedDevice({
    required this.publicKey,
    required this.name,
    required this.since,
  });

  factory PairedDevice.fromJson(Json j) => PairedDevice(
    publicKey: j['pub'] as String,
    name: j['name'] as String,
    since: DateTime.parse(j['since'] as String),
  );

  final String publicKey, name;
  final DateTime since;

  Json toJson() => {
    'pub': publicKey,
    'name': name,
    'since': since.toIso8601String(),
  };
}

/// El almacén seguro guarda datos de Remoto, pero ahora no se puede leer.
class SecretsUnavailable implements Exception {}

/// Preferencias del equipo. Los secretos van al almacén seguro del sistema.
class Settings extends ChangeNotifier {
  Settings._(this._prefs, this._store);

  final SharedPreferences _prefs;
  final SecretStore _store;

  late String deviceSecret;
  late String accessKey;

  /// Firma por este dispositivo. La llave privada nunca sale de aquí.
  late DeviceSigner signer;

  List<SavedDevice> devices = [];
  List<PairedDevice> paired = [];

  /// Usuario y contraseña que se piden tras cortar la sesión, si se crearon.
  LoginCredentials? login;

  /// `false` si no hay almacén seguro y los secretos quedaron en el archivo de
  /// preferencias.
  bool secureStorageWorks = true;

  String get deviceId => deviceIdFromSecret(deviceSecret);

  String get serverUrl {
    final saved = _prefs.getString('server') ?? _builtInServer;
    if (saved.isNotEmpty) return normalizeServerUrl(saved) ?? '';
    // La versión web la entrega el propio servidor de encuentro.
    if (kIsWeb) return normalizeServerUrl(Uri.base.origin) ?? '';
    return '';
  }

  String get deviceName => _prefs.getString('name') ?? _defaultName;

  static String get _defaultName => switch (defaultTargetPlatform) {
    TargetPlatform.windows => 'PC con Windows',
    TargetPlatform.macOS => 'Mac',
    TargetPlatform.linux => 'PC con Linux',
    TargetPlatform.android => 'Android',
    TargetPlatform.iOS => 'iPhone o iPad',
    TargetPlatform.fuchsia => 'Equipo',
  };

  /// Compartir este equipo mientras la app esté abierta.
  bool get hosting => _prefs.getBool('hosting') ?? false;

  /// Aceptar también a quien tenga el ID y la clave, sin emparejar.
  bool get allowAccessKey => _prefs.getBool('allow_key') ?? false;

  /// Entrar sin que nadie acepte en este equipo.
  bool get unattended => _prefs.getBool('unattended') ?? false;

  bool get trackpadMode => _prefs.getBool('trackpad') ?? true;

  VideoQuality get videoQuality =>
      VideoQuality.fromCode(_prefs.getString('video_quality'));

  static Future<Settings> load({SecretStore? store}) async {
    final s = Settings._(
      await SharedPreferences.getInstance(),
      store ?? SecretStore.platform(),
    );
    s.deviceSecret = await s._secretOr('device_secret', () => randomHex(32));
    s.accessKey = await s._secretOr('access_key', generateAccessKey);
    s.signer = await Ed25519Signer.fromSeed(
      await s._secretOr('identity', Ed25519Signer.newSeed),
    );
    s.devices = await s._list('devices', SavedDevice.fromJson);
    final revoked = s._revoked;
    s.paired = [
      for (final d in await s._list('paired', PairedDevice.fromJson))
        if (!revoked.contains(d.publicKey)) d,
    ];
    try {
      final saved = await s._read('login');
      // Vacío: se borró.
      if (saved != null && saved.isNotEmpty) {
        s.login = LoginCredentials.fromJson(jsonDecode(saved) as Json);
      }
    } on FormatException catch (e) {
      // Los bloqueados siguen bloqueados: se arregla creando otras o
      // emparejando de nuevo.
      debugPrint('Usuario y contraseña ilegibles: $e');
    }
    return s;
  }

  Future<List<T>> _list<T>(String key, T Function(Json) fromJson) async {
    final saved = await _read(key);
    if (saved == null) return [];
    return [for (final d in jsonDecode(saved) as List) fromJson(d as Json)];
  }

  Future<String> _secretOr(String key, String Function() create) async {
    final existing = await _read(key);
    if (existing != null) return existing;
    final value = create();
    await _write(key, value);
    return value;
  }

  Future<String?> _read(String key) async {
    final plain = _prefs.getString('plain_$key');
    if (plain != null) {
      // Se guardó cuando no había almacén seguro: moverlo si ahora lo hay.
      try {
        await _write(key, plain);
      } catch (_) {
        // Sigue en las preferencias; se intentará la próxima vez.
      }
      return plain;
    }
    if (!secureStorageWorks) return null;
    try {
      return await _store.read(key);
    } catch (e) {
      debugPrint('Almacén seguro no disponible: $e');
      // Si ya se había usado, seguir crearía otra identidad y se perderían los
      // emparejamientos. Mejor detenerse y avisar.
      if (_prefs.getBool('secure_used') ?? false) throw SecretsUnavailable();
      secureStorageWorks = false;
      return null;
    }
  }

  Future<void> _write(String key, String value) async {
    if (secureStorageWorks) {
      try {
        await _store.write(key, value);
        await _prefs.setBool('secure_used', true);
        await _prefs.remove('plain_$key');
        return;
      } catch (e) {
        debugPrint('Almacén seguro no disponible: $e');
        if (_prefs.getBool('secure_used') ?? false) rethrow;
        secureStorageWorks = false;
      }
    }
    await _prefs.setString('plain_$key', value);
  }

  final _pendingWrites = <Future<void>>{};

  Future<T> _track<T>(Future<T> write) {
    final done = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _pendingWrites.add(done);
    unawaited(done.whenComplete(() => _pendingWrites.remove(done)));
    return write;
  }

  /// Espera a que terminen las escrituras de preferencias o secretos en curso.
  Future<void> flush() async {
    while (_pendingWrites.isNotEmpty) {
      await Future.wait(_pendingWrites.toList());
    }
  }

  Future<void> _set(Future<Object?> write) => _track(() async {
    await write;
    notifyListeners();
  }());

  Future<void> setServer(String v) => _set(_prefs.setString('server', v));
  Future<void> setDeviceName(String v) => _set(_prefs.setString('name', v));
  Future<void> setHosting(bool v) => _track(() async {
    await _set(_prefs.setBool('hosting', v));
    if (!v) await writePortalToken(null);
  }());

  Future<void> setAllowAccessKey(bool v) =>
      _set(_prefs.setBool('allow_key', v));
  Future<void> setUnattended(bool v) => _set(_prefs.setBool('unattended', v));
  Future<void> setTrackpadMode(bool v) => _set(_prefs.setBool('trackpad', v));

  Future<void> setVideoQuality(VideoQuality q) =>
      _set(_prefs.setString('video_quality', q.code));

  Future<void> regenerateAccessKey() {
    accessKey = generateAccessKey();
    return _set(_write('access_key', accessKey));
  }

  Future<void> saveDevice(SavedDevice d) {
    devices = [d, ...devices.where((e) => e.id != d.id)];
    return _saveDevices();
  }

  Future<void> removeDevice(String id) {
    devices = devices.where((e) => e.id != id).toList();
    return _saveDevices();
  }

  Future<void> _saveDevices() => _set(
    _write('devices', jsonEncode([for (final d in devices) d.toJson()])),
  );

  /// Hay un permiso del escritorio guardado (Linux con Wayland).
  bool get hasPortalToken =>
      secureStorageWorks && (_prefs.getBool('portal_token') ?? false);

  Future<String?> readPortalToken() async {
    if (!hasPortalToken) return null;
    try {
      return await _store.read('portal_token');
    } catch (e) {
      debugPrint('No se pudo leer el permiso del escritorio: $e');
      return null;
    }
  }

  /// `null` lo borra. Nunca queda fuera del almacén seguro: si no se puede
  /// guardar ahí, el escritorio volverá a preguntar.
  Future<void> writePortalToken(String? token) =>
      _track(_writePortalToken(token));

  Future<void> _writePortalToken(String? token) async {
    // Apagar el control puede coincidir con el fin de una autorización.
    final keep = token != null && hosting && secureStorageWorks;
    try {
      if (keep) {
        await _store.write('portal_token', token);
        await _prefs.setBool('portal_token', hosting);
        if (hosting) return;
      }
    } catch (e) {
      debugPrint('No se pudo guardar el permiso del escritorio: $e');
    }
    // La marca va primero: aunque el borrado falle, no se vuelve a usar.
    if (!_prefs.containsKey('portal_token') && !keep) return;
    await _prefs.setBool('portal_token', false);
    try {
      await _store.delete('portal_token');
      await _prefs.remove('portal_token');
    } catch (e) {
      debugPrint('No se pudo borrar el permiso del escritorio: $e');
    }
  }

  bool isPaired(String publicKey) =>
      paired.any((d) => d.publicKey == publicKey);

  /// Dispositivos emparejados que cortaron su sesión: además de su llave deben
  /// dar usuario y contraseña. Van en las preferencias, que siempre se pueden
  /// escribir.
  List<String> get _locked => _prefs.getStringList('locked') ?? const [];

  bool isLocked(String publicKey) => _locked.contains(publicKey);

  Future<void> lockDevice(String publicKey) =>
      _setLocked({..._locked, publicKey});

  Future<void> unlockDevice(String publicKey) =>
      _setLocked({..._locked}..remove(publicKey));

  Future<void> _setLocked(Set<String> keys) => _track(() async {
    if (!await _prefs.setStringList('locked', keys.toList())) {
      throw StateError('No se pudo guardar el bloqueo');
    }
    notifyListeners();
  }());

  /// Intentos fallidos de contraseña persistidos para sobrevivir reinicios.
  Map<String, ({int count, DateTime until})> readLoginFailures() {
    final raw = _prefs.getString('login_failures');
    if (raw == null || raw.isEmpty) return {};
    try {
      final map = jsonDecode(raw) as Map;
      return {
        for (final MapEntry(:key, :value) in map.entries)
          if (key is String && value is Map)
            key: (
              count: (value['c'] as num?)?.toInt() ?? 0,
              until: DateTime.fromMillisecondsSinceEpoch(
                (value['u'] as num?)?.toInt() ?? 0,
              ),
            ),
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> writeLoginFailures(
    Map<String, ({int count, DateTime until})> failures,
  ) => _track(() async {
    if (failures.isEmpty) {
      await _prefs.remove('login_failures');
      return;
    }
    await _prefs.setString(
      'login_failures',
      jsonEncode({
        for (final MapEntry(:key, :value) in failures.entries)
          key: {'c': value.count, 'u': value.until.millisecondsSinceEpoch},
      }),
    );
  }());

  /// `null` los borra, y con eso nadie queda esperando una contraseña que ya
  /// no existe.
  Future<void> setLogin(LoginCredentials? value) => _track(() async {
    await _write('login', value == null ? '' : jsonEncode(value.toJson()));
    login = value;
    if (value == null) await _setLocked({});
    notifyListeners();
  }());

  /// Revocados que quizá sigan en el almacén seguro. Van en las preferencias,
  /// que siempre se pueden escribir, para que una revocación nunca se pierda.
  List<String> get _revoked => _prefs.getStringList('revoked') ?? const [];

  Future<void> addPaired(PairedDevice d) => _track(
    _inTurn(() async {
      paired = [d, ...paired.where((e) => e.publicKey != d.publicKey)];
      try {
        await _savePaired();
        // Emparejar exige estar frente a este equipo: vale como desbloqueo.
        if (isLocked(d.publicKey)) await unlockDevice(d.publicKey);
      } catch (_) {
        // Sin guardar no hay alta: no dejarlo autorizado solo en memoria. Se
        // quita solo este, porque otro pudo revocarse mientras se guardaba.
        paired = paired.where((e) => e.publicKey != d.publicKey).toList();
        notifyListeners();
        rethrow;
      }
    }),
  );

  /// Rige de inmediato, y también tras reiniciar aunque el almacén falle.
  Future<void> revoke(String publicKey) => _track(() async {
    paired = paired.where((d) => d.publicKey != publicKey).toList();
    notifyListeners();
    await _prefs.setStringList('revoked', {..._revoked, publicKey}.toList());
    try {
      await _inTurn(_savePaired);
    } catch (e) {
      debugPrint('La revocación quedó anotada en las preferencias: $e');
    }
  }());

  Future<void> _turn = Future.value();

  /// Los cambios a [paired] se guardan de a uno. A la vez, una lista antigua
  /// podría escribirse al final y devolverle el acceso a un revocado.
  Future<void> _inTurn(Future<void> Function() action) {
    final done = _turn.then((_) => action());
    _turn = done.catchError((_) {});
    return done;
  }

  Future<void> _savePaired() async {
    final saved = paired;
    await _write('paired', jsonEncode([for (final d in saved) d.toJson()]));
    // Sigue pendiente solo lo que se revocó mientras se escribía esta lista.
    await _prefs.setStringList('revoked', [
      for (final k in _revoked)
        if (saved.any((d) => d.publicKey == k) && !isPaired(k)) k,
    ]);
    notifyListeners();
  }
}
