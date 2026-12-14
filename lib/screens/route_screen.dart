import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:url_launcher/url_launcher.dart';

import '../data/storage.dart';
import '../data/units.dart';
import '../geo/roads.dart';
import '../gps/position.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'agro/agro_common.dart';

/// Маршрут к полю по своим полевым дорогам (линии-замеры).
class RouteScreen extends StatefulWidget {
  final AppSettings settings;
  final FieldRecord field;
  const RouteScreen({super.key, required this.settings, required this.field});

  @override
  State<RouteScreen> createState() => _RouteScreenState();
}

class _RouteScreenState extends State<RouteScreen> with SafeSetState {
  RoadRoute? _route;
  List<List<LatLng>> _roads = [];
  String? _msg;
  bool _busy = true;
  bool _guide = false;
  GpsFix? _fix;
  StreamSubscription<GpsFix>? _sub;
  String _roadSource = '';

  FieldRecord get f => widget.field;
  List<LatLng> get _target => f.allParts.first.outer;

  @override
  void initState() {
    super.initState();
    _build();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _build() async {
    setState(() {
      _busy = true;
      _msg = null;
    });
    final err = await PositionService.instance.ensurePermission();
    if (err != null) {
      setState(() {
        _busy = false;
        _msg = err;
      });
      return;
    }
    GpsFix? fix;
    try {
      fix = await PositionService.instance.current();
    } catch (e) {
      setState(() {
        _busy = false;
        _msg = 'Нет GPS: $e';
      });
      return;
    }
    if (fix == null) return;
    final lines = (await FieldStore.load()).where((r) => r.type == MeasureType.distance && r.points.length >= 2).toList();
    // если есть группа «Дороги» — только она, иначе все линии
    final roadGroup = lines.where((r) => r.group.toLowerCase().contains('дорог')).toList();
    final use = roadGroup.isNotEmpty ? roadGroup : lines;
    _roadSource = roadGroup.isNotEmpty ? 'группа «${roadGroup.first.group}»' : 'все линии';
    _roads = use.map((r) => r.points).toList();
    final me = LatLng(fix.lat, fix.lon);
    if (_roads.isEmpty) {
      setState(() {
        _fix = fix;
        _busy = false;
        _msg = 'Нет своих дорог. Нарисуйте полевые дороги в режиме «Линия» и сохраните в группу «Дороги».';
      });
      return;
    }
    final g = buildRoadGraph(_roads);
    final r = routeTo(g, me, _target);
    setState(() {
      _fix = fix;
      _route = r;
      _busy = false;
      if (r == null) _msg = 'Дороги не связаны с полем — проверьте, что линии соединяются (концы ближе 20 м).';
    });
  }

  void _toggleGuide() {
    if (_guide) {
      _sub?.cancel();
      setState(() => _guide = false);
      return;
    }
    _sub = PositionService.instance.stream().listen((fx) {
      if (mounted) setState(() => _fix = fx);
    });
    setState(() => _guide = true);
  }

  Future<void> _external() async {
    final c = f.center;
    final u = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=${c.latitude},${c.longitude}&travelmode=driving');
    await launchUrl(u, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final a = Agro.of(context);
    final r = _route;
    final fx = _fix;
    final me = fx == null ? null : LatLng(fx.lat, fx.lon);
    (double, int)? rem;
    double? turn;
    if (r != null && me != null) {
      rem = remaining(r, me);
      const d = Distance();
      final brg = d.bearing(me, r.points[rem.$2]);
      final head = fx!.heading >= 0 && fx.speed > 1 ? fx.heading : null;
      if (head != null) {
        var t = (brg - head) % 360;
        if (t > 180) t -= 360;
        if (t < -180) t += 360;
        turn = t;
      }
    }
    return Scaffold(
      appBar: AppBar(title: Text('Маршрут: ${f.name}'), actions: [
        IconButton(onPressed: _busy ? null : _build, icon: const Icon(Icons.refresh), tooltip: 'Перестроить'),
      ]),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        if (_busy) const LinearProgressIndicator(),
        if (_guide && rem != null)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: Brand.deep, borderRadius: BorderRadius.circular(14)),
            child: Row(children: [
              Transform.rotate(
                angle: (turn ?? 0.0) * math.pi / 180,
                child: Icon(turn == null ? Icons.navigation_outlined : Icons.navigation, color: Brand.goldLight, size: 56),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(fmtLength(rem.$1, s.lengthUnit),
                      style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w800)),
                  Text(
                    turn == null
                        ? 'Начните движение — появится направление'
                        : turn.abs() < 20
                            ? 'Прямо'
                            : '${turn > 0 ? 'Правее' : 'Левее'} на ${turn.abs().round()}°',
                    style: const TextStyle(color: Colors.white),
                  ),
                ]),
              ),
            ]),
          ),
        const SizedBox(height: 8),
        MiniMap(
          key: ValueKey('${r?.points.length}_${_guide && me != null ? '${me.latitude.toStringAsFixed(4)}' : ''}'),
          settings: s,
          fit: [if (me != null) me, ..._target, ...?r?.points],
          height: 380,
          layers: [
            PolylineLayer(polylines: [
              for (final l in _roads) Polyline(points: l, color: Colors.white.withValues(alpha: .6), strokeWidth: 2),
              if (r != null) Polyline(points: r.points, color: Colors.orangeAccent, strokeWidth: 5),
            ]),
            fieldOutline(f, color: Brand.goldLight),
            if (me != null)
              MarkerLayer(markers: [
                Marker(
                  point: me,
                  width: 22,
                  height: 22,
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.blue,
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 3),
                    ),
                  ),
                ),
              ]),
          ],
        ),
        const SizedBox(height: 8),
        if (_msg != null) AgroBox(child: Text(_msg!)),
        if (r != null)
          AgroBox(
            title: 'Маршрут',
            icon: Icons.alt_route,
            child: Column(children: [
              InfoRow('Всего', fmtLength(r.totalM, s.lengthUnit)),
              InfoRow('По своим дорогам', fmtLength(r.roadM, s.lengthUnit)),
              InfoRow('До дороги от вас', fmtLength(r.startOffM, s.lengthUnit)),
              InfoRow('От дороги до поля', fmtLength(r.endOffM, s.lengthUnit)),
              InfoRow('Дороги', _roadSource),
            ]),
          ),
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (r != null)
            FilledButton.icon(
              onPressed: _toggleGuide,
              icon: Icon(_guide ? Icons.stop : Icons.navigation),
              label: Text(_guide ? 'Остановить' : 'Вести'),
            ),
          OutlinedButton.icon(onPressed: _external, icon: const Icon(Icons.map_outlined), label: const Text('Google Карты')),
        ]),
        const SizedBox(height: 6),
        Text(
          'Маршрут строится по вашим линиям: дороги из группы «Дороги» (или все линии, если такой группы нет). '
          'Линии соединяются, если их концы ближе 20 м. Белым — сеть дорог, оранжевым — маршрут.',
          style: TextStyle(color: a.muted, fontSize: 12),
        ),
      ]),
    );
  }
}
