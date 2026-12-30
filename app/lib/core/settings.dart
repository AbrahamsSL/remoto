import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:remoto_protocol/remoto_protocol.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'signaling.dart';

const _builtInServer = String.fromEnvironment('REMOTO_SERVER');

class SavedDevice {
  const SavedDevice({required this.id, required this.name, required this.key});

  factory SavedDevice.fromJson(Json j) => SavedDevice(
    id: j['id'] as String,
    name: j['name'] as String,
    key: j['key'] as String,
  );

  final String id, name, key;

  Json toJson() => {'id': id, 'name': name, 'key': key};
}

/// Preferencias del equipo. Los secretos van al llavero del sistema.
class Settings extends ChangeNotifier {
  Settings._(this._prefs);

  static const _secure = FlutterSecureStorage(
    // El llavero clásico no exige firmar la app con un equipo de Apple.
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  final SharedPreferences _prefs;

  late String deviceSecret;
  late String accessKey;
  List<SavedDevice> devices = [];

  /// `false` si los secretos quedan en el archivo de preferencias. En Linux es
  /// siempre así: sin un llavero activo, el plugin aborta la app completa.
  bool secureStorageWorks =
      kIsWeb || defaultTargetPlatform != TargetPlatform.linux;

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

  /// Entrar con la clave sin que nadie acepte en este equipo.
  bool get unattended => _prefs.getBool('unattended') ?? false;

  bool get trackpadMode => _prefs.getBool('trackpad') ?? true;

  static Future<Settings> load() async {
    final s = Settings._(await SharedPreferences.getInstance());
    s.deviceSecret = await s._secretOr('device_secret', () => randomHex(32));
    s.accessKey = await s._secretOr('access_key', generateAccessKey);
    final saved = await s._read('devices');
    if (saved != null) {
      s.devices = [
        for (final d in jsonDecode(saved) as List)
          SavedDevice.fromJson(d as Json),
      ];
    }
    return s;
  }

  Future<String> _secretOr(String key, String Function() create) async {
    final existing = await _read(key);
    if (existing != null) return existing;
    final value = create();
    await _write(key, value);
    return value;
  }

  Future<String?> _read(String key) async {
    // Si alguna vez se guardó sin llavero, ese valor es el vigente.
    final plain = _prefs.getString('plain_$key');
    if (plain != null) {
      secureStorageWorks = false;
      return plain;
    }
    if (!secureStorageWorks) return null;
    try {
      return await _secure.read(key: key);
    } catch (e) {
      debugPrint('Llavero no disponible: $e');
      secureStorageWorks = false;
      return null;
    }
  }

  Future<void> _write(String key, String value) async {
    if (secureStorageWorks) {
      try {
        await _secure.write(key: key, value: value);
        return;
      } catch (e) {
        debugPrint('Llavero no disponible: $e');
        secureStorageWorks = false;
      }
    }
    await _prefs.setString('plain_$key', value);
  }

  Future<void> _set(Future<Object?> write) async {
    await write;
    notifyListeners();
  }

  Future<void> setServer(String v) => _set(_prefs.setString('server', v));
  Future<void> setDeviceName(String v) => _set(_prefs.setString('name', v));
  Future<void> setHosting(bool v) => _set(_prefs.setBool('hosting', v));
  Future<void> setUnattended(bool v) => _set(_prefs.setBool('unattended', v));
  Future<void> setTrackpadMode(bool v) => _set(_prefs.setBool('trackpad', v));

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
}
