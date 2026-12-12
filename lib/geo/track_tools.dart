import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import 'split.dart';

const _d = Distance();

double _median(List<double> v) {
  if (v.isEmpty) return 0;
  final s = [...v]..sort();
  return s[s.length ~/ 2];
}

/// Удаление выбросов: точка, далеко «выпрыгнувшая» и вернувшаяся назад.
List<LatLng> removeSpikes(List<LatLng> pts, {required bool closed}) {
  var cur = List<LatLng>.of(pts);
  for (var pass = 0; pass < 3; pass++) {
    final n = cur.length;
    if (n < 4) break;
    final steps = [for (var i = 0; i < n - 1; i++) _d(cur[i], cur[i + 1])];
    final m = math.max(_median(steps), 0.5);
    final keep = <LatLng>[];
    var removed = 0;
    for (var i = 0; i < n; i++) {
      final hasPrev = i > 0 || closed, hasNext = i < n - 1 || closed;
      if (!hasPrev || !hasNext) {
        keep.add(cur[i]);
        continue;
      }
      final a = cur[(i - 1 + n) % n], p = cur[i], b = cur[(i + 1) % n];
      final d1 = _d(a, p), d2 = _d(p, b), d13 = _d(a, b);
      if (d1 > 3 * m && d2 > 3 * m && d13 < 0.5 * (d1 + d2)) {
        removed++;
        continue;
      }
      keep.add(p);
    }
    cur = keep;
    if (removed == 0) break;
  }
  return cur;
}

/// Сглаживание скользящим средним по 3 точкам (концы открытой линии сохраняются).
List<LatLng> smooth(List<LatLng> pts, {required bool closed}) {
  final n = pts.length;
  if (n < 3) return pts;
  return [
    for (var i = 0; i < n; i++)
      if (!closed && (i == 0 || i == n - 1))
        pts[i]
      else
        LatLng(
          (pts[(i - 1 + n) % n].latitude + pts[i].latitude * 2 + pts[(i + 1) % n].latitude) / 4,
          (pts[(i - 1 + n) % n].longitude + pts[i].longitude * 2 + pts[(i + 1) % n].longitude) / 4,
        ),
  ];
}

/// Упрощение (Дуглас — Пекер) с допуском [tolerance] м.
List<LatLng> simplify(List<LatLng> pts, double tolerance, {required bool closed}) {
  if (pts.length < 4) return pts;
  final pr = LocalProj(pts.first);
  final line = [...pts, if (closed) pts.first];
  final xy = line.map(pr.fwd).toList();
  final keep = List<bool>.filled(xy.length, false);
  keep[0] = true;
  keep[xy.length - 1] = true;

  double segDist(math.Point<double> p, math.Point<double> a, math.Point<double> b) {
    final dx = b.x - a.x, dy = b.y - a.y;
    final l2 = dx * dx + dy * dy;
    if (l2 == 0) return p.distanceTo(a);
    final t = (((p.x - a.x) * dx + (p.y - a.y) * dy) / l2).clamp(0.0, 1.0);
    return p.distanceTo(math.Point(a.x + dx * t, a.y + dy * t));
  }

  final stack = <(int, int)>[(0, xy.length - 1)];
  while (stack.isNotEmpty) {
    final (s, e) = stack.removeLast();
    var maxD = 0.0, idx = -1;
    for (var i = s + 1; i < e; i++) {
      final d = segDist(xy[i], xy[s], xy[e]);
      if (d > maxD) {
        maxD = d;
        idx = i;
      }
    }
    if (idx >= 0 && maxD > tolerance) {
      keep[idx] = true;
      stack
        ..add((s, idx))
        ..add((idx, e));
    }
  }
  final out = [for (var i = 0; i < line.length; i++) if (keep[i]) line[i]];
  if (closed && out.length > 1 && out.first == out.last) out.removeLast();
  return out.length >= (closed ? 3 : 2) ? out : pts;
}
