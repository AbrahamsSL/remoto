import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Mantiene despierto el computador mientras hay una sesión remota activa.
abstract interface class HostAwake {
  void acquire();
  void release();
}

HostAwake createHostAwake() => _PlatformHostAwake();

class _PlatformHostAwake implements HostAwake {
  bool _active = false;
  Process? _inhibit;
  int _generation = 0;

  @override
  void acquire() {
    if (_active) return;
    _active = true;
    final gen = ++_generation;
    if (Platform.isLinux) {
      unawaited(_startLinuxInhibit(gen));
    } else if (Platform.isWindows) {
      _setWindowsExecutionState(0x80000003); // ES_CONTINUOUS | SYSTEM | DISPLAY
    }
  }

  @override
  void release() {
    if (!_active) return;
    _active = false;
    _generation++;
    final proc = _inhibit;
    _inhibit = null;
    if (proc != null) {
      try {
        proc.kill();
      } catch (_) {}
    }
    if (Platform.isWindows) {
      _setWindowsExecutionState(0x80000000); // ES_CONTINUOUS
    }
  }

  Future<void> _startLinuxInhibit(int gen) async {
    try {
      // `cat` termina al cerrarse stdin si Remoto cae o muere, evitando dejar
      // el inhibidor huérfano. `--what=idle` no bloquea suspensión manual.
      final proc = await Process.start('systemd-inhibit', const [
        '--what=idle',
        '--who=Remoto',
        '--why=Sesión remota activa',
        '--mode=block',
        'cat',
      ]);
      if (!_active || gen != _generation) {
        proc.kill();
        return;
      }
      _inhibit = proc;
      // Si el proceso termina antes, limpiar la referencia.
      unawaited(
        proc.exitCode.then((_) {
          if (identical(_inhibit, proc)) _inhibit = null;
        }),
      );
    } catch (e) {
      debugPrint('No se pudo inhibir la suspensión: $e');
    }
  }

  static void _setWindowsExecutionState(int flags) {
    try {
      final kernel32 = DynamicLibrary.open('kernel32.dll');
      final fn = kernel32
          .lookupFunction<
            Uint32 Function(Uint32),
            int Function(int)
          >('SetThreadExecutionState');
      fn(flags);
    } catch (e) {
      debugPrint('SetThreadExecutionState falló: $e');
    }
  }
}
