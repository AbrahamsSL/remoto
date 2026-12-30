import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'secret_store.dart';

SecretStore createKeyring() => const _LinuxKeyring();

/// Usa libsecret directamente: flutter_secure_storage cierra la app a la
/// fuerza cuando no hay un llavero activo.
class _LinuxKeyring implements SecretStore {
  const _LinuxKeyring();

  // En otro isolate, porque espera mientras el usuario desbloquea el llavero.
  @override
  Future<String?> read(String key) => Isolate.run(() => _Secret().read(key));

  @override
  Future<void> write(String key, String value) =>
      Isolate.run(() => _Secret().write(key, value));

  @override
  Future<void> delete(String key) => Isolate.run(() => _Secret().delete(key));
}

typedef _P = Pointer<Void>;

class _Secret {
  static const _app = 'cl.remoto.remoto';

  final _lib = DynamicLibrary.open('libsecret-1.so.0');
  final _glib = DynamicLibrary.open('libglib-2.0.so.0');

  late final _lookup = _lib
      .lookupFunction<
        Pointer<Utf8> Function(_P, _P, _P, Pointer<_P>),
        Pointer<Utf8> Function(_P, _P, _P, Pointer<_P>)
      >('secret_password_lookupv_sync');
  late final _store = _lib
      .lookupFunction<
        Int32 Function(
          _P,
          _P,
          Pointer<Utf8>,
          Pointer<Utf8>,
          Pointer<Utf8>,
          _P,
          Pointer<_P>,
        ),
        int Function(
          _P,
          _P,
          Pointer<Utf8>,
          Pointer<Utf8>,
          Pointer<Utf8>,
          _P,
          Pointer<_P>,
        )
      >('secret_password_storev_sync');
  late final _clear = _lib
      .lookupFunction<
        Int32 Function(_P, _P, _P, Pointer<_P>),
        int Function(_P, _P, _P, Pointer<_P>)
      >('secret_password_clearv_sync');
  late final _freePassword = _lib
      .lookupFunction<
        Void Function(Pointer<Utf8>),
        void Function(Pointer<Utf8>)
      >('secret_password_free');
  late final _newTable = _glib
      .lookupFunction<_P Function(_P, _P), _P Function(_P, _P)>(
        'g_hash_table_new',
      );
  late final _insert = _glib
      .lookupFunction<
        Int32 Function(_P, Pointer<Utf8>, Pointer<Utf8>),
        int Function(_P, Pointer<Utf8>, Pointer<Utf8>)
      >('g_hash_table_insert');
  late final _unref = _glib
      .lookupFunction<Void Function(_P), void Function(_P)>(
        'g_hash_table_unref',
      );
  late final _freeError = _glib
      .lookupFunction<Void Function(_P), void Function(_P)>('g_error_free');

  String? read(String key) => using((arena) {
    final error = arena<_P>()..value = nullptr;
    final found = _withAttributes(
      arena,
      key,
      (schema, attributes) => _lookup(schema, attributes, nullptr, error),
    );
    _check(error);
    if (found == nullptr) return null;
    final value = found.toDartString();
    _freePassword(found);
    return value;
  });

  void write(String key, String value) => using((arena) {
    final error = arena<_P>()..value = nullptr;
    final ok = _withAttributes(
      arena,
      key,
      (schema, attributes) => _store(
        schema,
        attributes,
        nullptr,
        'Remoto: $key'.toNativeUtf8(allocator: arena),
        value.toNativeUtf8(allocator: arena),
        nullptr,
        error,
      ),
    );
    _check(error);
    if (ok == 0) throw StateError('El llavero no guardó $key');
  });

  void delete(String key) => using((arena) {
    final error = arena<_P>()..value = nullptr;
    // Devuelve 0 si no existía, que aquí es lo mismo.
    _withAttributes(
      arena,
      key,
      (schema, attributes) => _clear(schema, attributes, nullptr, error),
    );
    _check(error);
  });

  T _withAttributes<T>(Arena arena, String key, T Function(_P, _P) body) {
    // SecretSchema: nombre, marcas y hasta 32 atributos {nombre, tipo}.
    final attribute = 'clave'.toNativeUtf8(allocator: arena);
    final schema = arena<Uint8>(1024);
    schema.asTypedList(1024).fillRange(0, 1024, 0);
    schema.cast<Pointer<Utf8>>().value = _app.toNativeUtf8(allocator: arena);
    (schema + 16).cast<Pointer<Utf8>>().value = attribute;

    final table = _newTable(
      _glib.lookup<Void>('g_str_hash'),
      _glib.lookup<Void>('g_str_equal'),
    );
    _insert(table, attribute, key.toNativeUtf8(allocator: arena));
    try {
      return body(schema.cast(), table);
    } finally {
      _unref(table);
    }
  }

  void _check(Pointer<_P> error) {
    final e = error.value;
    if (e == nullptr) return;
    // GError: dominio (4), código (4) y mensaje.
    final message = (e.cast<Uint8>() + 8).cast<Pointer<Utf8>>().value;
    final text = message.toDartString();
    _freeError(e);
    throw StateError('Llavero: $text');
  }
}
