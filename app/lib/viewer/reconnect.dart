/// Esperas antes de cada reintento tras un corte: insiste algo más de un minuto.
const _delays = [1, 2, 4, 8, 15, 15, 15, 15];

/// Cuánto esperar antes del reintento [attempt] (desde 0), o `null` si ya
/// corresponde rendirse y avisar.
Duration? reconnectDelay(int attempt) =>
    attempt < _delays.length ? Duration(seconds: _delays[attempt]) : null;
