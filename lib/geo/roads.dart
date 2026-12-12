import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import 'poly.dart';

/// Граф полевых дорог из своих линий-замеров и поиск кратчайшего маршрута (Дейкстра).
class RoadGraph {
  final List<LatLng> nodes = [];
  final List<List<(int, double)>> adj = [];

  int _add(LatLng p) {
    nodes.add(p);
    adj.add([]);
    return nodes.length - 1;
  }

  void _link(int a, int b) {
    if (a == b) return;
    final d = _dist(nodes[a], nodes[b]);
    adj[a].add((b, d));
    adj[b].add((a, d));
  }
}

const _dist = Distance();

/// [snap] — на каком расстоянии концы линий считаются соединёнными (перекрёсток), м.
RoadGraph buildRoadGraph(List<List<LatLng>> lines, {double snap = 20}) {
  final g = RoadGraph();
  final lineNodes = <List<int>>[];
  for (final l in lines) {
    if (l.length < 2) continue;
    final ids = <int>[];
    for (final p in l) {
      final i = g._add(p);
      if (ids.isNotEmpty) g._link(ids.last, i);
      ids.add(i);
    }
    lineNodes.add(ids);
  }
  // перекрёстки: конец линии → ближайшая точка на другой линии (с вставкой узла)
  for (var li = 0; li < lineNodes.length; li++) {
    for (final end in [lineNodes[li].first, lineNodes[li].last]) {
      final p = g.nodes[end];
      for (var lj = 0; lj < lineNodes.length; lj++) {
        if (lj == li) continue;
        final ids = lineNodes[lj];
        var best = double.infinity;
        var bestK = -1;
        LatLng? bestPt;
        for (var k = 0; k + 1 < ids.length; k++) {
          final (d, q) = distanceToBoundary(p, [g.nodes[ids[k]], g.nodes[ids[k + 1]]], closed: false);
          if (d < best) {
            best = d;
            bestK = k;
            bestPt = q;
          }
        }
        if (bestK < 0 || best > snap || bestPt == null) continue;
        final a = ids[bestK], b = ids[bestK + 1];
        if (_dist(bestPt, g.nodes[a]) < 2) {
          g._link(end, a);
        } else if (_dist(bestPt, g.nodes[b]) < 2) {
          g._link(end, b);
        } else {
          final m = g._add(bestPt);
          g._link(a, m);
          g._link(m, b);
          g._link(end, m);
        }
      }
    }
  }
  // совпадающие вершины разных линий (пересечения, нарисованные через общую точку)
  final cell = <String, List<int>>{};
  String key(LatLng p) => '${(p.latitude * 2000).floor()}_${(p.longitude * 1200).floor()}';
  for (var i = 0; i < g.nodes.length; i++) {
    cell.putIfAbsent(key(g.nodes[i]), () => []).add(i);
  }
  for (final ids in cell.values) {
    for (var x = 0; x < ids.length; x++) {
      for (var y = x + 1; y < ids.length; y++) {
        if (_dist(g.nodes[ids[x]], g.nodes[ids[y]]) < 8) g._link(ids[x], ids[y]);
      }
    }
  }
  return g;
}

class RoadRoute {
  final List<LatLng> points;
  final double roadM; // по дорогам
  final double startOffM; // от меня до дороги
  final double endOffM; // от дороги до поля
  RoadRoute(this.points, this.roadM, this.startOffM, this.endOffM);
  double get totalM => roadM + startOffM + endOffM;
}

int _nearest(RoadGraph g, LatLng p) {
  var best = double.infinity, bi = -1;
  for (var i = 0; i < g.nodes.length; i++) {
    final d = _dist(p, g.nodes[i]);
    if (d < best) {
      best = d;
      bi = i;
    }
  }
  return bi;
}

/// Маршрут от [from] до поля с контуром [target]: подъезд к сети дорог, путь по ней, съезд к полю.
RoadRoute? routeTo(RoadGraph g, LatLng from, List<LatLng> target) {
  if (g.nodes.isEmpty) return null;
  final s = _nearest(g, from);
  // узел дороги, ближайший к границе поля
  var bestEnd = -1;
  var bestD = double.infinity;
  final near = <int, LatLng>{};
  for (var i = 0; i < g.nodes.length; i++) {
    final (d, q) = distanceToBoundary(g.nodes[i], target);
    final inside = pointInPolygon(g.nodes[i], target);
    final dd = inside ? 0.0 : d;
    if (dd < bestD) {
      bestD = dd;
      bestEnd = i;
    }
    near[i] = inside ? g.nodes[i] : q;
  }
  // Дейкстра
  final n = g.nodes.length;
  final dist = List<double>.filled(n, double.infinity);
  final prev = List<int>.filled(n, -1);
  final done = List<bool>.filled(n, false);
  final heap = _Heap();
  dist[s] = 0;
  heap.push(0, s);
  while (heap.isNotEmpty) {
    final (d, u) = heap.pop();
    if (done[u]) continue;
    done[u] = true;
    if (u == bestEnd) break;
    for (final (v, w) in g.adj[u]) {
      final nd = d + w;
      if (nd < dist[v]) {
        dist[v] = nd;
        prev[v] = u;
        heap.push(nd, v);
      }
    }
  }
  if (!dist[bestEnd].isFinite) return null;
  final path = <int>[];
  for (var v = bestEnd; v != -1; v = prev[v]) {
    path.add(v);
  }
  final pts = [from, for (final i in path.reversed) g.nodes[i], near[bestEnd]!];
  return RoadRoute(pts, dist[bestEnd], _dist(from, g.nodes[s]), _dist(g.nodes[bestEnd], near[bestEnd]!));
}

/// Двоичная куча (расстояние, узел).
class _Heap {
  final _d = <double>[];
  final _v = <int>[];
  bool get isNotEmpty => _d.isNotEmpty;

  void push(double d, int v) {
    _d.add(d);
    _v.add(v);
    var i = _d.length - 1;
    while (i > 0) {
      final p = (i - 1) >> 1;
      if (_d[p] <= _d[i]) break;
      _swap(i, p);
      i = p;
    }
  }

  (double, int) pop() {
    final r = (_d.first, _v.first);
    final ld = _d.removeLast(), lv = _v.removeLast();
    if (_d.isNotEmpty) {
      _d[0] = ld;
      _v[0] = lv;
      var i = 0;
      while (true) {
        final l = 2 * i + 1, rr = l + 1;
        var m = i;
        if (l < _d.length && _d[l] < _d[m]) m = l;
        if (rr < _d.length && _d[rr] < _d[m]) m = rr;
        if (m == i) break;
        _swap(i, m);
        i = m;
      }
    }
    return r;
  }

  void _swap(int a, int b) {
    final td = _d[a], tv = _v[a];
    _d[a] = _d[b];
    _v[a] = _v[b];
    _d[b] = td;
    _v[b] = tv;
  }
}

/// Оставшееся расстояние по маршруту от точки [p] и индекс следующей точки.
(double, int) remaining(RoadRoute r, LatLng p) {
  var bi = 0;
  var bd = double.infinity;
  for (var i = 0; i < r.points.length; i++) {
    final d = _dist(p, r.points[i]);
    if (d < bd) {
      bd = d;
      bi = i;
    }
  }
  // следующая точка не ближе 30 м
  var next = math.min(bi + 1, r.points.length - 1);
  while (next < r.points.length - 1 && _dist(p, r.points[next]) < 30) {
    next++;
  }
  var rest = _dist(p, r.points[next]);
  for (var i = next; i + 1 < r.points.length; i++) {
    rest += _dist(r.points[i], r.points[i + 1]);
  }
  return (rest, next);
}
