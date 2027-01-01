import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../host/host_service.dart';
import 'settings.dart';

/// Estado visible del ícono en la bandeja del sistema.
class TrayState {
  const TrayState({
    required this.tooltip,
    required this.hasViewer,
    this.viewerName,
  });

  final String tooltip;
  final bool hasViewer;
  final String? viewerName;

  @override
  bool operator ==(Object other) =>
      other is TrayState &&
      other.tooltip == tooltip &&
      other.hasViewer == hasViewer &&
      other.viewerName == viewerName;

  @override
  int get hashCode => Object.hash(tooltip, hasViewer, viewerName);
}

/// Control nativo de la ventana principal en escritorio.
abstract interface class WindowDriver {
  /// Qué hace la ventana nativa al cerrarla: ocultarse o terminar la app.
  Future<void> setHideOnClose(bool hide);
  Future<void> showWindow();
  Future<void> exitApp();
}

/// Control del ícono junto al reloj.
abstract interface class TrayDriver {
  /// Inicializa el ícono y devuelve `true` si el escritorio admite bandeja.
  /// Después avisa por [onAvailable] si aparece, desaparece o se reinicia: al
  /// iniciar sesión, la app puede abrirse antes que la bandeja.
  Future<bool> init({
    required VoidCallback onOpen,
    required VoidCallback onDisconnect,
    required VoidCallback onQuit,
    required ValueChanged<bool> onAvailable,
  });

  Future<void> update(TrayState state);
  Future<void> dispose();
}

/// Coordina ventana y bandeja del sistema según el estado de [Settings] y
/// [HostService].
class TrayController {
  TrayController({
    required this.settings,
    required this.host,
    required this.window,
    required this.tray,
  });

  final Settings settings;
  final HostService host;
  final WindowDriver window;
  final TrayDriver tray;

  bool _trayAvailable = false;
  bool get trayAvailable => _trayAvailable;

  bool _started = false;
  bool _ready = false;
  bool _disposed = false;
  bool _quitting = false;
  bool _hadPending = false;
  bool? _lastHideOnClose;
  TrayState? _lastTrayState;

  /// Solo se oculta al cerrar si el equipo se está compartiendo y existe una
  /// bandeja activa desde donde volver a abrirlo.
  bool get shouldHideOnClose =>
      !_quitting && _trayAvailable && settings.hosting;

  TrayState get currentState {
    final viewer = host.connectedTo;
    if (viewer != null) {
      return TrayState(
        tooltip: 'Remoto — Controlado por $viewer',
        hasViewer: true,
        viewerName: viewer,
      );
    }
    if (settings.hosting) {
      final detail = switch (host.status) {
        HostStatus.online => 'Listo para conexiones',
        HostStatus.connecting => 'Conectando…',
        HostStatus.noServer => 'Falta configurar el servidor',
        HostStatus.replaced => 'Sesión reemplazada',
        HostStatus.rejected => 'Registro rechazado',
        HostStatus.off => 'Desactivado',
      };
      return TrayState(tooltip: 'Remoto — $detail', hasViewer: false);
    }
    return const TrayState(tooltip: 'Remoto', hasViewer: false);
  }

  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    try {
      _trayAvailable = await tray.init(
        onOpen: handleOpen,
        onDisconnect: handleDisconnect,
        onQuit: () => unawaited(quit()),
        onAvailable: _onTrayAvailable,
      );
    } catch (e) {
      debugPrint('Bandeja del sistema no disponible: $e');
      _trayAvailable = false;
    }
    if (_disposed) return;
    _hadPending = host.pending != null;
    settings.addListener(_sync);
    host.addListener(_sync);
    _ready = true;
    await _syncNow();
  }

  void _onTrayAvailable(bool available) {
    _trayAvailable = available;
    // Un ícono recién creado no conoce el estado anterior.
    _lastTrayState = null;
    if (_ready) _sync();
  }

  void _sync() {
    if (_disposed || _quitting) return;
    unawaited(_syncNow());
  }

  Future<void> _syncNow() async {
    if (_disposed || _quitting) return;

    final hasPending = host.pending != null;
    if (hasPending && !_hadPending) {
      await _safe(() => window.showWindow());
    }
    _hadPending = hasPending;

    final hide = shouldHideOnClose;
    if (hide != _lastHideOnClose) {
      _lastHideOnClose = hide;
      await _safe(() => window.setHideOnClose(hide));
    }

    if (_trayAvailable) {
      final state = currentState;
      if (state != _lastTrayState) {
        _lastTrayState = state;
        await _safe(() => tray.update(state));
      }
    }
  }

  void handleOpen() {
    if (_disposed || _quitting) return;
    unawaited(_safe(() => window.showWindow()));
  }

  void handleDisconnect() {
    if (_disposed || _quitting) return;
    host.disconnectViewer();
  }

  /// Termina la app de verdad, incluso con "Permitir que lo controlen" activo.
  Future<void> quit() async {
    if (_quitting) return;
    _quitting = true;
    settings.removeListener(_sync);
    host.removeListener(_sync);
    await _safe(() => host.shutdown().timeout(const Duration(seconds: 7)));
    await _safe(() => settings.flush().timeout(const Duration(seconds: 3)));
    await _safe(() => window.setHideOnClose(false));
    await _safe(() => tray.dispose());
    await _safe(() => window.exitApp());
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    settings.removeListener(_sync);
    host.removeListener(_sync);
    await _safe(() => tray.dispose());
  }

  Future<void> _safe(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      debugPrint('Error en bandeja/ventana: $e');
    }
  }
}

/// Implementación por canal nativo de [WindowDriver] (Linux GTK y Windows).
class MethodChannelWindowDriver implements WindowDriver {
  MethodChannelWindowDriver([
    this._channel = const MethodChannel('cl.remoto/window'),
  ]);

  final MethodChannel _channel;

  @override
  Future<void> setHideOnClose(bool hide) =>
      _channel.invokeMethod<void>('setHideOnClose', hide);

  @override
  Future<void> showWindow() => _channel.invokeMethod<void>('show');

  @override
  Future<void> exitApp() => _channel.invokeMethod<void>('quit');
}

/// Implementación por canal nativo de [TrayDriver] para Windows (Shell_NotifyIcon).
class MethodChannelTrayDriver implements TrayDriver {
  MethodChannelTrayDriver([
    this._channel = const MethodChannel('cl.remoto/tray'),
  ]);

  final MethodChannel _channel;

  @override
  Future<bool> init({
    required VoidCallback onOpen,
    required VoidCallback onDisconnect,
    required VoidCallback onQuit,
    required ValueChanged<bool> onAvailable,
  }) async {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'available':
          onAvailable(call.arguments == true);
        case 'open':
          onOpen();
        case 'disconnect':
          onDisconnect();
        case 'quit':
          onQuit();
      }
    });
    final ok = await _channel.invokeMethod<bool>('init');
    return ok ?? false;
  }

  @override
  Future<void> update(TrayState state) => _channel.invokeMethod<void>(
    'update',
    {'tooltip': state.tooltip, 'hasViewer': state.hasViewer},
  );

  @override
  Future<void> dispose() async {
    _channel.setMethodCallHandler(null);
    await _channel.invokeMethod<void>('dispose');
  }
}
