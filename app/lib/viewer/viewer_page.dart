import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import '../core/keys.dart';
import '../core/settings.dart';
import '../core/video_quality.dart';
import 'keep_awake.dart';
import 'key_translator.dart';
import 'leave_dialog.dart';
import 'login_form.dart';
import 'reconnect.dart';
import 'text_diff.dart';
import 'touch_controller.dart';
import 'view_layout.dart';
import 'viewer_session.dart';

class ViewerPage extends StatefulWidget {
  const ViewerPage({
    super.key,
    required this.settings,
    required this.session,
    required this.remember,
    this.attempt = 0,
  });

  final Settings settings;
  final ViewerSession session;
  final bool remember;

  /// Reintentos automáticos seguidos hasta llegar aquí.
  final int attempt;

  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage>
    with WidgetsBindingObserver
    implements TouchTarget {
  // El campo invisible nunca queda vacío, para detectar el borrado.
  static final _filler = 'x' * 20;

  static final _isMobile =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;
  static final _isApple =
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.iOS;

  ViewerSession get _session => widget.session;
  Settings get _settings => widget.settings;

  late final _keys = KeyTranslator(
    send: _session.send,
    optionComposes: _isApple,
  );
  late final _touch = TouchController(this, trackpad: _settings.trackpadMode);

  final _focus = FocusNode(debugLabel: 'pantalla remota');
  final _typingFocus = FocusNode(debugLabel: 'teclado en pantalla');
  final _typing = TextEditingController(text: _filler);
  String _typed = _filler;

  Size _view = Size.zero;
  double _zoom = 1;
  Offset _pan = Offset.zero;
  ViewFitMode _fitMode = ViewFitMode.contain;
  bool _barVisible = true, _keysVisible = false, _usingTouch = false;
  bool _hardwareMouse = false, _hardwareKeyboard = false;
  bool _saved = false;

  bool _leaving = false;
  bool _awake = false, _reconnecting = false, _retryOnResume = false;
  Timer? _retryTimer;

  Offset? _pendingMove;
  Timer? _moveTimer;
  int _mouseButtons = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session
      ..addListener(_onSession)
      ..onClipboard = _onClipboard;
    _session.renderer.addListener(_refresh);
    _keepAwake(true);
    _focus.addListener(() {
      if (!_focus.hasFocus) _keys.releaseAll();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _moveTimer?.cancel();
    _retryTimer?.cancel();
    _keepAwake(false);
    _touch.cancel();
    _keys.releaseAll();
    _session
      ..removeListener(_onSession)
      ..renderer.removeListener(_refresh)
      ..dispose();
    _focus.dispose();
    _typingFocus.dispose();
    _typing.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _touch.cancel();
      _keys.releaseAll();
    } else if (_retryOnResume) {
      _retryOnResume = false;
      _retry(attempt: _nextAttempt);
    }
  }

  void _keepAwake(bool on) {
    if (on == _awake) return;
    _awake = on;
    on ? KeepAwake.acquire() : KeepAwake.release();
  }

  int get _nextAttempt => _session.wasConnected ? 1 : widget.attempt + 1;

  /// Tras un corte, vuelve a intentar solo; una primera conexión que falla, no.
  void _onEnded() {
    if (_reconnecting || _leaving) return;
    final dropped = _session.wasConnected || widget.attempt > 0;
    final delay = dropped && _session.retryable
        ? reconnectDelay(_nextAttempt - 1)
        : null;
    if (delay == null) return _keepAwake(false);
    _reconnecting = true;
    _retryTimer = Timer(delay, () {
      // En segundo plano el teléfono corta la red: se espera a que vuelva.
      final state = WidgetsBinding.instance.lifecycleState;
      if (_isMobile && state != null && state != AppLifecycleState.resumed) {
        _retryOnResume = true;
      } else {
        _retry(attempt: _nextAttempt);
      }
    });
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _onSession() {
    final info = _session.info;
    if (!_saved && info != null && widget.remember) {
      _saved = true;
      unawaited(
        _settings.saveDevice(
          SavedDevice(
            id: _session.deviceId,
            name: info.name,
            accessKey: _session.device.accessKey,
          ),
        ),
      );
    }
    if (_session.phase == ViewerPhase.ended) _onEnded();
    _refresh();
  }

  void _notify(String text) => ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: Text(text),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
        // Sin tapar la barra inferior.
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 60),
      ),
    );

  void _onClipboard(String text) {
    if (text.isEmpty) return _notify('El otro portapapeles no tiene texto');
    Clipboard.setData(ClipboardData(text: text)).ignore();
    _notify('Portapapeles copiado a este equipo');
  }

  // ---- Geometría ----

  @override
  Rect get videoRect {
    final v = _session.renderer.value;
    return computeVideoRect(
      videoWidth: v.width,
      videoHeight: v.height,
      rotation: v.rotation,
      viewport: _view,
      fitMode: _fitMode,
      zoom: _zoom,
      pan: _pan,
    );
  }

  void _clampPan() {
    _pan = clampViewPan(videoRect: videoRect, viewport: _view, pan: _pan);
  }

  void _setZoom(double next) => setState(() {
    _zoom = next.clamp(minViewZoom, maxViewZoom).toDouble();
    _clampPan();
  });

  void _setFitMode(ViewFitMode mode) => setState(() {
    _fitMode = mode;
    _pan = Offset.zero;
    _clampPan();
  });

  void _resetView() => setState(() {
    _fitMode = ViewFitMode.contain;
    _zoom = 1;
    _pan = Offset.zero;
  });

  // ---- TouchTarget ----

  @override
  void moveTo(Offset position) {
    // Como mucho un movimiento por cuadro; el último siempre se envía.
    _pendingMove = position;
    _moveTimer ??= Timer(const Duration(milliseconds: 16), _flushMove);
    if (_usingTouch && _touch.trackpad) {
      setState(() => _keepCursorVisible(position));
    }
  }

  void _keepCursorVisible(Offset position) {
    if (_zoom <= 1) return;
    final r = videoRect;
    final p = Offset(
      r.left + position.dx * r.width,
      r.top + position.dy * r.height,
    );
    const margin = 40.0;
    _pan += Offset(
      p.dx < margin
          ? margin - p.dx
          : p.dx > _view.width - margin
          ? _view.width - margin - p.dx
          : 0,
      p.dy < margin
          ? margin - p.dy
          : p.dy > _view.height - margin
          ? _view.height - margin - p.dy
          : 0,
    );
    _clampPan();
  }

  void _flushMove() {
    _moveTimer?.cancel();
    _moveTimer = null;
    final p = _pendingMove;
    if (p == null) return;
    _pendingMove = null;
    _session.send({'t': 'm', 'x': p.dx, 'y': p.dy});
  }

  @override
  void button(int button, bool down) {
    _flushMove();
    if (down) _keys.flushModifiers();
    _session.send({'t': 'b', 'b': button, 'd': down});
    if (!down && _keys.sticky.isNotEmpty) setState(_keys.releaseSticky);
  }

  @override
  void scroll(double dx, double dy) {
    _flushMove();
    _session.send({'t': 'w', 'dx': dx, 'dy': dy});
  }

  @override
  void zoom(double factor, Offset focal, Offset pan) => setState(() {
    final next = (_zoom * factor).clamp(minViewZoom, maxViewZoom).toDouble();
    final f = next / _zoom;
    final fromCenter = focal - _view.center(Offset.zero);
    _pan = fromCenter - (fromCenter - _pan) * f + pan;
    _zoom = next;
    _clampPan();
  });

  // ---- Mouse ----

  Offset? _remote(Offset p) {
    final r = videoRect;
    if (r.isEmpty) return null;
    return Offset(
      ((p.dx - r.left) / r.width).clamp(0, 1).toDouble(),
      ((p.dy - r.top) / r.height).clamp(0, 1).toDouble(),
    );
  }

  void _onMouse(PointerEvent e) {
    final detectedNow =
        e.kind == PointerDeviceKind.mouse && !_hardwareMouse;
    if (_usingTouch || detectedNow) {
      setState(() {
        _usingTouch = false;
        if (e.kind == PointerDeviceKind.mouse) _hardwareMouse = true;
      });
      if (detectedNow && _isMobile) {
        _notify('Mouse físico detectado');
      }
    }
    final p = _remote(e.localPosition);
    if (p == null) return;
    moveTo(p);
    _touch.cursor = p;
    const buttons = {
      kPrimaryMouseButton: 0,
      kMiddleMouseButton: 1,
      kSecondaryMouseButton: 2,
    };
    for (final MapEntry(key: mask, value: b) in buttons.entries) {
      final was = _mouseButtons & mask != 0, now = e.buttons & mask != 0;
      if (was != now) button(b, now);
    }
    _mouseButtons = e.buttons;
  }

  static bool _isTouch(PointerEvent e) =>
      e.kind == PointerDeviceKind.touch || e.kind == PointerDeviceKind.stylus;

  void _onDown(PointerDownEvent e) {
    if (!_typingFocus.hasFocus) _focus.requestFocus();
    if (!_isTouch(e)) return _onMouse(e);
    if (!_usingTouch) setState(() => _usingTouch = true);
    _touch.down(e.pointer, e.localPosition);
  }

  void _onSignal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    scroll(e.scrollDelta.dx / 100, e.scrollDelta.dy / 100);
  }

  // ---- Teclado ----

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (_session.phase != ViewerPhase.connected) return KeyEventResult.ignored;
    if (_isMobile && !_hardwareKeyboard && e is KeyDownEvent) {
      setState(() => _hardwareKeyboard = true);
      if (_typingFocus.hasFocus) _focus.requestFocus();
      _notify('Teclado físico detectado');
    }
    final hid = e.physicalKey.usbHidUsage;
    if (e is KeyUpEvent) {
      _keys.up(hid);
    } else {
      _keys.down(hid, e.character);
    }
    if (_keys.sticky.isEmpty) _refresh();
    return KeyEventResult.handled;
  }

  void _onTyped(String text) {
    final d = textDiff(_typed, text);
    for (var i = 0; i < d.erase; i++) {
      _keys.tap(PhysicalKeyboardKey.backspace.usbHidUsage);
    }
    final lines = d.insert.split('\n');
    for (final (i, line) in lines.indexed) {
      if (i > 0) _keys.tap(PhysicalKeyboardKey.enter.usbHidUsage);
      if (line.isNotEmpty) _keys.text(line);
    }
    _typed = text;
    final composing = _typing.value.composing;
    if (text.length < 10 || (text.length > 60 && !composing.isValid)) {
      _resetTyping();
    }
    _refresh();
  }

  void _resetTyping() {
    _typed = _filler;
    _typing.value = TextEditingValue(
      text: _filler,
      selection: TextSelection.collapsed(offset: _filler.length),
    );
  }

  void _toggleKeyboard() {
    if (_typingFocus.hasFocus) {
      _focus.requestFocus();
    } else {
      _resetTyping();
      _typingFocus.requestFocus();
      setState(() => _keysVisible = true);
    }
  }

  // ---- Salir ----

  bool get _asksOnLeave =>
      _isMobile &&
      _session.phase == ViewerPhase.connected &&
      (_session.info?.canLeave ?? false);

  /// En el celular pregunta cómo dejar la sesión; si no hay qué preguntar,
  /// solo vuelve.
  Future<void> _leave() async {
    if (_leaving) return;
    final navigator = Navigator.of(context);
    if (!_asksOnLeave) return navigator.pop();
    final messenger = ScaffoldMessenger.of(context);
    final hasLogin = _session.info!.hasLogin;
    _typingFocus.unfocus();
    // Desde ya: si la red se corta con la pregunta abierta, reconectar
    // cambiaría la página y se perdería la respuesta.
    _leaving = true;
    final mode = await showLeaveDialog(context, hasLogin: hasLogin);
    if (!mounted) return;
    if (mode == null) return _stay();
    // Sin usuario y contraseña allá, cortar es solo desconectarse.
    if (mode == LeaveMode.lock && !hasLogin) return navigator.pop();
    final done = await _session.leave(mode);
    if (!mounted) return;
    if (!done && mode == LeaveMode.lock) {
      final leaveAnyway = await showLockFailedDialog(context);
      if (!mounted) return;
      if (!leaveAnyway) return _stay();
    }
    navigator.pop();
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(switch (mode) {
            _ when !done => 'Te desconectaste sin confirmación del otro equipo',
            LeaveMode.rest => 'Sesión en reposo',
            LeaveMode.lock =>
              'Sesión cortada. Para volver, usa tu usuario y contraseña',
          }),
        ),
      );
  }

  void _stay() {
    setState(() => _leaving = false);
    if (_session.phase == ViewerPhase.ended) _onEnded();
  }

  // ---- Interfaz ----

  @override
  Widget build(BuildContext context) => Theme(
    // El fondo es siempre negro, sin importar el tema del sistema.
    data: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: Theme.of(context).colorScheme.primary,
        brightness: Brightness.dark,
      ),
    ),
    child: PopScope(
      canPop: !_asksOnLeave && !_leaving,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) unawaited(_leave());
      },
      child: Builder(builder: _page),
    ),
  );

  late ColorScheme _colors;

  Widget _page(BuildContext context) {
    _colors = Theme.of(context).colorScheme;
    final connected = _session.phase == ViewerPhase.connected;
    final bar = _Bar(
      title: _session.info?.name ?? 'Remoto',
      onHide: () => setState(() => _barVisible = false),
      onClose: _leave,
      actions: connected ? _actions() : const [],
    );
    final showBar = _barVisible || !connected;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            if (showBar && !_isMobile) bar,
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: connected ? _screen() : _progress(context),
                  ),
                  if (!showBar)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: IconButton.filledTonal(
                        tooltip: 'Mostrar barra',
                        onPressed: () => setState(() => _barVisible = true),
                        icon: const Icon(Icons.more_horiz),
                      ),
                    ),
                ],
              ),
            ),
            if (_keysVisible && connected) _specialKeys(),
            if (showBar && _isMobile) bar,
          ],
        ),
      ),
    );
  }

  Widget _screen() => LayoutBuilder(
    builder: (context, box) {
      if (_view != box.biggest) {
        _view = box.biggest;
        _clampPan();
      }
      final r = videoRect;
      final cursor = _touch.cursor;
      final problem = _session.info?.problem;
      return ClipRect(
        child: Stack(
          children: [
            // Recibe lo que escribe el teclado en pantalla. Con tamaño real:
            // si mide casi cero, el navegador pierde el cursor tras cada letra.
            SizedBox(
              width: 200,
              height: 60,
              child: Opacity(
                opacity: 0,
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: TextField(
                      controller: _typing,
                      focusNode: _typingFocus,
                      onChanged: _onTyped,
                      autocorrect: false,
                      enableSuggestions: false,
                      maxLines: null,
                      keyboardType: TextInputType.multiline,
                    ),
                  ),
                ),
              ),
            ),
            if (r.isEmpty)
              const Center(child: CircularProgressIndicator())
            else
              Positioned.fromRect(
                rect: r,
                child: RTCVideoView(
                  _session.renderer,
                  filterQuality: FilterQuality.medium,
                ),
              ),
            if (_usingTouch && _touch.trackpad && !r.isEmpty)
              Positioned(
                left: r.left + cursor.dx * r.width,
                top: r.top + cursor.dy * r.height,
                child: const IgnorePointer(child: _Cursor()),
              ),
            Positioned.fill(
              child: Focus(
                focusNode: _focus,
                autofocus: true,
                onKeyEvent: _onKey,
                child: MouseRegion(
                  // El cursor remoto ya se ve en el video.
                  cursor: problem == null
                      ? SystemMouseCursors.none
                      : SystemMouseCursors.basic,
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: _onDown,
                    onPointerMove: (e) => _isTouch(e)
                        ? _touch.move(e.pointer, e.localPosition)
                        : _onMouse(e),
                    onPointerUp: (e) =>
                        _isTouch(e) ? _touch.up(e.pointer) : _onMouse(e),
                    onPointerCancel: (_) => _touch.cancel(),
                    onPointerHover: (e) => _isTouch(e) ? null : _onMouse(e),
                    onPointerSignal: _onSignal,
                    onPointerPanZoomUpdate: (e) => scroll(
                      -e.localPanDelta.dx / 40,
                      -e.localPanDelta.dy / 40,
                    ),
                  ),
                ),
              ),
            ),
            if (problem != null)
              Align(
                alignment: Alignment.topCenter,
                child: IgnorePointer(
                  child: Container(
                    margin: const EdgeInsets.all(12),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: _colors.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Solo puedes mirar. En el otro equipo: $problem',
                      style: TextStyle(color: _colors.onErrorContainer),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );

  Widget _progress(BuildContext context) {
    if (_session.phase == ViewerPhase.login) {
      return LoginForm(
        wrong: _session.loginWrong,
        onSubmit: _session.submitLogin,
        onCancel: () => Navigator.pop(context),
      );
    }
    final failed = _session.phase == ViewerPhase.ended && !_reconnecting;
    final text = switch (_session.phase) {
      ViewerPhase.ended when _reconnecting =>
        'Se perdió la conexión. Reconectando…',
      ViewerPhase.ended => _session.error ?? 'Conexión terminada.',
      ViewerPhase.waiting =>
        'Identidad comprobada. Falta que acepten en el otro equipo.',
      _ => widget.attempt > 0 ? 'Reconectando…' : 'Conectando…',
    };
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (failed)
                const Icon(Icons.link_off, size: 40)
              else
                const CircularProgressIndicator(),
              const SizedBox(height: 20),
              Text(
                text,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 20),
              if (failed)
                FilledButton(
                  onPressed: _retry,
                  child: const Text('Reintentar'),
                ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(failed ? 'Volver' : 'Cancelar'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Cambia esta página por otra con una conexión nueva, aunque haya un menú
  /// abierto encima.
  void _retry({int attempt = 0}) {
    final route = ModalRoute.of(context);
    if (!mounted || route == null) return;
    Navigator.of(context).replace<void>(
      oldRoute: route,
      newRoute: MaterialPageRoute<void>(
        builder: (_) => ViewerPage(
          settings: _settings,
          remember: widget.remember,
          attempt: attempt,
          session: _session.again(),
        ),
      ),
    );
  }

  List<Widget> _actions() {
    final info = _session.info;
    void nav(String a) => _session.send({'t': 'nav', 'a': a});
    return [
      if (info?.os == 'android') ...[
        IconButton(
          tooltip: 'Atrás',
          onPressed: () => nav('back'),
          icon: const Icon(Icons.arrow_back),
        ),
        IconButton(
          tooltip: 'Inicio',
          onPressed: () => nav('home'),
          icon: const Icon(Icons.circle_outlined),
        ),
        IconButton(
          tooltip: 'Recientes',
          onPressed: () => nav('recents'),
          icon: const Icon(Icons.crop_square),
        ),
      ],
      if (_isMobile) ...[
        if (_hardwareMouse)
          const Tooltip(
            message: 'Mouse físico detectado',
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 4),
              child: Icon(Icons.mouse, size: 18, color: Colors.lightGreenAccent),
            ),
          ),
        if (_hardwareKeyboard)
          const Tooltip(
            message: 'Teclado físico detectado',
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 4),
              child: Icon(
                Icons.keyboard_alt_outlined,
                size: 18,
                color: Colors.lightGreenAccent,
              ),
            ),
          ),
        IconButton(
          tooltip: 'Redimensionar vista',
          onPressed: _openViewSizeSheet,
          icon: const Icon(Icons.aspect_ratio),
        ),
        IconButton(
          tooltip: 'Teclado',
          onPressed: _toggleKeyboard,
          icon: const Icon(Icons.keyboard),
        ),
        IconButton(
          tooltip: _touch.trackpad
              ? 'Usar toque directo'
              : 'Usar como panel táctil',
          onPressed: () {
            setState(() => _touch.trackpad = !_touch.trackpad);
            unawaited(_settings.setTrackpadMode(_touch.trackpad));
            _notify(
              _touch.trackpad
                  ? 'Panel táctil: el dedo mueve el cursor'
                  : 'Toque directo: haz clic donde tocas',
            );
          },
          icon: Icon(_touch.trackpad ? Icons.mouse : Icons.touch_app),
        ),
      ],
      IconButton(
        tooltip: 'Teclas especiales',
        isSelected: _keysVisible,
        onPressed: () => setState(() => _keysVisible = !_keysVisible),
        icon: const Icon(Icons.keyboard_command_key),
      ),
      if (info != null && info.monitors.length > 1)
        PopupMenuButton<String>(
          tooltip: 'Cambiar de pantalla',
          icon: const Icon(Icons.monitor),
          initialValue: info.monitor,
          onSelected: (id) => _session.send({'t': 'monitor', 'id': id}),
          itemBuilder: (_) => [
            for (final m in info.monitors)
              PopupMenuItem(value: m.id, child: Text(m.name)),
          ],
        ),
      if (_session.stats case final st?)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Text(
            st.compactLabel,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: _colors.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      PopupMenuButton<VideoQuality>(
        tooltip: 'Calidad de video (${_session.quality.label})',
        icon: Icon(
          _session.quality == VideoQuality.saver
              ? Icons.data_saver_on
              : Icons.tune,
        ),
        initialValue: _session.quality,
        onSelected: (q) {
          _session.setQuality(q);
          unawaited(_settings.setVideoQuality(q));
          _notify('Calidad: ${q.label}');
        },
        itemBuilder: (_) => [
          for (final q in VideoQuality.values)
            PopupMenuItem(
              value: q,
              child: Text(q == _session.quality ? '✓ ${q.label}' : q.label),
            ),
        ],
      ),
      PopupMenuButton<bool>(
        tooltip: 'Portapapeles',
        icon: const Icon(Icons.content_paste),
        onSelected: (send) async {
          if (!send) return _session.send({'t': 'getclip'});
          final ok = await _session.sendClipboard();
          if (mounted) {
            _notify(
              ok
                  ? 'Texto enviado al otro portapapeles'
                  : 'No hay texto para enviar',
            );
          }
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: true, child: Text('Enviar mi portapapeles')),
          PopupMenuItem(value: false, child: Text('Traer el del otro equipo')),
        ],
      ),
    ];
  }

  Widget _specialKeys() {
    final mac = _session.info?.os == 'macOS';
    final modifiers = {
      'Ctrl': hidControl,
      mac ? 'Option' : 'Alt': hidAlt,
      'Shift': hidShift,
      mac ? 'Cmd' : 'Win': hidMeta,
    };
    final keys = {
      'Esc': PhysicalKeyboardKey.escape,
      'Tab': PhysicalKeyboardKey.tab,
      'Supr': PhysicalKeyboardKey.delete,
      '←': PhysicalKeyboardKey.arrowLeft,
      '↑': PhysicalKeyboardKey.arrowUp,
      '↓': PhysicalKeyboardKey.arrowDown,
      '→': PhysicalKeyboardKey.arrowRight,
      'Inicio': PhysicalKeyboardKey.home,
      'Fin': PhysicalKeyboardKey.end,
      'Re Pág': PhysicalKeyboardKey.pageUp,
      'Av Pág': PhysicalKeyboardKey.pageDown,
      'F1': PhysicalKeyboardKey.f1,
      'F2': PhysicalKeyboardKey.f2,
      'F3': PhysicalKeyboardKey.f3,
      'F4': PhysicalKeyboardKey.f4,
      'F5': PhysicalKeyboardKey.f5,
      'F11': PhysicalKeyboardKey.f11,
      'F12': PhysicalKeyboardKey.f12,
    };
    return Material(
      color: _colors.surfaceContainer,
      child: SizedBox(
        height: 48,
        // Sin foco propio: no debe quitárselo al teclado.
        child: ExcludeFocus(
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            children: [
              for (final MapEntry(key: label, value: hid) in modifiers.entries)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: FilterChip(
                    label: Text(label),
                    showCheckmark: false,
                    selected: _keys.sticky.contains(hid),
                    onSelected: (on) => setState(() {
                      on ? _keys.sticky.add(hid) : _keys.sticky.remove(hid);
                    }),
                  ),
                ),
              for (final MapEntry(key: label, value: k) in keys.entries)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ActionChip(
                    label: Text(label),
                    onPressed: () => setState(() => _keys.tap(k.usbHidUsage)),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _openViewSizeSheet() {
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, setModalState) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Tamaño de vista (${(_zoom * 100).round()}%)',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          _resetView();
                          setModalState(() {});
                        },
                        child: const Text('Restablecer'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SegmentedButton<ViewFitMode>(
                    segments: [
                      for (final m in ViewFitMode.values)
                        ButtonSegment(value: m, label: Text(m.label)),
                    ],
                    selected: {_fitMode},
                    onSelectionChanged: (s) {
                      _setFitMode(s.first);
                      setModalState(() {});
                    },
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Text('50%'),
                      Expanded(
                        child: Slider(
                          value: _zoom.clamp(minViewZoom, 3.0),
                          min: minViewZoom,
                          max: 3.0,
                          divisions: 25,
                          label: '${(_zoom * 100).round()}%',
                          onChanged: (v) {
                            _setZoom(v);
                            setModalState(() {});
                          },
                        ),
                      ),
                      const Text('300%'),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({
    required this.title,
    required this.actions,
    required this.onHide,
    required this.onClose,
  });

  final String title;
  final List<Widget> actions;
  final VoidCallback onHide, onClose;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainer,
    child: SizedBox(
      height: 48,
      child: ExcludeFocus(
        child: Row(
          children: [
            const SizedBox(width: 12),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width / 3,
              ),
              child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: 12),
            // En pantallas angostas las acciones se desplazan.
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  reverse: true,
                  child: Row(children: actions),
                ),
              ),
            ),
            if (actions.isNotEmpty)
              IconButton(
                tooltip: 'Ocultar barra',
                onPressed: onHide,
                icon: const Icon(Icons.fullscreen),
              ),
            IconButton(
              tooltip: 'Desconectar',
              onPressed: onClose,
              color: Theme.of(context).colorScheme.error,
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Puntero compacto estilo escritorio (punta exacta en 0,0) para modo táctil.
class _Cursor extends StatelessWidget {
  const _Cursor();

  @override
  Widget build(BuildContext context) =>
      const SizedBox(width: 12, height: 17, child: CustomPaint(painter: _ArrowPainter()));
}

class _ArrowPainter extends CustomPainter {
  const _ArrowPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(0, h * 0.82)
      ..lineTo(w * 0.28, h * 0.62)
      ..lineTo(w * 0.50, h * 0.96)
      ..lineTo(w * 0.66, h * 0.89)
      ..lineTo(w * 0.44, h * 0.56)
      ..lineTo(w * 0.86, h * 0.56)
      ..close();

    canvas
      ..drawShadow(path, Colors.black.withValues(alpha: 0.7), 1.5, false)
      ..drawPath(path, Paint()..color = Colors.white)
      ..drawPath(
        path,
        Paint()
          ..color = Colors.black
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..strokeJoin = StrokeJoin.round,
      );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
