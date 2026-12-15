import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../agro/agro_store.dart';
import '../data/storage.dart';
import '../data/units.dart';
import '../geo/geom_ops.dart';
import '../geo/poly.dart';
import '../geo/split.dart';
import '../gps/position.dart';
import '../map/layers.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'agro/agro_common.dart' show seasonFields, pickField;
import 'agro/journal_screen.dart' show WorkEditor;

/// «Агроуказатель»: параллельное вождение по линиям AB и учёт обработанной площади.
class AgroGuideScreen extends StatefulWidget {
  final AppSettings settings;
  const AgroGuideScreen({super.key, required this.settings});

  @override
  State<AgroGuideScreen> createState() => _AgroGuideScreenState();
}

class _AgroGuideScreenState extends State<AgroGuideScreen> with SafeSetState {
  final _mc = MapController();
  late final ActiveLayers _layers = activeLayers(widget.settings);
  StreamSubscription<GpsFix>? _sub;
  GpsFix? _fix;
  LatLng? _a, _b;
  double _shift = 0; // ручной сдвиг линии, м
  bool _recording = false;
  final List<LatLng> _track = [];
  final List<Shape> _chunks = []; // обработанные участки
  int _chunkStart = 0;
  double _uniqueArea = 0;
  bool _follow = true;
  String? _error;
  // поле и поворотная полоса
  FieldRecord? _field;
  int _hlPasses = 1; // проходов в поворотной полосе
  List<Shape> _band = [];
  List<Shape> _work = [];
  bool _edgeMode = false; // обвод края вместо гонов
  double _fieldPct = 0;
  // пропуски и перекрытия
  String? _warn;
  DateTime _lastWarnCheck = DateTime(2000);
  DateTime _lastBeep = DateTime(2000);

  double get _w => widget.settings.implementWidth;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final err = await PositionService.instance.ensurePermission();
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    _sub = PositionService.instance.stream(background: true).listen(_onFix, onError: (e) {
      setState(() => _error = '$e');
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _onFix(GpsFix f) {
    final p = LatLng(f.lat, f.lon);
    setState(() {
      _fix = f;
      _error = null;
      if (_recording && f.accuracy < 15 && (_track.isEmpty || const Distance()(_track.last, p) >= 1.5)) {
        _track.add(p);
        if (_track.length - _chunkStart >= 25) _closeChunk();
      }
      final now = DateTime.now();
      if (_recording && now.difference(_lastWarnCheck).inMilliseconds > 900) {
        _lastWarnCheck = now;
        _warn = _checkSkipOverlap(f);
        if (_warn != null && now.difference(_lastBeep).inSeconds >= 3) {
          _lastBeep = now;
          NativeBridge.beep(ms: 250);
        }
      }
      if (!_recording) _warn = null;
    });
    if (_follow) {
      try {
        _mc.move(p, _mc.camera.zoom < 15 ? 17 : _mc.camera.zoom);
      } catch (_) {}
    }
  }

  void _closeChunk() {
    if (_track.length - _chunkStart < 2) return;
    final part = _track.sublist(math.max(0, _chunkStart - 1));
    try {
      _chunks.addAll(coverage(part, _w));
    } catch (_) {}
    _chunkStart = _track.length;
  }

  Future<void> _recalcUnique() async {
    _closeChunk();
    if (_chunks.isEmpty) return;
    try {
      final u = unionShapes(_chunks);
      setState(() => _uniqueArea = u?.area ?? sumArea(_chunks));
    } catch (_) {
      setState(() => _uniqueArea = sumArea(_chunks));
    }
    final fl = _field;
    if (fl != null && fl.area > 0) {
      try {
        final u = unionAll(_chunks);
        var c = 0.0;
        for (final part in fl.allParts) {
          for (final x in u) {
            c += intersectionArea(Shape(part.outer, part.holes), x);
          }
        }
        setState(() => _fieldPct = (c / fl.area * 100).clamp(0.0, 100.0));
      } catch (_) {}
    }
  }

  /// Пропуск или перекрытие с уже обработанным (по точкам сбоку от агрегата).
  String? _checkSkipOverlap(GpsFix f) {
    if (_chunks.length < 2 || f.speed < 0.7 || f.heading < 0) return null;
    final older = _chunks.sublist(0, _chunks.length - 1); // последний кусок — текущий проход
    const d = Distance();
    final p = LatLng(f.lat, f.lon);
    bool covered(LatLng q) => older.any((c) {
          final b = _box(c);
          if (q.latitude < b[0] || q.latitude > b[2] || q.longitude < b[1] || q.longitude > b[3]) return false;
          return pointInField(q, c.outer, c.holes);
        });
    final half = _w / 2;
    for (final (side, name) in [(-90.0, 'слева'), (90.0, 'справа')]) {
      final brg = f.heading + side;
      if (covered(d.offset(p, half - 0.4, brg))) {
        // насколько заходим на обработанное
        var o = 0.4;
        for (final x in [1.0, 2.0, 3.0]) {
          if (x < half && covered(d.offset(p, half - x, brg))) o = x;
        }
        return 'ПЕРЕКРЫТИЕ $name ≥ ${o.toStringAsFixed(1)} м';
      }
      if (!covered(d.offset(p, half + 0.4, brg))) {
        for (final x in [1.0, 2.0, 3.5, 5.0]) {
          if (x > _w) break;
          if (covered(d.offset(p, half + x, brg))) return 'ПРОПУСК $name ≈ ${x.toStringAsFixed(1)} м';
        }
      }
    }
    return null;
  }

  // рамки полос обработки: быстрая отсечка перед точной проверкой
  static final _boxes = Expando<List<double>>();
  static List<double> _box(Shape c) => _boxes[c] ??= () {
        var s = 90.0, w = 180.0, n = -90.0, e = -180.0;
        for (final p in c.outer) {
          if (p.latitude < s) s = p.latitude;
          if (p.latitude > n) n = p.latitude;
          if (p.longitude < w) w = p.longitude;
          if (p.longitude > e) e = p.longitude;
        }
        return [s, w, n, e];
      }();

  /// Обвод края: отклонение от середины ближайшего круга поворотной полосы (м, + — дальше от края).
  (double, int)? _edgeGuidance() {
    final fl = _field, f = _fix;
    if (fl == null || f == null) return null;
    final p = LatLng(f.lat, f.lon);
    var best = double.infinity;
    for (final part in fl.allParts) {
      final (dd, _) = distanceToBoundary(p, part.outer);
      if (dd < best) best = dd;
    }
    if (!best.isFinite) return null;
    final k = (best / _w).floor().clamp(0, math.max(0, _hlPasses - 1)).toInt();
    return (best - (k + 0.5) * _w, k);
  }

  Future<void> _chooseField() async {
    final list = await seasonFields(widget.settings.currentSeason);
    if (!mounted) return;
    final f = await pickField(context, list, title: 'Поле для работы');
    if (f == null) return;
    setState(() => _field = f);
    _rebuildHeadland();
    final pts = f.allParts.expand((x) => x.outer).toList();
    try {
      _mc.fitCamera(CameraFit.bounds(bounds: LatLngBounds.fromPoints(pts), padding: const EdgeInsets.all(30)));
      _follow = false;
    } catch (_) {}
  }

  void _rebuildHeadland() {
    final f = _field;
    if (f == null) return;
    final band = <Shape>[], work = <Shape>[];
    for (final part in f.allParts) {
      try {
        final (w, b) = headland(Shape(part.outer, part.holes), _hlPasses * _w);
        work.addAll(w);
        band.addAll(b);
      } catch (_) {}
    }
    setState(() {
      _band = band;
      _work = work;
    });
  }

  /// Линия AB вдоль самой длинной стороны рабочей части поля; первый гон — в половине захвата от неё.
  void _abFromField() {
    final ring = _work.isNotEmpty ? (_work..sort((a, b) => b.area.compareTo(a.area))).first.outer : _field?.points;
    if (ring == null || ring.length < 3) {
      toast(context, 'Сначала выберите поле');
      return;
    }
    const d = Distance();
    var bi = 0;
    var bl = 0.0;
    for (var i = 0; i < ring.length; i++) {
      final l = d(ring[i], ring[(i + 1) % ring.length]);
      if (l > bl) {
        bl = l;
        bi = i;
      }
    }
    final a = ring[bi], b = ring[(bi + 1) % ring.length];
    // с какой стороны от A→B лежит поле
    final mid = LatLng((a.latitude + b.latitude) / 2, (a.longitude + b.longitude) / 2);
    final brg = d.bearing(a, b);
    final right = d.offset(mid, 2, brg + 90);
    final inside = pointInPolygon(right, ring);
    setState(() {
      _a = a;
      _b = b;
      _shift = inside ? _w / 2 : -_w / 2;
      _edgeMode = false;
    });
    toast(context, 'Линия AB — вдоль стороны ${bl.toStringAsFixed(0)} м, первый гон в ${(_w / 2).toStringAsFixed(1)} м от неё');
  }

  /// Смещение от ближайшей линии (м, + вправо), номер прохода.
  (double, int)? _guidance() {
    final a = _a, b = _b, f = _fix;
    if (a == null || b == null || f == null) return null;
    final pr = LocalProj(a);
    final pa = pr.fwd(a), pb = pr.fwd(b), pp = pr.fwd(LatLng(f.lat, f.lon));
    final dx = pb.x - pa.x, dy = pb.y - pa.y;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len < 1) return null;
    // нормаль вправо от направления A→B
    final nx = dy / len, ny = -dx / len;
    final d = (pp.x - pa.x) * nx + (pp.y - pa.y) * ny - _shift;
    final k = (d / _w).round();
    return (d - k * _w, k);
  }

  List<Polyline> _lines() {
    final a = _a, b = _b;
    if (a == null || b == null) return [];
    final pr = LocalProj(a);
    final pa = pr.fwd(a), pb = pr.fwd(b);
    final dx = pb.x - pa.x, dy = pb.y - pa.y;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len < 1) return [];
    final ux = dx / len, uy = dy / len, nx = uy, ny = -ux;
    final g = _guidance();
    final center = g?.$2 ?? 0;
    final out = <Polyline>[];
    for (var k = center - 6; k <= center + 6; k++) {
      final off = k * _w + _shift;
      final p1 = math.Point(pa.x + nx * off - ux * 3000, pa.y + ny * off - uy * 3000);
      final p2 = math.Point(pa.x + nx * off + ux * 3000, pa.y + ny * off + uy * 3000);
      out.add(Polyline(
        points: [pr.inv(p1), pr.inv(p2)],
        color: k == center ? Brand.goldLight : Colors.white.withValues(alpha: .55),
        strokeWidth: k == center ? 3.5 : 1.5,
      ));
    }
    return out;
  }

  void _setPoint(bool isA) {
    final f = _fix;
    if (f == null) {
      toast(context, 'Нет сигнала GPS');
      return;
    }
    HapticFeedback.mediumImpact();
    setState(() {
      if (isA) {
        _a = LatLng(f.lat, f.lon);
      } else {
        _b = LatLng(f.lat, f.lon);
      }
      _shift = 0;
    });
  }

  /// Обработанный участок → запись журнала работ с площадью и контуром по GPS.
  /// Через синхронизацию запись попадает в «Учёт хозяйства» (план/факт работ по полю).
  Future<void> _saveWork() async {
    if (_chunks.isEmpty) {
      toast(context, 'Ещё ничего не обработано');
      return;
    }
    var field = _field;
    if (field == null) {
      final list = await seasonFields(widget.settings.currentSeason);
      if (!mounted) return;
      field = await pickField(context, list, title: 'Для какого поля работа?');
      if (field == null || !mounted) return;
    }
    final shapes = unionAll(_chunks);
    final area = sumArea(shapes);
    final draft = WorkEntry(
      id: AgroStore.newId(),
      fieldId: field.id,
      lineage: field.lineage,
      season: field.season,
      date: DateTime.now(),
      kind: WorkKind.tillage,
      areaHa: double.parse((area / 10000).toStringAsFixed(2)),
      note: 'Записано агроуказателем, ширина агрегата ${_w.toStringAsFixed(1)} м',
      source: 'guide',
      contour: [
        for (final sh in shapes) [for (final p in sh.outer) [p.latitude, p.longitude]],
      ],
    );
    final res = await Navigator.push<WorkEntry>(
      context,
      MaterialPageRoute(builder: (_) => WorkEditor(settings: widget.settings, entry: draft, field: field)),
    );
    if (res == null) return;
    final d = await AgroStore.load();
    d.works.removeWhere((e) => e.id == res.id);
    d.works.add(res);
    await AgroStore.save(d);
    if (mounted) toast(context, 'Работа записана в журнал');
  }

  Future<void> _editWidth() async {
    final c = TextEditingController(text: _w.toStringAsFixed(1));
    final v = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ширина захвата агрегата'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(suffixText: 'м'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, double.tryParse(c.text.replaceAll(',', '.'))),
              child: const Text('OK')),
        ],
      ),
    );
    if (v != null && v > 0.5) {
      setState(() => widget.settings.implementWidth = v);
      await widget.settings.save();
      _rebuildHeadland();
    }
  }

  Future<void> _saveCoverage() async {
    _closeChunk();
    if (_chunks.isEmpty) {
      toast(context, 'Обработанной площади пока нет');
      return;
    }
    Shape? u;
    try {
      u = unionShapes(_chunks);
    } catch (_) {}
    final shapes = u != null ? [u] : _chunks;
    final now = DateTime.now();
    final recs = [
      for (var i = 0; i < shapes.length; i++)
        FieldRecord(
          id: FieldStore.newId(),
          name: 'Обработано ${now.day}.${now.month} ${shapes.length > 1 ? '#${i + 1}' : ''}'.trim(),
          type: MeasureType.area,
          points: shapes[i].outer,
          holes: shapes[i].holes,
          created: now,
          season: widget.settings.currentSeason,
          group: 'Обработка',
          color: 0xFF03A9F4,
          note: 'Агроуказатель, ширина ${_w.toStringAsFixed(1)} м',
        ),
    ];
    await FieldStore.addAll(recs);
    if (mounted) toast(context, 'Сохранено в «Мои замеры», группа «Обработка»');
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final eg = _edgeMode ? _edgeGuidance() : null;
    final g = _edgeMode ? null : _guidance();
    final f = _fix;
    final off = _edgeMode ? eg?.$1 : g?.$1;
    final absOff = off?.abs() ?? 0;
    final barColor = off == null
        ? Colors.grey
        : absOff < 0.3
            ? Colors.green.shade600
            : absOff < 1
                ? Colors.amber.shade700
                : Colors.red.shade600;
    final covered = sumArea(_chunks);

    return Scaffold(
      appBar: AppBar(title: const Text('Агроуказатель'), actions: [
        IconButton(
          tooltip: 'Записать обработанный участок в журнал работ',
          onPressed: _chunks.isEmpty ? null : _saveWork,
          icon: const Icon(Icons.playlist_add_check),
        ),
        IconButton(
          tooltip: 'Ширина агрегата',
          onPressed: _editWidth,
          icon: const Icon(Icons.straighten),
        ),
      ]),
      body: Column(children: [
        // световая полоса
        Container(
          color: barColor,
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
          child: Row(children: [
            Icon(!_edgeMode && off != null && off > 0.3 ? Icons.arrow_back : Icons.circle_outlined, color: Colors.white, size: 34),
            Expanded(
              child: Column(children: [
                Text(
                  _edgeMode
                      ? (off == null
                          ? (_field == null ? 'Выберите поле' : 'Ожидание GPS')
                          : absOff < 0.3
                              ? 'ПО КРАЮ ✓'
                              : '${off > 0 ? 'К КРАЮ' : 'ОТ КРАЯ'} ${(absOff * 100).toStringAsFixed(0)} см')
                      : off == null
                          ? (_a == null ? 'Поставьте точку A' : (_b == null ? 'Проедьте и поставьте точку B' : 'Ожидание GPS'))
                          : '${off > 0 ? 'ВЛЕВО' : (off < 0 ? 'ВПРАВО' : 'ПРЯМО')} ${(absOff * 100).toStringAsFixed(0)} см',
                  style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.bold),
                ),
                if (g != null)
                  Text('Проход ${g.$2 >= 0 ? '+' : ''}${g.$2} · ширина ${_w.toStringAsFixed(1)} м',
                      style: const TextStyle(color: Colors.white, fontSize: 14)),
                if (eg != null)
                  Text('Обвод края: круг ${eg.$2 + 1} из $_hlPasses · ширина ${_w.toStringAsFixed(1)} м',
                      style: const TextStyle(color: Colors.white, fontSize: 14)),
              ]),
            ),
            Icon(!_edgeMode && off != null && off < -0.3 ? Icons.arrow_forward : Icons.circle_outlined, color: Colors.white, size: 34),
          ]),
        ),
        if (_warn != null)
          Container(
            width: double.infinity,
            color: _warn!.startsWith('ПРОПУСК') ? Colors.deepOrange : Colors.purple,
            padding: const EdgeInsets.all(8),
            child: Text(_warn!, textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800)),
          ),
        if (_error != null)
          Container(width: double.infinity, color: Colors.red.shade100, padding: const EdgeInsets.all(8), child: Text(_error!)),
        Expanded(
          child: Stack(children: [
            FlutterMap(
              mapController: _mc,
              options: MapOptions(
                initialCenter: f != null ? LatLng(f.lat, f.lon) : const LatLng(50, 62),
                initialZoom: f != null ? 17 : 4,
                maxZoom: 21,
                onPositionChanged: (_, gesture) {
                  if (gesture && _follow) setState(() => _follow = false);
                },
              ),
              children: [
                for (final l in _layers.base) l.layer,
                if (_field != null)
                  PolygonLayer(polygons: [
                    for (final b in _band)
                      Polygon(
                        points: b.outer,
                        holePointsList: b.holes.isEmpty ? null : b.holes,
                        color: Colors.orange.withValues(alpha: .22),
                      ),
                    for (final part in _field!.allParts)
                      Polygon(
                        points: part.outer,
                        holePointsList: part.holes.isEmpty ? null : part.holes,
                        color: Colors.transparent,
                        borderColor: Colors.white,
                        borderStrokeWidth: 2.5,
                      ),
                    for (final w in _work)
                      Polygon(points: w.outer, color: Colors.transparent, borderColor: Colors.orangeAccent, borderStrokeWidth: 1.5),
                  ]),
                PolygonLayer(polygons: [
                  for (final c in _chunks)
                    Polygon(
                      points: c.outer,
                      holePointsList: c.holes,
                      color: Colors.lightBlueAccent.withValues(alpha: .35),
                      borderColor: Colors.lightBlueAccent.withValues(alpha: .6),
                      borderStrokeWidth: 1,
                    ),
                ]),
                PolylineLayer(polylines: [
                  if (!_edgeMode) ..._lines(),
                  if (_track.length - _chunkStart >= 1 && _track.length >= 2)
                    Polyline(
                        points: _track.sublist(math.max(0, _chunkStart - 1)),
                        color: Colors.lightBlueAccent,
                        strokeWidth: 3),
                ]),
                MarkerLayer(markers: [
                  if (_a != null) Marker(point: _a!, child: const _Pin('A')),
                  if (_b != null) Marker(point: _b!, child: const _Pin('B')),
                  if (f != null)
                    Marker(
                      point: LatLng(f.lat, f.lon),
                      width: 30,
                      height: 30,
                      child: Transform.rotate(
                        angle: (f.heading < 0 ? 0 : f.heading) * math.pi / 180,
                        child: const Icon(Icons.navigation, color: Colors.orangeAccent, size: 30),
                      ),
                    ),
                ]),
              ],
            ),
            Positioned(
              right: 10,
              top: 10,
              child: FloatingActionButton.small(
                heroTag: 'follow',
                onPressed: () => setState(() => _follow = true),
                backgroundColor: _follow ? SemColors.warn : null,
                child: const Icon(Icons.gps_fixed),
              ),
            ),
            Positioned(
              left: 10,
              top: 10,
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(f == null ? 'GPS: нет' : 'GPS: ±${f.accuracy.toStringAsFixed(f.accuracy < 1 ? 2 : 1)} м · ${f.qualityName}',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    if (f != null) Text('${(f.speed * 3.6).toStringAsFixed(1)} км/ч', style: const TextStyle(fontSize: 12)),
                    Text('Обработано: ${fmtArea(covered, s.areaUnit)}', style: const TextStyle(fontSize: 12)),
                    if (_uniqueArea > 0)
                      Text('Без перекрытий: ${fmtArea(_uniqueArea, s.areaUnit)}', style: const TextStyle(fontSize: 12)),
                    if (_field != null) Text('${_field!.name}: обработано ${_fieldPct.toStringAsFixed(0)}%', style: const TextStyle(fontSize: 12)),
                  ]),
                ),
              ),
            ),
          ]),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(
                onPressed: _chooseField,
                icon: const Icon(Icons.grass),
                label: Text(_field == null ? 'Поле' : _field!.name, overflow: TextOverflow.ellipsis),
              ),
              if (_field != null) ...[
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: true, label: Text('Обвод края')),
                    ButtonSegment(value: false, label: Text('Гоны AB')),
                  ],
                  selected: {_edgeMode},
                  onSelectionChanged: (v) => setState(() => _edgeMode = v.first),
                ),
                PopupMenuButton<int>(
                  tooltip: 'Кругов поворотной полосы',
                  onSelected: (v) {
                    setState(() => _hlPasses = v);
                    _rebuildHeadland();
                  },
                  itemBuilder: (_) => [
                    for (final n in [1, 2, 3, 4]) PopupMenuItem(value: n, child: Text('$n круг(а) · ${(n * _w).toStringAsFixed(0)} м')),
                  ],
                  child: Chip(label: Text('Полоса: $_hlPasses × ${_w.toStringAsFixed(0)} м')),
                ),
                if (!_edgeMode) OutlinedButton(onPressed: _abFromField, child: const Text('AB по полю')),
              ],
              OutlinedButton(onPressed: () => _setPoint(true), child: const Text('Точка A')),
              OutlinedButton(onPressed: _a == null ? null : () => _setPoint(false), child: const Text('Точка B')),
              IconButton.outlined(
                tooltip: 'Сдвинуть линию влево на 10 см',
                onPressed: _b == null ? null : () => setState(() => _shift -= 0.1),
                icon: const Icon(Icons.keyboard_double_arrow_left),
              ),
              IconButton.outlined(
                tooltip: 'Сдвинуть линию вправо на 10 см',
                onPressed: _b == null ? null : () => setState(() => _shift += 0.1),
                icon: const Icon(Icons.keyboard_double_arrow_right),
              ),
              FilledButton.icon(
                style: _recording ? FilledButton.styleFrom(backgroundColor: Colors.red.shade700, foregroundColor: Colors.white) : null,
                onPressed: () {
                  setState(() {
                    if (_recording) _closeChunk();
                    _recording = !_recording;
                    _chunkStart = _track.length;
                  });
                  if (!_recording) _recalcUnique();
                },
                icon: Icon(_recording ? Icons.pause : Icons.brush),
                label: Text(_recording ? 'Пауза' : 'Учёт площади'),
              ),
              OutlinedButton.icon(onPressed: _saveCoverage, icon: const Icon(Icons.save_outlined), label: const Text('Сохранить')),
              TextButton(
                onPressed: () => setState(() {
                  _a = _b = null;
                  _track.clear();
                  _chunks.clear();
                  _chunkStart = 0;
                  _uniqueArea = 0;
                  _recording = false;
                }),
                child: const Text('Сброс'),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

class _Pin extends StatelessWidget {
  final String t;
  const _Pin(this.t);

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(color: Brand.gold, shape: BoxShape.circle, border: Border.all(color: Colors.black)),
        alignment: Alignment.center,
        child: Text(t, style: const TextStyle(fontWeight: FontWeight.bold)),
      );
}
