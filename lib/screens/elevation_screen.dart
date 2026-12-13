import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart' hide Path;

import '../data/storage.dart';
import '../data/units.dart';
import '../ui/widgets.dart';

/// Профиль высот вдоль линии / периметра поля и уклон (данные Copernicus DEM через Open-Meteo).
class ElevationScreen extends StatefulWidget {
  final FieldRecord record;
  final AppSettings settings;
  const ElevationScreen({super.key, required this.record, required this.settings});

  @override
  State<ElevationScreen> createState() => _ElevationScreenState();
}

class _Sample {
  final LatLng p;
  final double d; // расстояние от начала, м
  double h = 0;
  int gi = -1, gj = -1; // позиция в сетке внутри поля
  _Sample(this.p, this.d);
}

class _ElevationScreenState extends State<ElevationScreen> with SafeSetState {
  static const _dist = Distance();
  List<_Sample>? _s;
  List<_Sample>? _inner; // точки внутри поля (сетка) для перепада
  double _dxM = 0, _dyM = 0; // шаг сетки, м
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  List<_Sample> _sampleLine(List<LatLng> pts, bool closed, int n) {
    final path = closed ? [...pts, pts.first] : pts;
    final seg = <double>[];
    var total = 0.0;
    for (var i = 0; i < path.length - 1; i++) {
      final d = _dist(path[i], path[i + 1]);
      seg.add(d);
      total += d;
    }
    final out = <_Sample>[];
    if (total == 0) return [_Sample(path.first, 0)];
    for (var k = 0; k < n; k++) {
      final target = total * k / (n - 1);
      var acc = 0.0;
      for (var i = 0; i < seg.length; i++) {
        if (acc + seg[i] >= target || i == seg.length - 1) {
          final t = seg[i] == 0 ? 0.0 : ((target - acc) / seg[i]).clamp(0.0, 1.0);
          final a = path[i], b = path[i + 1];
          out.add(_Sample(
              LatLng(a.latitude + (b.latitude - a.latitude) * t,
                  a.longitude + (b.longitude - a.longitude) * t),
              target));
          break;
        }
        acc += seg[i];
      }
    }
    return out;
  }

  bool _inside(LatLng p, List<LatLng> poly) {
    var c = false;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final a = poly[i], b = poly[j];
      if ((a.latitude > p.latitude) != (b.latitude > p.latitude) &&
          p.longitude <
              (b.longitude - a.longitude) * (p.latitude - a.latitude) / (b.latitude - a.latitude) +
                  a.longitude) {
        c = !c;
      }
    }
    return c;
  }

  Future<void> _fetch(List<_Sample> s) async {
    for (var i = 0; i < s.length; i += 100) {
      final chunk = s.sublist(i, math.min(i + 100, s.length));
      final uri = Uri.https('api.open-meteo.com', '/v1/elevation', {
        'latitude': chunk.map((e) => e.p.latitude.toStringAsFixed(6)).join(','),
        'longitude': chunk.map((e) => e.p.longitude.toStringAsFixed(6)).join(','),
      });
      final r = await http.get(uri).timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) throw Exception('Сервис высот ответил ${r.statusCode}');
      final list = (jsonDecode(r.body) as Map)['elevation'] as List;
      for (var k = 0; k < chunk.length; k++) {
        chunk[k].h = (list[k] as num).toDouble();
      }
    }
  }

  Future<void> _load() async {
    try {
      final r = widget.record;
      final closed = r.type == MeasureType.area;
      final len = r.perimeter;
      final n = (len / 15).clamp(20, 200).round();
      final s = _sampleLine(r.points, closed, n);
      final all = [...s];
      List<_Sample>? inner;
      if (closed) {
        // сетка ~10x10 внутри поля
        var minLa = 90.0, maxLa = -90.0, minLo = 180.0, maxLo = -180.0;
        for (final p in r.points) {
          minLa = math.min(minLa, p.latitude);
          maxLa = math.max(maxLa, p.latitude);
          minLo = math.min(minLo, p.longitude);
          maxLo = math.max(maxLo, p.longitude);
        }
        inner = [];
        for (var i = 1; i < 11; i++) {
          for (var j = 1; j < 11; j++) {
            final p = LatLng(minLa + (maxLa - minLa) * i / 11, minLo + (maxLo - minLo) * j / 11);
            if (_inside(p, r.points)) {
              inner.add(_Sample(p, 0)
                ..gi = i
                ..gj = j);
            }
          }
        }
        all.addAll(inner);
        final midLat = (minLa + maxLa) / 2;
        _dyM = _dist(LatLng(minLa, minLo), LatLng(maxLa, minLo)) / 11;
        _dxM = _dist(LatLng(midLat, minLo), LatLng(midLat, maxLo)) / 11;
      }
      await _fetch(all);
      if (mounted) {
        setState(() {
          _s = s;
          _inner = inner;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.settings;
    final s = _s;
    return Scaffold(
      appBar: AppBar(title: Text('Высоты: ${widget.record.name}')),
      body: _error != null
          ? Padding(padding: const EdgeInsets.all(16), child: Text('Ошибка: $_error'))
          : s == null
              ? const Center(child: CircularProgressIndicator())
              : _body(context, s, st),
    );
  }

  Widget _body(BuildContext context, List<_Sample> s, AppSettings st) {
    final pts = [...s, ...?_inner];
    final hMin = pts.map((e) => e.h).reduce(math.min);
    final hMax = pts.map((e) => e.h).reduce(math.max);
    var up = 0.0, down = 0.0, maxSlope = 0.0, sumSlope = 0.0, nSlope = 0;
    for (var i = 1; i < s.length; i++) {
      final dh = s[i].h - s[i - 1].h;
      final dd = s[i].d - s[i - 1].d;
      if (dh > 0) {
        up += dh;
      } else {
        down -= dh;
      }
      if (dd > 1) {
        final sl = (dh / dd).abs() * 100;
        maxSlope = math.max(maxSlope, sl);
        sumSlope += sl;
        nSlope++;
      }
    }
    final lo = pts.firstWhere((e) => e.h == hMin), hi = pts.firstWhere((e) => e.h == hMax);
    final span = _dist(lo.p, hi.p);
    final fieldGrade = span > 0 ? (hMax - hMin) / span * 100 : 0.0;
    final isArea = widget.record.type == MeasureType.area;
    final color = Theme.of(context).colorScheme.primary;
    // площадь по поверхности рельефа: средний коэффициент sqrt(1 + gx² + gy²) по сетке
    double? surfaceRatio;
    final inner = _inner;
    if (isArea && inner != null && inner.length >= 4 && _dxM > 0 && _dyM > 0) {
      final grid = {for (final e in inner) (e.gi, e.gj): e.h};
      var sum = 0.0, n = 0;
      for (final e in inner) {
        final l = grid[(e.gi, e.gj - 1)], r = grid[(e.gi, e.gj + 1)];
        final dn = grid[(e.gi - 1, e.gj)], up = grid[(e.gi + 1, e.gj)];
        final gx = (l != null && r != null) ? (r - l) / (2 * _dxM) : (r != null ? (r - e.h) / _dxM : (l != null ? (e.h - l) / _dxM : 0.0));
        final gy = (dn != null && up != null) ? (up - dn) / (2 * _dyM) : (up != null ? (up - e.h) / _dyM : (dn != null ? (e.h - dn) / _dyM : 0.0));
        sum += math.sqrt(1 + gx * gx + gy * gy);
        n++;
      }
      if (n > 0) surfaceRatio = sum / n;
    }

    Widget row(String a, String b) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [Expanded(child: Text(a)), Text(b, style: const TextStyle(fontWeight: FontWeight.bold))]),
        );

    return ListView(padding: const EdgeInsets.all(16), children: [
      Text(isArea ? 'Профиль по периметру поля' : 'Профиль вдоль линии',
          style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 8),
      SizedBox(
        height: 220,
        child: CustomPaint(
          painter: _ProfilePainter(s, color, Theme.of(context).colorScheme.onSurface),
          size: Size.infinite,
        ),
      ),
      const SizedBox(height: 16),
      row('Минимальная высота', '${hMin.toStringAsFixed(0)} м'),
      row('Максимальная высота', '${hMax.toStringAsFixed(0)} м'),
      row('Перепад', '${(hMax - hMin).toStringAsFixed(1)} м'),
      row('Набор / спуск по профилю', '+${up.toStringAsFixed(0)} / −${down.toStringAsFixed(0)} м'),
      row('Средний уклон по профилю', '${nSlope == 0 ? 0 : (sumSlope / nSlope).toStringAsFixed(1)} %'),
      row('Максимальный уклон', '${maxSlope.toStringAsFixed(1)} %'),
      if (isArea) row('Уклон поля (от низшей к высшей точке)', '${fieldGrade.toStringAsFixed(1)} %'),
      if (isArea) row('Площадь на карте (проекция)', fmtArea(widget.record.area, st.areaUnit)),
      if (isArea && surfaceRatio != null)
        row('Площадь по поверхности рельефа',
            '${fmtArea(widget.record.area * surfaceRatio, st.areaUnit)} (+${((surfaceRatio - 1) * 100).toStringAsFixed(2)} %)'),
      row('Длина профиля', fmtLength(s.last.d, st.lengthUnit)),
      const SizedBox(height: 16),
      const Text(
        'Высоты — по цифровой модели рельефа Copernicus (ячейка ~90 м, сервис Open-Meteo, нужен интернет). '
        'Подходит для оценки рельефа и уклонов, а не для геодезии.',
        style: TextStyle(fontSize: 12),
      ),
    ]);
  }
}

class _ProfilePainter extends CustomPainter {
  final List<_Sample> s;
  final Color color, axis;
  _ProfilePainter(this.s, this.color, this.axis);

  @override
  void paint(Canvas canvas, Size size) {
    if (s.length < 2) return;
    const left = 44.0, bottom = 22.0;
    final w = size.width - left, h = size.height - bottom;
    final hMin = s.map((e) => e.h).reduce(math.min), hMax = s.map((e) => e.h).reduce(math.max);
    final range = math.max(hMax - hMin, 2.0);
    final dMax = s.last.d == 0 ? 1.0 : s.last.d;
    Offset pt(_Sample e) => Offset(left + e.d / dMax * w, h - (e.h - hMin) / range * h * 0.9 - h * 0.05);

    final path = Path()..moveTo(pt(s.first).dx, h);
    for (final e in s) {
      path.lineTo(pt(e).dx, pt(e).dy);
    }
    path
      ..lineTo(pt(s.last).dx, h)
      ..close();
    canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.25));
    final line = Path()..moveTo(pt(s.first).dx, pt(s.first).dy);
    for (final e in s.skip(1)) {
      line.lineTo(pt(e).dx, pt(e).dy);
    }
    canvas.drawPath(line, Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2);
    final ax = Paint()
      ..color = axis.withValues(alpha: 0.4)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(left, 0), Offset(left, h), ax);
    canvas.drawLine(Offset(left, h), Offset(size.width, h), ax);
    void label(String t, Offset o) {
      final tp = TextPainter(
          text: TextSpan(text: t, style: TextStyle(color: axis, fontSize: 11)),
          textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(canvas, o);
    }

    label('${hMax.toStringAsFixed(0)} м', const Offset(0, 0));
    label('${hMin.toStringAsFixed(0)} м', Offset(0, h - 14));
    label('0', Offset(left, h + 4));
    final dl = dMax >= 1000 ? '${(dMax / 1000).toStringAsFixed(2)} км' : '${dMax.toStringAsFixed(0)} м';
    label(dl, Offset(size.width - 50, h + 4));
  }

  @override
  bool shouldRepaint(covariant _ProfilePainter old) => old.s != s;
}
