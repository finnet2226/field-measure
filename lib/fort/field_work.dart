import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../data/storage.dart';
import '../geo/geom_ops.dart';
import '../geo/poly.dart';
import 'fort_client.dart';

/// Работа одной техники на одном поле по треку Fort Monitor.
class FieldWork {
  final String fieldId, fieldName;
  final double fieldM2;
  final DateTime from, to;
  final double coveredM2; // обработано внутри поля
  final double overlapM2; // повторные проходы (перекрытия)
  final double distanceM; // пробег по полю
  final List<Shape> coverage; // полосы обработки (для карты)
  final List<List<LatLng>> passes; // проходы
  FieldWork(this.fieldId, this.fieldName, this.fieldM2, this.from, this.to, this.coveredM2, this.overlapM2, this.distanceM,
      this.coverage, this.passes);

  double get pct => fieldM2 <= 0 ? 0 : (coveredM2 / fieldM2 * 100).clamp(0, 100).toDouble();
  double get skippedM2 => math.max(0.0, fieldM2 - coveredM2);
}

const _dist = Distance();

double _bearing(LatLng a, LatLng b) => _dist.bearing(a, b);

/// Разбивает трек на проходы: точки внутри поля, разрывы по выезду/паузе, разрезы на разворотах.
List<List<LatLng>> _passes(List<FortPoint> pts, bool Function(LatLng) inside) {
  final out = <List<LatLng>>[];
  var cur = <LatLng>[];
  DateTime? lastT;
  void flush() {
    if (cur.length >= 2) out.add(cur);
    cur = <LatLng>[];
  }

  for (final p in pts) {
    final moving = (p.speed ?? 5) > 1;
    if (!moving || !inside(p.p)) {
      flush();
      lastT = null;
      continue;
    }
    if (lastT != null && p.time.difference(lastT).inMinutes > 3) flush();
    lastT = p.time;
    if (cur.length >= 2) {
      final b1 = _bearing(cur[cur.length - 2], cur.last);
      final b2 = _bearing(cur.last, p.p);
      var d = (b2 - b1).abs() % 360;
      if (d > 180) d = 360 - d;
      // разворот — новый проход (иначе перекрытия внутри одного буфера не видны)
      if (d > 100 && _dist(cur.last, p.p) > 0.5) {
        final last = cur.last;
        flush();
        cur.add(last);
      }
    }
    cur.add(p.p);
  }
  flush();
  return out;
}

/// Расчёт работы техники по полям. Тяжёлая геометрия — вызывать в отдельном изоляте.
List<FieldWork> computeFieldWork(List<FortPoint> track, List<FieldRecord> fields, double width) {
  if (track.length < 2) return [];
  var w0 = 180.0, s0 = 90.0, e0 = -180.0, n0 = -90.0;
  for (final p in track) {
    w0 = math.min(w0, p.p.longitude);
    e0 = math.max(e0, p.p.longitude);
    s0 = math.min(s0, p.p.latitude);
    n0 = math.max(n0, p.p.latitude);
  }
  final res = <FieldWork>[];
  for (final f in fields) {
    final pts = f.allParts.expand((x) => x.outer).toList();
    if (pts.isEmpty) continue;
    final fw = pts.map((p) => p.longitude).reduce(math.min), fe = pts.map((p) => p.longitude).reduce(math.max);
    final fs = pts.map((p) => p.latitude).reduce(math.min), fn = pts.map((p) => p.latitude).reduce(math.max);
    if (fe < w0 || fw > e0 || fn < s0 || fs > n0) continue;
    bool inside(LatLng p) =>
        p.longitude >= fw && p.longitude <= fe && p.latitude >= fs && p.latitude <= fn &&
        f.allParts.any((x) => pointInField(p, x.outer, x.holes));
    final inPts = track.where((p) => inside(p.p)).toList();
    if (inPts.length < 8) continue;
    final passes = _passes(track, inside);
    if (passes.isEmpty) continue;
    var dist = 0.0;
    final bufs = <Shape>[];
    for (final ps in passes) {
      for (var i = 1; i < ps.length; i++) {
        dist += _dist(ps[i - 1], ps[i]);
      }
      // длинные проходы режем кусками — буфер быстрее и надёжнее
      for (var i = 0; i + 1 < ps.length; i += 150) {
        final part = ps.sublist(i, math.min(ps.length, i + 151));
        if (part.length >= 2) bufs.addAll(coverage(part, width));
      }
    }
    if (dist < width * 3) continue;
    final sumPasses = sumArea(bufs);
    final union = unionAll(bufs);
    final unionArea = sumArea(union);
    // обработано внутри поля = Σ пересечений частей поля с объединением полос
    var covered = 0.0;
    for (final part in f.allParts) {
      final fp = Shape(part.outer, part.holes);
      for (final u in union) {
        covered += intersectionArea(fp, u);
      }
    }
    covered = math.min(covered, f.area);
    res.add(FieldWork(
      f.id,
      f.name,
      f.area,
      inPts.first.time,
      inPts.last.time,
      covered,
      math.max(0.0, sumPasses - unionArea),
      dist,
      union,
      passes,
    ));
  }
  res.sort((a, b) => a.from.compareTo(b.from));
  return res;
}
