import 'package:flutter/painting.dart';

/// Cómo se ajusta la proyección remota dentro de la pantalla del visor.
enum ViewFitMode {
  /// Mantiene proporción y muestra toda la pantalla remota.
  contain('Ajustar', BoxFit.contain),

  /// Mantiene proporción llenando todo el espacio (puede recortar bordes).
  cover('Llenar', BoxFit.cover),

  /// Ocupa todo el ancho y alto disponibles (permite estirar la vista).
  fill('Estirar', BoxFit.fill);

  const ViewFitMode(this.label, this.boxFit);
  final String label;
  final BoxFit boxFit;
}

/// Rango permitido de escala libre de la proyección.
const double minViewZoom = 0.5;
const double maxViewZoom = 6.0;

/// Calcula el rectángulo donde se dibuja el video remoto según el modo de
/// ajuste, el zoom elegido y el desplazamiento actual.
Rect computeVideoRect({
  required double videoWidth,
  required double videoHeight,
  required int rotation,
  required Size viewport,
  required ViewFitMode fitMode,
  required double zoom,
  required Offset pan,
}) {
  final sideways = rotation % 180 != 0;
  final w = sideways ? videoHeight : videoWidth;
  final h = sideways ? videoWidth : videoHeight;
  if (w <= 0 || h <= 0 || viewport.isEmpty) return Rect.zero;
  final Size fitted;
  switch (fitMode) {
    case ViewFitMode.contain:
      fitted = applyBoxFit(BoxFit.contain, Size(w, h), viewport).destination;
    case ViewFitMode.cover:
      final sx = viewport.width / w;
      final sy = viewport.height / h;
      final scale = sx > sy ? sx : sy;
      fitted = Size(w * scale, h * scale);
    case ViewFitMode.fill:
      fitted = viewport;
  }
  return Rect.fromCenter(
    center: viewport.center(pan),
    width: fitted.width * zoom,
    height: fitted.height * zoom,
  );
}

/// Limita el desplazamiento para que la proyección no se pierda fuera de vista.
Offset clampViewPan({
  required Rect videoRect,
  required Size viewport,
  required Offset pan,
}) {
  final mx = ((videoRect.width - viewport.width) / 2).clamp(0, double.infinity);
  final my = ((videoRect.height - viewport.height) / 2).clamp(
    0,
    double.infinity,
  );
  return Offset(
    pan.dx.clamp(-mx, mx).toDouble(),
    pan.dy.clamp(-my, my).toDouble(),
  );
}
