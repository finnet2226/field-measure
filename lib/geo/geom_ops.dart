import 'dart:math' as math;

import 'package:dart_jts/dart_jts.dart' as jts;
import 'package:latlong2/latlong.dart';

import 'measure.dart';
import 'split.dart';

/// Снимает «nullable» с результатов JTS (в разных версиях dart_jts тип отличается).
jts.Geometry _nn(jts.Geometry? g) => g!;

/// Контур с вырезами (в градусах).
class Shape {
  final List<LatLng> outer;
  final List<List<LatLng>> holes;
  Shape(this.outer, [List<List<LatLng>>? holes]) : holes = holes ?? [];

  double get area =>
      (Measure.area(outer) - holes.fold<double>(0, (a, h) => a + Measure.area(h))).clamp(0, double.infinity).toDouble();
}

/// Операции над полигонами (JTS) в локальной метрической проекции.
class GeomOps {
  final LocalProj pr;
  final jts.GeometryFactory gf = jts.GeometryFactory.defaultPrecision();

  GeomOps(LatLng origin) : pr = LocalProj(origin);

  factory GeomOps.forShapes(List<Shape> shapes) => GeomOps(shapes.first.outer.first);

  List<jts.Coordinate> _coords(List<LatLng> pts, {bool close = false}) {
    final c = pts.map((p) {
      final q = pr.fwd(p);
      return jts.Coordinate(q.x, q.y);
    }).toList();
    if (close && c.isNotEmpty) c.add(jts.Coordinate(c.first.x, c.first.y));
    return c;
  }

  jts.LinearRing _ring(List<LatLng> pts) => jts.LinearRing.withFactory(_coords(pts, close: true), gf);

  jts.Geometry polygon(Shape s) => gf.createPolygon(_ring(s.outer), s.holes.map(_ring).toList());

  jts.Geometry line(List<LatLng> pts) => gf.createLineString(_coords(pts));

  List<LatLng> _back(jts.Geometry ring) {
    final pts = ring.getCoordinates().map((c) => pr.inv(math.Point<double>(c.x, c.y))).toList();
    if (pts.length > 1 && pts.first == pts.last) pts.removeLast();
    return pts;
  }

  /// Разбирает результат JTS на список контуров с вырезами.
  List<Shape> shapes(jts.Geometry g) {
    final out = <Shape>[];
    for (var i = 0; i < g.getNumGeometries(); i++) {
      final gi = g.getGeometryN(i);
      if (gi is jts.Polygon) {
        if (gi.isEmpty()) continue;
        final outer = _back(gi.getExteriorRing());
        final holes = <List<LatLng>>[];
        for (var k = 0; k < gi.getNumInteriorRing(); k++) {
          final h = _back(gi.getInteriorRingN(k));
          if (h.length >= 3) holes.add(h);
        }
        if (outer.length >= 3) out.add(Shape(outer, holes));
      } else if (gi is jts.GeometryCollection && gi != g) {
        out.addAll(shapes(gi));
      }
    }
    return out;
  }

  /// Площадь геометрии в м² (локальная проекция — для сравнений; итог пересчитываем по эллипсоиду).
  double areaOf(jts.Geometry g) => shapes(g).fold<double>(0, (a, s) => a + s.area);
}

/// В dart_jts операции union/difference/intersection не реализованы — работает только buffer.
/// Поэтому объединение делается через buffer мультиполигона, а разрезание — своим алгоритмом.
jts.Geometry _multi(GeomOps ops, List<Shape> list) =>
    ops.gf.createMultiPolygon(list.map((s) => ops.polygon(s) as jts.Polygon).toList());

/// Объединение полей. Возвращает null, если поля не соприкасаются (получилось бы несколько частей).
Shape? unionShapes(List<Shape> list) {
  if (list.isEmpty) return null;
  final ops = GeomOps.forShapes(list);
  // небольшое «склеивание» почти касающихся границ (5 см) и обратное сжатие
  final res = ops.shapes(_nn(_nn(_multi(ops, list).buffer(0.05)).buffer(-0.05)));
  if (res.length != 1) return null;
  return res.first;
}

/// Объединение с заполнением щелей до [gap] м между полями. Возвращает все части.
List<Shape> unionWithGaps(List<Shape> list, double gap) {
  if (list.isEmpty) return [];
  final ops = GeomOps.forShapes(list);
  final h = math.max(gap / 2, 0.05);
  return ops.shapes(_nn(_nn(_multi(ops, list).buffer(h)).buffer(-h)));
}

/// Общий контур (выпуклая оболочка) всех полей.
Shape convexHullShape(List<Shape> list) {
  final pr = LocalProj(list.first.outer.first);
  final pts = list.expand((s) => s.outer).map(pr.fwd).toList()
    ..sort((a, b) => a.x != b.x ? a.x.compareTo(b.x) : a.y.compareTo(b.y));
  double cross(math.Point<double> o, math.Point<double> a, math.Point<double> b) =>
      (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x);
  final lower = <math.Point<double>>[], upper = <math.Point<double>>[];
  for (final p in pts) {
    while (lower.length >= 2 && cross(lower[lower.length - 2], lower.last, p) <= 0) {
      lower.removeLast();
    }
    lower.add(p);
  }
  for (final p in pts.reversed) {
    while (upper.length >= 2 && cross(upper[upper.length - 2], upper.last, p) <= 0) {
      upper.removeLast();
    }
    upper.add(p);
  }
  final hull = [...lower.sublist(0, lower.length - 1), ...upper.sublist(0, upper.length - 1)];
  return Shape(hull.map(pr.inv).toList());
}

/// Объединение без склейки: все получившиеся части.
List<Shape> unionAll(List<Shape> list) {
  if (list.isEmpty) return [];
  final ops = GeomOps.forShapes(list);
  return ops.shapes(_nn(_multi(ops, list).buffer(0)));
}

/// Площадь пересечения двух полей (м²): A + B − (A ∪ B).
double intersectionArea(Shape a, Shape b) {
  final u = sumArea(unionAll([a, b]));
  return math.max(0, a.area + b.area - u);
}

(double, double)? _segHit(math.Point<double> a1, math.Point<double> a2, math.Point<double> b1, math.Point<double> b2) {
  final d = (a2.x - a1.x) * (b2.y - b1.y) - (a2.y - a1.y) * (b2.x - b1.x);
  if (d.abs() < 1e-12) return null;
  final t = ((b1.x - a1.x) * (b2.y - b1.y) - (b1.y - a1.y) * (b2.x - b1.x)) / d;
  final u = ((b1.x - a1.x) * (a2.y - a1.y) - (b1.y - a1.y) * (a2.x - a1.x)) / d;
  if (t < 0 || t > 1 || u < 0 || u > 1) return null;
  return (t, u);
}

/// Разрезание поля линией: линия должна пересечь границу ровно 2 раза.
/// Возвращает 2 части или пустой список.
List<Shape> splitByLine(Shape field, List<LatLng> cut) {
  if (cut.length < 2 || field.outer.length < 3) return [];
  final pr = LocalProj(field.outer.first);
  final r = field.outer.map(pr.fwd).toList();
  final c = cut.map(pr.fwd).toList();
  final n = r.length;
  final hits = <(double, int, double, int, math.Point<double>)>[];
  for (var j = 0; j < c.length - 1; j++) {
    for (var i = 0; i < n; i++) {
      final a = r[i], b = r[(i + 1) % n];
      final h = _segHit(a, b, c[j], c[j + 1]);
      if (h == null) continue;
      final (t, u) = h;
      hits.add((j + u, i, t, j, math.Point(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)));
    }
  }
  hits.sort((x, y) => x.$1.compareTo(y.$1));
  final ded = <(double, int, double, int, math.Point<double>)>[];
  for (final h in hits) {
    if (ded.isNotEmpty && (ded.last.$1 - h.$1).abs() < 1e-9) continue;
    ded.add(h);
  }
  if (ded.length != 2) return [];
  final (_, i1, t1, j1, p) = ded[0];
  final (_, i2, t2, j2, q) = ded[1];
  final inner = [for (var k = j1 + 1; k <= j2; k++) c[k]];
  List<math.Point<double>> chain(int ia, double ta, int ib, double tb) {
    var m = (ib - ia) % n;
    if (m == 0 && tb < ta) m = n;
    return [for (var k = 1; k <= m; k++) r[(ia + k) % n]];
  }

  final a = [p, ...chain(i1, t1, i2, t2), q, ...inner.reversed];
  final b = [q, ...chain(i2, t2, i1, t1), p, ...inner];
  List<LatLng> back(List<math.Point<double>> l) {
    final out = <LatLng>[];
    for (final x in l) {
      final ll = pr.inv(x);
      if (out.isEmpty || out.last != ll) out.add(ll);
    }
    if (out.length > 1 && out.first == out.last) out.removeLast();
    return out;
  }

  final pa = back(a), pb = back(b);
  if (pa.length < 3 || pb.length < 3) return [];
  // вырезы — в ту часть, где они лежат
  final ha = <List<LatLng>>[], hb = <List<LatLng>>[];
  for (final h in field.holes) {
    (_inside(h.first, pa) ? ha : hb).add(h);
  }
  return [Shape(pa, ha), Shape(pb, hb)];
}

bool _inside(LatLng p, List<LatLng> poly) {
  var c = false;
  for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    final a = poly[i], b = poly[j];
    if ((a.latitude > p.latitude) != (b.latitude > p.latitude) &&
        p.longitude < (b.longitude - a.longitude) * (p.latitude - a.latitude) / (b.latitude - a.latitude) + a.longitude) {
      c = !c;
    }
  }
  return c;
}

/// Исправление самопересекающегося контура (buffer(0)). Части по убыванию площади.
List<Shape> repair(Shape s) {
  final ops = GeomOps(s.outer.first);
  final res = ops.shapes(_nn(ops.polygon(s).buffer(0)));
  res.sort((a, b) => b.area.compareTo(a.area));
  return res;
}

bool isValidShape(Shape s) {
  try {
    final ops = GeomOps(s.outer.first);
    return ops.polygon(s).isValid();
  } catch (_) {
    return false;
  }
}

/// Поворотная полоса шириной [width] м: (рабочая часть, полоса).
/// Рабочая часть — buffer(−width); полоса строится как контур поля с «дырами» рабочей части.
(List<Shape>, List<Shape>) headland(Shape s, double width) {
  final ops = GeomOps(s.outer.first);
  final work = ops.shapes(_nn(ops.polygon(s).buffer(-width)));
  // исходные вырезы, лежащие внутри рабочей части, уже «вычтены» её контуром
  final freeHoles = s.holes.where((h) => !work.any((w) => _inside(h.first, w.outer))).toList();
  final band = <Shape>[
    Shape(s.outer, [...freeHoles, ...work.map((w) => w.outer)]),
    // кольца вокруг исходных вырезов: расширенный вырез минус сам вырез
    for (final w in work)
      for (final grown in w.holes)
        Shape(grown, s.holes.where((h) => _inside(h.first, grown)).toList()),
  ];
  return (work, band);
}

/// Покрытая площадь по треку с шириной захвата [width] м.
List<Shape> coverage(List<LatLng> track, double width) {
  if (track.length < 2) return [];
  final ops = GeomOps(track.first);
  return ops.shapes(_nn(ops.line(track).buffer(width / 2)));
}

double sumArea(List<Shape> l) => l.fold<double>(0, (a, s) => a + s.area);
