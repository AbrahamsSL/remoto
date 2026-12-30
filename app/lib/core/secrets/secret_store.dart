import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'keyring_stub.dart' if (dart.library.ffi) 'keyring_linux.dart';

/// Almacén seguro del sistema. Todas las operaciones lanzan una excepción si no
/// está disponible.
abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);

  /// Keystore en Android, Credenciales en Windows, llavero en Apple y Secret
  /// Service (GNOME Keyring, KWallet) en Linux.
  static SecretStore platform() =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.linux
      ? createKeyring()
      : const _PluginStore();
}

class _PluginStore implements SecretStore {
  const _PluginStore();

  static const _storage = FlutterSecureStorage(
    // Por defecto, ante cualquier error al leer borra todo sin avisar: se
    // perderían la identidad y los emparejamientos por una falla pasajera.
    aOptions: AndroidOptions(resetOnError: false),
    // El llavero clásico no exige firmar la app con un equipo de Apple.
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}
