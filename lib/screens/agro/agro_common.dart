import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;

import '../../data/crops.dart';
import '../../data/storage.dart';
import '../../map/layers.dart';
import '../../map/shifted_layer.dart';

/// Поля (площадные, не в архиве) выбранного сезона.
Future<List<FieldRecord>> seasonFields(String season, {bool includeArchived = false}) async {
  final all = await FieldStore.load();
  final list = all
      .where((f) => f.type == MeasureType.area && !f.isStrip && (includeArchived || !f.archived) && f.season == season)
      .toList()
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return list;
}

/// Все сезоны, в которых есть поля.
Future<List<String>> allSeasons() async {
  final all = await FieldStore.load();
  final s = all.where((f) => f.type == MeasureType.area).map((f) => f.season).where((x) => x.isNotEmpty).toSet().toList()
    ..sort();
  return s;
}

double haOf(FieldRecord f) => f.area / 10000;

String fmtHa(double ha) => '${ha.toStringAsFixed(ha >= 100 ? 1 : 2)} га';

String dmy(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';

String dm(DateTime d) => '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}';

double? parseNum(String s) => double.tryParse(s.trim().replaceAll(' ', '').replaceAll(',', '.'));

Color cropColor(String crop) => Color(cropByName(crop)?.color ?? 0xFF9E9E9E);

/// Выбор поля из списка.
Future<FieldRecord?> pickField(BuildContext context, List<FieldRecord> fields, {String title = 'Поле'}) {
  return showModalBottomSheet<FieldRecord>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) {
      var q = '';
      return StatefulBuilder(
        builder: (ctx, setS) {
          final list = fields.where((f) => q.isEmpty || f.name.toLowerCase().contains(q) || f.crop.toLowerCase().contains(q)).toList();
          return SizedBox(
            height: MediaQuery.of(ctx).size.height * .75,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  decoration: InputDecoration(labelText: title, prefixIcon: const Icon(Icons.search)),
                  onChanged: (v) => setS(() => q = v.toLowerCase().trim()),
                ),
              ),
              Expanded(
                child: list.isEmpty
                    ? const Center(child: Text('Нет полей в этом сезоне'))
                    : ListView(children: [
                        for (final f in list)
                          ListTile(
                            leading: CircleAvatar(backgroundColor: Color(f.color), radius: 10),
                            title: Text(f.name),
                            subtitle: Text([fmtHa(haOf(f)), if (f.crop.isNotEmpty) f.crop, if (f.group.isNotEmpty) f.group].join(' · ')),
                            onTap: () => Navigator.pop(ctx, f),
                          ),
                      ]),
              ),
            ]),
          );
        },
      );
    },
  );
}

/// Небольшая карта с подложкой из настроек (с учётом калибровки снимков).
class MiniMap extends StatelessWidget {
  final AppSettings settings;
  final List<LatLng> fit;
  final List<Widget> layers;
  final double height;
  final bool interactive;
  const MiniMap({
    super.key,
    required this.settings,
    required this.fit,
    this.layers = const [],
    this.height = 260,
    this.interactive = true,
  });

  @override
  Widget build(BuildContext context) {
    final s = settings;
    final off = s.layerOffsets['base${s.baseMap}'];
    return SizedBox(
      height: height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: FlutterMap(
          options: MapOptions(
            initialCameraFit: fit.length < 2
                ? null
                : CameraFit.bounds(bounds: LatLngBounds.fromPoints(fit), padding: const EdgeInsets.all(20)),
            initialCenter: fit.isEmpty ? const LatLng(51.16, 71.43) : fit.first,
            initialZoom: 15,
            interactionOptions: InteractionOptions(
              flags: interactive ? InteractiveFlag.all & ~InteractiveFlag.rotate : InteractiveFlag.none,
            ),
          ),
          children: [
            for (final l in activeLayers(s).base)
              off == null ? l.layer : ShiftedLayer(east: off[0], north: off[1], child: l.layer),
            ...layers,
          ],
        ),
      ),
    );
  }
}

/// Контур поля для мини-карты.
PolygonLayer fieldOutline(FieldRecord f, {Color color = Colors.white, Color? fill}) => PolygonLayer(polygons: [
      for (final p in f.allParts)
        Polygon(
          points: p.outer,
          holePointsList: p.holes.isEmpty ? null : p.holes,
          color: fill ?? Colors.transparent,
          borderColor: color,
          borderStrokeWidth: 2.5,
        ),
    ]);

/// Простой линейный график (NDVI, температуры).
class LineChart extends StatelessWidget {
  final List<(DateTime, double)> points;
  final double? minY, maxY;
  final Color color;
  final double height;
  final String Function(double)? fmtY;
  final int? selected;
  final void Function(int)? onTap;
  const LineChart({
    super.key,
    required this.points,
    this.minY,
    this.maxY,
    this.color = const Color(0xFF4CAF50),
    this.height = 180,
    this.fmtY,
    this.selected,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fg = Theme.of(context).colorScheme.onSurface;
    return SizedBox(
      height: height,
      child: LayoutBuilder(builder: (ctx, c) {
        return GestureDetector(
          onTapUp: onTap == null || points.isEmpty
              ? null
              : (d) {
                  final p = _ChartPainter(points, minY, maxY, color, fg, fmtY, selected);
                  final i = p.nearest(Size(c.maxWidth, height), d.localPosition);
                  if (i != null) onTap!(i);
                },
          child: CustomPaint(
            size: Size(c.maxWidth, height),
            painter: _ChartPainter(points, minY, maxY, color, fg, fmtY, selected),
          ),
        );
      }),
    );
  }
}

class _ChartPainter extends CustomPainter {
  final List<(DateTime, double)> pts;
  final double? minY, maxY;
  final Color color, fg;
  final String Function(double)? fmtY;
  final int? sel;
  _ChartPainter(this.pts, this.minY, this.maxY, this.color, this.fg, this.fmtY, this.sel);

  static const _l = 36.0, _b = 20.0, _t = 8.0, _r = 8.0;

  // диапазон осей считается один раз на отрисовку, а не для каждой точки
  late final (double, double, int, int) _rng = _range();

  (double, double, int, int) _range() {
    var lo = minY ?? double.infinity, hi = maxY ?? -double.infinity;
    if (minY == null || maxY == null) {
      for (final p in pts) {
        if (minY == null && p.$2 < lo) lo = p.$2;
        if (maxY == null && p.$2 > hi) hi = p.$2;
      }
    }
    if (!lo.isFinite || !hi.isFinite || hi - lo < 1e-9) {
      lo = (lo.isFinite ? lo : 0.0) - 1;
      hi = (hi.isFinite ? hi : 0.0) + 1;
    }
    final t0 = pts.isEmpty ? 0 : pts.first.$1.millisecondsSinceEpoch;
    final t1 = pts.isEmpty ? 1 : pts.last.$1.millisecondsSinceEpoch;
    return (lo, hi, t0, t1 == t0 ? t0 + 1 : t1);
  }

  Offset _pos(Size s, int i) {
    final (lo, hi, t0, t1) = _rng;
    final x = _l + (s.width - _l - _r) * (pts[i].$1.millisecondsSinceEpoch - t0) / (t1 - t0);
    final y = _t + (s.height - _t - _b) * (1 - (pts[i].$2 - lo) / (hi - lo));
    return Offset(x, y);
  }

  int? nearest(Size s, Offset p) {
    int? best;
    var bd = 1e9;
    for (var i = 0; i < pts.length; i++) {
      final d = (_pos(s, i) - p).distance;
      if (d < bd) {
        bd = d;
        best = i;
      }
    }
    return bd < 40 ? best : null;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final (lo, hi, _, _) = _rng;
    final grid = Paint()
      ..color = fg.withValues(alpha: .15)
      ..strokeWidth = 1;
    final tp = TextPainter(textDirection: TextDirection.ltr);
    for (var k = 0; k <= 4; k++) {
      final v = lo + (hi - lo) * k / 4;
      final y = _t + (size.height - _t - _b) * (1 - k / 4);
      canvas.drawLine(Offset(_l, y), Offset(size.width - _r, y), grid);
      tp.text = TextSpan(text: fmtY?.call(v) ?? v.toStringAsFixed(2), style: TextStyle(color: fg.withValues(alpha: .7), fontSize: 10));
      tp.layout();
      tp.paint(canvas, Offset(0, y - tp.height / 2));
    }
    if (pts.isEmpty) return;
    // подписи месяцев
    final months = <int>{};
    for (var i = 0; i < pts.length; i++) {
      final m = pts[i].$1.month + pts[i].$1.year * 12;
      if (months.add(m)) {
        const names = ['янв', 'фев', 'мар', 'апр', 'май', 'июн', 'июл', 'авг', 'сен', 'окт', 'ноя', 'дек'];
        tp.text = TextSpan(text: names[pts[i].$1.month - 1], style: TextStyle(color: fg.withValues(alpha: .7), fontSize: 10));
        tp.layout();
        tp.paint(canvas, Offset(_pos(size, i).dx - tp.width / 2, size.height - _b + 4));
      }
    }
    final path = Path();
    for (var i = 0; i < pts.length; i++) {
      final o = _pos(size, i);
      if (i == 0) {
        path.moveTo(o.dx, o.dy);
      } else {
        path.lineTo(o.dx, o.dy);
      }
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5);
    for (var i = 0; i < pts.length; i++) {
      final o = _pos(size, i);
      canvas.drawCircle(o, i == sel ? 6 : 3.5, Paint()..color = i == sel ? Colors.orange : color);
    }
  }

  @override
  bool shouldRepaint(covariant _ChartPainter old) => true;
}
