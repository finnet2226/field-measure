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

/// Объединение полей. Возвращает null, если поля не соприкасаются (получилось бы несколько частей).
Shape? unionShapes(List<Shape> list) {
  if (list.isEmpty) return null;
  final ops = GeomOps.forShapes(list);
  var g = ops.polygon(list.first);
  for (final s in list.skip(1)) {
    g = _nn(g.unionGeom(ops.polygon(s)));
  }
  // небольшое «склеивание» почти касающихся границ (5 см)
  final res = ops.shapes(_nn(_nn(g.buffer(0.05)).buffer(-0.05)));
  if (res.length != 1) return null;
  return res.first;
}

/// Разрезание поля линией. Возвращает части (2 и более) или пустой список.
List<Shape> splitByLine(Shape field, List<LatLng> cut) {
  if (cut.length < 2) return [];
  final ops = GeomOps(field.outer.first);
  final knife = _nn(ops.line(cut).buffer(0.02));
  final parts = ops.shapes(_nn(ops.polygon(field).difference(knife)));
  return parts.length >= 2 ? parts : [];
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

/// Пересечение двух полей.
List<Shape> intersect(Shape a, Shape b) {
  final ops = GeomOps(a.outer.first);
  return ops.shapes(_nn(ops.polygon(a).intersection(ops.polygon(b))));
}

/// a минус b.
List<Shape> subtract(Shape a, Shape b) {
  final ops = GeomOps(a.outer.first);
  return ops.shapes(_nn(ops.polygon(a).difference(ops.polygon(b))));
}

/// Поворотная полоса шириной [width] м: (рабочая часть, полоса).
(List<Shape>, List<Shape>) headland(Shape s, double width) {
  final ops = GeomOps(s.outer.first);
  final poly = ops.polygon(s);
  final inner = _nn(poly.buffer(-width));
  final ring = _nn(poly.difference(inner));
  return (ops.shapes(inner), ops.shapes(ring));
}

/// Покрытая площадь по треку с шириной захвата [width] м.
List<Shape> coverage(List<LatLng> track, double width) {
  if (track.length < 2) return [];
  final ops = GeomOps(track.first);
  return ops.shapes(_nn(ops.line(track).buffer(width / 2)));
}

double sumArea(List<Shape> l) => l.fold<double>(0, (a, s) => a + s.area);
