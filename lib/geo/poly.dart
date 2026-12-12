import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import 'split.dart';

/// Точка внутри многоугольника (лучевой метод).
bool pointInPolygon(LatLng p, List<LatLng> poly) {
  var c = false;
  for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    final a = poly[i], b = poly[j];
    if ((a.latitude > p.latitude) != (b.latitude > p.latitude) &&
        p.longitude <
            (b.longitude - a.longitude) * (p.latitude - a.latitude) / (b.latitude - a.latitude) + a.longitude) {
      c = !c;
    }
  }
  return c;
}

/// Точка в поле с учётом вырезов.
bool pointInField(LatLng p, List<LatLng> outer, List<List<LatLng>> holes) =>
    pointInPolygon(p, outer) && !holes.any((h) => pointInPolygon(p, h));

/// Метров в одном пикселе карты на данном масштабе.
double metersPerPixel(double lat, double zoom) =>
    156543.03392 * math.cos(lat * math.pi / 180) / math.pow(2, zoom);

double _segDist(math.Point<double> p, math.Point<double> a, math.Point<double> b) {
  final dx = b.x - a.x, dy = b.y - a.y;
  final l2 = dx * dx + dy * dy;
  var t = l2 == 0 ? 0.0 : ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2;
  t = t.clamp(0.0, 1.0);
  final q = math.Point(a.x + dx * t, a.y + dy * t);
  return p.distanceTo(q);
}

/// Кратчайшее расстояние от точки до границы контура (м) и ближайшая точка на ней.
(double, LatLng) distanceToBoundary(LatLng p, List<LatLng> ring, {bool closed = true}) {
  final pr = LocalProj(p);
  final pp = pr.fwd(p);
  final xy = ring.map(pr.fwd).toList();
  var best = double.infinity;
  var bestPt = ring.first;
  final n = closed ? xy.length : xy.length - 1;
  for (var i = 0; i < n; i++) {
    final a = xy[i], b = xy[(i + 1) % xy.length];
    final d = _segDist(pp, a, b);
    if (d < best) {
      best = d;
      final dx = b.x - a.x, dy = b.y - a.y;
      final l2 = dx * dx + dy * dy;
      final t = l2 == 0 ? 0.0 : (((pp.x - a.x) * dx + (pp.y - a.y) * dy) / l2).clamp(0.0, 1.0);
      bestPt = pr.inv(math.Point(a.x + dx * t, a.y + dy * t));
    }
  }
  return (best, bestPt);
}

/// Места самопересечения контура (пустой список — контур корректный).
List<LatLng> selfIntersections(List<LatLng> ring) {
  if (ring.length < 4) return [];
  final pr = LocalProj(ring.first);
  final xy = ring.map(pr.fwd).toList();
  final n = xy.length;
  final out = <LatLng>[];
  for (var i = 0; i < n; i++) {
    final a1 = xy[i], a2 = xy[(i + 1) % n];
    for (var j = i + 1; j < n; j++) {
      if (j == i || (j + 1) % n == i || (i + 1) % n == j) continue; // соседние стороны
      final b1 = xy[j], b2 = xy[(j + 1) % n];
      final d = (a2.x - a1.x) * (b2.y - b1.y) - (a2.y - a1.y) * (b2.x - b1.x);
      if (d.abs() < 1e-12) continue;
      final t = ((b1.x - a1.x) * (b2.y - b1.y) - (b1.y - a1.y) * (b2.x - b1.x)) / d;
      final u = ((b1.x - a1.x) * (a2.y - a1.y) - (b1.y - a1.y) * (a2.x - a1.x)) / d;
      if (t > 1e-9 && t < 1 - 1e-9 && u > 1e-9 && u < 1 - 1e-9) {
        out.add(pr.inv(math.Point(a1.x + (a2.x - a1.x) * t, a1.y + (a2.y - a1.y) * t)));
      }
    }
  }
  return out;
}

/// Привязка к ближайшей вершине из [candidates] в пределах [maxMeters].
LatLng? snapTo(LatLng p, Iterable<LatLng> candidates, double maxMeters) {
  const d = Distance();
  LatLng? best;
  var bestD = maxMeters;
  for (final c in candidates) {
    final dd = d(p, c);
    if (dd < bestD) {
      bestD = dd;
      best = c;
    }
  }
  return best;
}

/// Линии штриховки внутри поля (для отображения). [kind]: 2 «/», 3 «\», 4 сетка, 5 «|», 6 «—».
List<List<LatLng>> hatchLines(List<LatLng> outer, List<List<LatLng>> holes, int kind) {
  if (outer.length < 3 || kind < 2) return [];
  final angles = switch (kind) {
    2 => [45.0],
    3 => [135.0],
    4 => [45.0, 135.0],
    5 => [0.0],
    _ => [90.0],
  };
  final pr = LocalProj(outer.first);
  final rings = [outer, ...holes].map((r) => r.map(pr.fwd).toList()).toList();
  var minX = double.infinity, maxX = -double.infinity, minY = double.infinity, maxY = -double.infinity;
  for (final q in rings.first) {
    minX = math.min(minX, q.x);
    maxX = math.max(maxX, q.x);
    minY = math.min(minY, q.y);
    maxY = math.max(maxY, q.y);
  }
  final diag = math.sqrt(math.pow(maxX - minX, 2) + math.pow(maxY - minY, 2));
  final step = math.max(diag / 28, 4.0);
  final out = <List<LatLng>>[];
  for (final ang in angles) {
    // направление штриха (азимут) и нормаль
    final a = ang * math.pi / 180;
    final dx = math.sin(a), dy = math.cos(a);
    final nx = dy, ny = -dx;
    double sOf(math.Point<double> p) => p.x * nx + p.y * ny;
    double tOf(math.Point<double> p) => p.x * dx + p.y * dy;
    final ss = rings.first.map(sOf).toList();
    final s0 = ss.reduce(math.min), s1 = ss.reduce(math.max);
    for (var s = s0 + step / 2; s < s1; s += step) {
      final ts = <double>[];
      for (final r in rings) {
        for (var i = 0; i < r.length; i++) {
          final p = r[i], q = r[(i + 1) % r.length];
          final sp = sOf(p), sq = sOf(q);
          if ((sp - s) * (sq - s) < 0) {
            final k = (s - sp) / (sq - sp);
            ts.add(tOf(p) + (tOf(q) - tOf(p)) * k);
          }
        }
      }
      ts.sort();
      for (var i = 0; i + 1 < ts.length; i += 2) {
        LatLng at(double t) => pr.inv(math.Point(s * nx + t * dx, s * ny + t * dy));
        out.add([at(ts[i]), at(ts[i + 1])]);
      }
    }
  }
  return out;
}
