import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// Локальная плоская проекция (метры) вокруг точки — для полей до ~10 км.
class LocalProj {
  final double lat0, lon0, mx, my;

  factory LocalProj(LatLng origin) {
    const a = 6378137.0, f = 1 / 298.257223563;
    final e2 = f * (2 - f);
    final phi = origin.latitude * math.pi / 180;
    final s = math.sin(phi);
    final w = 1 - e2 * s * s;
    final n = a / math.sqrt(w); // радиус первого вертикала
    final m = a * (1 - e2) / (w * math.sqrt(w)); // меридиональный радиус
    return LocalProj._(origin.latitude, origin.longitude, n * math.cos(phi) * math.pi / 180,
        m * math.pi / 180);
  }

  LocalProj._(this.lat0, this.lon0, this.mx, this.my);

  math.Point<double> fwd(LatLng p) =>
      math.Point((p.longitude - lon0) * mx, (p.latitude - lat0) * my);

  LatLng inv(math.Point<double> q) => LatLng(lat0 + q.y / my, lon0 + q.x / mx);
}

/// Азимут (град. от севера по часовой) самой длинной стороны полигона.
double longestEdgeBearing(List<LatLng> pts) {
  final pr = LocalProj(pts.first);
  final xy = pts.map(pr.fwd).toList();
  var best = -1.0, bearing = 0.0;
  for (var i = 0; i < xy.length; i++) {
    final a = xy[i], b = xy[(i + 1) % xy.length];
    final d = a.distanceTo(b);
    if (d > best) {
      best = d;
      bearing = math.atan2(b.x - a.x, b.y - a.y) * 180 / math.pi;
    }
  }
  return (bearing + 360) % 180;
}

/// Отсечение полигона полуплоскостью s(p) >= c (Сазерленд — Ходжман).
List<math.Point<double>> _clip(
    List<math.Point<double>> poly, double Function(math.Point<double>) s, double c, bool keepGreater) {
  final out = <math.Point<double>>[];
  if (poly.isEmpty) return out;
  bool inside(math.Point<double> p) => keepGreater ? s(p) >= c : s(p) <= c;
  for (var i = 0; i < poly.length; i++) {
    final cur = poly[i], prev = poly[(i + poly.length - 1) % poly.length];
    final ci = inside(cur), pi = inside(prev);
    if (ci != pi) {
      final sp = s(prev), sc = s(cur);
      final t = (c - sp) / (sc - sp);
      out.add(math.Point(prev.x + (cur.x - prev.x) * t, prev.y + (cur.y - prev.y) * t));
    }
    if (ci) out.add(cur);
  }
  return out;
}

double _area(List<math.Point<double>> p) {
  var s = 0.0;
  for (var i = 0; i < p.length; i++) {
    final a = p[i], b = p[(i + 1) % p.length];
    s += a.x * b.y - b.x * a.y;
  }
  return s.abs() / 2;
}

/// Делит поле на полосы (загонки) шириной [width] м, вытянутые по азимуту [bearingDeg].
List<List<LatLng>> splitIntoStrips(List<LatLng> pts, double width, double bearingDeg) {
  if (pts.length < 3 || width <= 0) return [];
  final pr = LocalProj(pts.first);
  final xy = pts.map(pr.fwd).toList();
  final b = bearingDeg * math.pi / 180;
  // нормаль к направлению полос
  final nx = math.cos(b), ny = -math.sin(b);
  double s(math.Point<double> p) => p.x * nx + p.y * ny;
  final ss = xy.map(s).toList();
  final sMin = ss.reduce(math.min), sMax = ss.reduce(math.max);
  final res = <List<LatLng>>[];
  for (var c = sMin; c < sMax - 1e-6; c += width) {
    var part = _clip(xy, s, c, true);
    part = _clip(part, s, c + width, false);
    if (part.length < 3 || _area(part) < 1) continue;
    final ll = <LatLng>[];
    for (final q in part) {
      final p = pr.inv(q);
      if (ll.isEmpty || ll.last.latitude != p.latitude || ll.last.longitude != p.longitude) ll.add(p);
    }
    res.add(ll);
  }
  return res;
}
