import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart' hide Path;

import '../data/storage.dart';

/// Маленькая копия контура участка (для списков).
class FieldThumb extends StatelessWidget {
  final FieldRecord record;
  final double size;
  final bool dimmed;
  const FieldThumb(this.record, {super.key, this.size = 44, this.dimmed = false});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Opacity(
      opacity: dimmed ? .4 : 1,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: .55),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: .6)),
        ),
        padding: const EdgeInsets.all(4),
        child: CustomPaint(painter: _ThumbPainter.of(record)),
      ),
    );
  }
}

class _ThumbPainter extends CustomPainter {
  final String key;
  final MeasureType type;
  final List<List<LatLng>> rings; // внешние контуры
  final List<List<LatLng>> holes;
  final Color color;

  _ThumbPainter(this.key, this.type, this.rings, this.holes, this.color);

  // кэш по id+дате изменения: список не пересобирает фигуры при прокрутке
  static final Map<String, _ThumbPainter> _cache = {};

  factory _ThumbPainter.of(FieldRecord r) {
    final k = '${r.id}_${r.updated.microsecondsSinceEpoch}_${r.color}_${r.points.length}';
    final hit = _cache[k];
    if (hit != null) return hit;
    if (_cache.length > 600) _cache.clear();
    return _cache[k] = _ThumbPainter(
      k,
      r.type,
      [r.points, ...r.parts.map((p) => p.outer)],
      [...r.holes, ...r.parts.expand((p) => p.holes)],
      Color(r.color),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final all = rings.expand((e) => e).toList();
    if (all.isEmpty) return;
    if (type == MeasureType.poi || all.length == 1) {
      final c = size.center(Offset.zero);
      canvas.drawCircle(c, size.shortestSide * .28, Paint()..color = color);
      canvas.drawCircle(c, size.shortestSide * .28, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Colors.black54);
      return;
    }
    var minX = double.infinity, maxX = -double.infinity, minY = double.infinity, maxY = -double.infinity;
    final k = math.cos(all.first.latitude * math.pi / 180);
    for (final p in all) {
      final x = p.longitude * k, y = -p.latitude;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }
    final w = math.max(maxX - minX, 1e-12), h = math.max(maxY - minY, 1e-12);
    final sc = math.min(size.width / w, size.height / h);
    final ox = (size.width - w * sc) / 2, oy = (size.height - h * sc) / 2;
    Offset o(LatLng p) => Offset(ox + (p.longitude * k - minX) * sc, oy + (-p.latitude - minY) * sc);

    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeJoin = StrokeJoin.round
      ..color = Color.lerp(color, Colors.black, .35)!;
    if (type == MeasureType.distance) {
      final path = Path()..addPolygon(rings.first.map(o).toList(), false);
      stroke
        ..strokeWidth = 2.2
        ..color = color;
      canvas.drawPath(path, stroke);
      return;
    }
    final path = Path()..fillType = PathFillType.evenOdd;
    for (final r in rings) {
      if (r.length >= 3) path.addPolygon(r.map(o).toList(), true);
    }
    for (final hl in holes) {
      if (hl.length >= 3) path.addPolygon(hl.map(o).toList(), true);
    }
    canvas.drawPath(path, Paint()..color = color.withValues(alpha: .55));
    canvas.drawPath(path, stroke);
  }

  @override
  bool shouldRepaint(_ThumbPainter old) => old.key != key;
}
