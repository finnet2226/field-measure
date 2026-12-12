import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

/// Контур с вырезами (несколько частей).
class Rings {
  final List<List<LatLng>> outers;
  final List<List<LatLng>> holes;
  const Rings(this.outers, [this.holes = const []]);
}

/// Слой «A минус B»: закрашивает ту часть A, которая не входит в B
/// (например, поле за границей кадастрового участка). Вычитание делает движок рисования.
class DifferenceLayer extends StatelessWidget {
  final Rings a, b;
  final Color color;
  final Color? border;
  const DifferenceLayer({super.key, required this.a, required this.b, required this.color, this.border});

  @override
  Widget build(BuildContext context) {
    final cam = MapCamera.of(context);
    return MobileLayerTransformer(
      child: CustomPaint(size: Size.infinite, painter: _DiffPainter(cam, a, b, color, border)),
    );
  }
}

class _DiffPainter extends CustomPainter {
  final MapCamera cam;
  final Rings a, b;
  final Color color;
  final Color? border;
  _DiffPainter(this.cam, this.a, this.b, this.color, this.border);

  ui.Path _path(Rings r) {
    final p = ui.Path()..fillType = ui.PathFillType.evenOdd;
    for (final ring in [...r.outers, ...r.holes]) {
      if (ring.length < 3) continue;
      p.addPolygon([for (final ll in ring) cam.getOffsetFromOrigin(ll)], true);
    }
    return p;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final pa = _path(a);
    final pb = _path(b);
    final d = ui.Path.combine(ui.PathOperation.difference, pa, pb);
    canvas.drawPath(d, Paint()..color = color);
    if (border != null) {
      canvas.drawPath(
          d,
          Paint()
            ..color = border!
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5);
    }
  }

  @override
  bool shouldRepaint(covariant _DiffPainter old) => true;
}
