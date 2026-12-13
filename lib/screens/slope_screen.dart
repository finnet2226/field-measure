import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../data/storage.dart';
import '../geo/poly.dart';
import '../map/tiles.dart' show sharedClient;
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'agro/agro_common.dart';

/// Карта уклонов и экспозиции склонов поля (рельеф Copernicus DEM через Open-Meteo).
class SlopeScreen extends StatefulWidget {
  final AppSettings settings;
  final FieldRecord? field;
  const SlopeScreen({super.key, required this.settings, this.field});

  @override
  State<SlopeScreen> createState() => _SlopeScreenState();
}

class _Cell {
  final List<LatLng> rect;
  final double slope; // градусы
  final double aspect; // направление спуска, градусы от севера
  final double elev;
  _Cell(this.rect, this.slope, this.aspect, this.elev);
}

class _SlopeScreenState extends State<SlopeScreen> with SafeSetState {
  FieldRecord? _f;
  List<_Cell> _cells = [];
  bool _busy = false;
  String? _err;
  bool _showAspect = false;
  double _cellM = 0;

  @override
  void initState() {
    super.initState();
    _f = widget.field;
    if (_f == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _choose());
    } else {
      _run();
    }
  }

  Future<void> _choose() async {
    final list = await seasonFields(widget.settings.currentSeason, includeArchived: true);
    if (!mounted) return;
    final f = await pickField(context, list, title: 'Поле для анализа рельефа');
    if (f == null) {
      if (_f == null && mounted) Navigator.pop(context);
      return;
    }
    _f = f;
    _run();
  }

  Future<void> _run() async {
    final f = _f!;
    setState(() {
      _busy = true;
      _err = null;
      _cells = [];
    });
    try {
      final pts = f.allParts.expand((p) => p.outer).toList();
      var w = 180.0, s = 90.0, e = -180.0, n = -90.0;
      for (final p in pts) {
        w = math.min(w, p.longitude);
        e = math.max(e, p.longitude);
        s = math.min(s, p.latitude);
        n = math.max(n, p.latitude);
      }
      final lat0 = (s + n) / 2;
      final mx = 111320 * math.cos(lat0 * math.pi / 180);
      final widthM = (e - w) * mx, heightM = (n - s) * 111320;
      // шаг сетки: не мельче 30 м (разрешение рельефа), не больше ~24×24 ячеек
      final step = math.max(30.0, math.max(widthM, heightM) / 24);
      final nx = math.max(2, (widthM / step).ceil() + 1), ny = math.max(2, (heightM / step).ceil() + 1);
      final dLon = step / mx, dLat = step / 111320;
      // узлы сетки (с запасом в одну ячейку для разностей)
      final nodes = <LatLng>[];
      for (var j = -1; j <= ny; j++) {
        for (var i = -1; i <= nx; i++) {
          nodes.add(LatLng(n - j * dLat, w + i * dLon));
        }
      }
      final elev = <double>[];
      for (var k = 0; k < nodes.length; k += 100) {
        final part = nodes.sublist(k, math.min(nodes.length, k + 100));
        final uri = Uri.https('api.open-meteo.com', '/v1/elevation', {
          'latitude': part.map((p) => p.latitude.toStringAsFixed(5)).join(','),
          'longitude': part.map((p) => p.longitude.toStringAsFixed(5)).join(','),
        });
        final r = await sharedClient.get(uri).timeout(const Duration(seconds: 30));
        if (r.statusCode != 200) throw Exception('Сервер рельефа ответил ${r.statusCode}');
        final j = jsonDecode(r.body) as Map<String, dynamic>;
        elev.addAll((j['elevation'] as List).map((v) => (v as num).toDouble()));
        if (mounted) setState(() {});
      }
      final cols = nx + 2;
      double z(int i, int j) => elev[(j + 1) * cols + (i + 1)];
      final out = <_Cell>[];
      for (var j = 0; j < ny; j++) {
        for (var i = 0; i < nx; i++) {
          final c = LatLng(n - (j + .5) * dLat, w + (i + .5) * dLon);
          if (!f.allParts.any((p) => pointInField(c, p.outer, p.holes))) continue;
          // центральные разности по 4 узлам вокруг центра ячейки
          final zNW = z(i, j), zNE = z(i + 1, j), zSW = z(i, j + 1), zSE = z(i + 1, j + 1);
          final dzdx = ((zNE + zSE) - (zNW + zSW)) / (2 * step); // на восток
          final dzdy = ((zNW + zNE) - (zSW + zSE)) / (2 * step); // на север
          final g = math.sqrt(dzdx * dzdx + dzdy * dzdy);
          final slope = math.atan(g) * 180 / math.pi;
          // направление спуска (куда стекает вода)
          var asp = math.atan2(-dzdx, -dzdy) * 180 / math.pi;
          if (asp < 0) asp += 360;
          out.add(_Cell([
            LatLng(n - j * dLat, w + i * dLon),
            LatLng(n - j * dLat, w + (i + 1) * dLon),
            LatLng(n - (j + 1) * dLat, w + (i + 1) * dLon),
            LatLng(n - (j + 1) * dLat, w + i * dLon),
          ], slope, asp, (zNW + zNE + zSW + zSE) / 4));
        }
      }
      if (out.isEmpty) throw Exception('Поле слишком маленькое для сетки рельефа (нужно > 30×30 м)');
      if (mounted) {
        setState(() {
          _cells = out;
          _cellM = step;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static const _classes = [
    (1.0, Color(0xFF1A9850), 'ровно, до 1°'),
    (3.0, Color(0xFF91CF60), 'пологий склон 1–3°'),
    (5.0, Color(0xFFFEE08B), 'средний 3–5° — эрозия при вспашке вдоль склона'),
    (8.0, Color(0xFFFC8D59), 'сильный 5–8° — пахать поперёк склона'),
    (90.0, Color(0xFFD73027), 'крутой > 8° — под травы/залужение'),
  ];

  Color _slopeColor(double s) => _classes.firstWhere((c) => s <= c.$1, orElse: () => _classes.last).$2;

  static const _dirNames = ['С', 'СВ', 'В', 'ЮВ', 'Ю', 'ЮЗ', 'З', 'СЗ'];
  static const _dirColors = [
    Color(0xFF3F51B5), Color(0xFF00BCD4), Color(0xFF8BC34A), Color(0xFFFFC107),
    Color(0xFFFF5722), Color(0xFFE91E63), Color(0xFF9C27B0), Color(0xFF607D8B),
  ];
  int _dir(double a) => ((a + 22.5) % 360 / 45).floor();

  @override
  Widget build(BuildContext context) {
    final f = _f;
    final a = Agro.of(context);
    final cellHa = _cellM * _cellM / 10000;
    final byClass = List<double>.filled(_classes.length, 0);
    final byDir = List<double>.filled(8, 0);
    for (final c in _cells) {
      byClass[_classes.indexWhere((k) => c.slope <= k.$1)] += cellHa;
      if (c.slope > 1) byDir[_dir(c.aspect)] += cellHa;
    }
    final mean = _cells.isEmpty ? 0.0 : _cells.fold<double>(0, (x, c) => x + c.slope) / _cells.length;
    final mx = _cells.isEmpty ? 0.0 : _cells.map((c) => c.slope).reduce(math.max);
    final zmin = _cells.isEmpty ? 0.0 : _cells.map((c) => c.elev).reduce(math.min);
    final zmax = _cells.isEmpty ? 0.0 : _cells.map((c) => c.elev).reduce(math.max);
    var dom = 0;
    for (var k = 1; k < 8; k++) {
      if (byDir[k] > byDir[dom]) dom = k;
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(f == null ? 'Уклоны' : 'Уклоны: ${f.name}'),
        actions: [IconButton(onPressed: _busy ? null : _choose, icon: const Icon(Icons.swap_horiz), tooltip: 'Другое поле')],
      ),
      body: f == null
          ? const SizedBox.shrink()
          : ListView(padding: const EdgeInsets.all(12), children: [
              if (_busy) const LinearProgressIndicator(),
              if (_err != null) Text(_err!, style: TextStyle(color: a.bad)),
              MiniMap(
                key: ValueKey('${f.id}_${_cells.length}_$_showAspect'),
                settings: widget.settings,
                fit: f.allParts.expand((p) => p.outer).toList(),
                height: 320,
                layers: [
                  PolygonLayer(polygons: [
                    for (final c in _cells)
                      Polygon(
                        points: c.rect,
                        color: (_showAspect
                                ? (c.slope <= 1 ? Colors.grey : _dirColors[_dir(c.aspect)])
                                : _slopeColor(c.slope))
                            .withValues(alpha: .6),
                      ),
                  ]),
                  fieldOutline(f),
                ],
              ),
              const SizedBox(height: 8),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Уклон'), icon: Icon(Icons.terrain)),
                  ButtonSegment(value: true, label: Text('Экспозиция'), icon: Icon(Icons.explore)),
                ],
                selected: {_showAspect},
                onSelectionChanged: (v) => setState(() => _showAspect = v.first),
              ),
              const SizedBox(height: 8),
              if (_cells.isNotEmpty)
                AgroBox(
                  title: 'Рельеф поля',
                  icon: Icons.landscape,
                  child: Column(children: [
                    InfoRow('Высота', '${zmin.round()}–${zmax.round()} м (перепад ${(zmax - zmin).round()} м)'),
                    InfoRow('Средний уклон', '${mean.toStringAsFixed(1)}° (${(math.tan(mean * math.pi / 180) * 100).toStringAsFixed(1)}%)'),
                    InfoRow('Наибольший уклон', '${mx.toStringAsFixed(1)}°'),
                    if (byDir.any((x) => x > 0))
                      InfoRow('Склоны преимущественно', '${_dirNames[dom]} (${(byDir[dom] / byDir.fold<double>(0, (x, y) => x + y) * 100).toStringAsFixed(0)}%)'),
                    const Divider(),
                    if (!_showAspect)
                      for (var k = 0; k < _classes.length; k++)
                        Row(children: [
                          Container(width: 14, height: 14, color: _classes[k].$2),
                          const SizedBox(width: 8),
                          Expanded(child: Text(_classes[k].$3, style: const TextStyle(fontSize: 13))),
                          Text(fmtHa(byClass[k])),
                        ])
                    else
                      for (var k = 0; k < 8; k++)
                        Row(children: [
                          Container(width: 14, height: 14, color: _dirColors[k]),
                          const SizedBox(width: 8),
                          Expanded(child: Text('склон на ${_dirNames[k]}', style: const TextStyle(fontSize: 13))),
                          Text(fmtHa(byDir[k])),
                        ]),
                  ]),
                ),
              Text(
                'Сетка ${_cellM.round()} м, рельеф Copernicus DEM (≈30–90 м) — для общих выводов: где возможна эрозия, '
                'куда стекает вода, какие склоны раньше прогреваются (южные) и дольше держат влагу (северные).',
                style: TextStyle(color: a.muted, fontSize: 12),
              ),
            ]),
    );
  }
}
