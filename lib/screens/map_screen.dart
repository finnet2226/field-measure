import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_bus.dart';
import '../cadastre/cadastre.dart';
import '../data/crops.dart';
import '../data/map_print.dart';
import '../data/storage.dart';
import '../data/units.dart';
import '../fort/fort_client.dart';
import '../fort/fort_service.dart';
import '../geo/compass.dart';
import '../geo/coords.dart';
import '../geo/geom_ops.dart';
import '../geo/measure.dart';
import '../geo/poly.dart';
import '../geo/split.dart';
import '../geo/track_tools.dart';
import '../gps/position.dart';
import '../map/layers.dart';
import '../map/shifted_layer.dart';
import '../map/tiles.dart';
import '../ui/theme.dart';
import '../ui/drop_handle.dart';
import '../ui/sync_status.dart';
import '../ui/widgets.dart';
import 'agro/field_card_screen.dart';
import 'cadastre_screens.dart';
import 'fort_screen.dart';
import 'gps_average_dialog.dart';
import 'navigate_screen.dart';
import 'offline_screen.dart';
import 'record_editor.dart';
import 'passport_action.dart';
import 'route_screen.dart';
import 'slope_screen.dart';

enum Mode { view, draw, gps, poi }

class MapScreen extends StatefulWidget {
  final AppSettings settings;
  const MapScreen({super.key, required this.settings});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _Snapshot {
  final List<LatLng> pts;
  final List<List<LatLng>> holes;
  _Snapshot(this.pts, this.holes);
}

class _MapScreenState extends State<MapScreen> with SafeSetState {
  final _mc = MapController();
  final _miniMc = MapController();
  final _mapKey = GlobalKey();
  late final AppSettings _s = widget.settings;
  ActiveLayers? _layers;
  LayerSpec? _miniBase;
  String _layerSig = '';
  List<FieldRecord> _saved = [];

  Mode _mode = Mode.view; // по умолчанию «Обзор»: касание карты ничего не рисует
  MeasureType _kind = MeasureType.area;
  final List<LatLng> _pts = [];
  final List<List<LatLng>> _holes = [];
  final List<LatLng> _holeDraft = [];
  bool _holeMode = false;
  FieldRecord? _cutFor;
  final List<LatLng> _cutPts = [];
  final List<_Snapshot> _history = [];
  FieldRecord? _editing;
  int? _selected;
  int? _dragIndex;
  (int, int)? _selHole; // выбранная точка выреза: (вырез, точка)
  String? _calibKey; // калибруемый слой
  String _calibTitle = '';
  double _calibStep = 1.0;
  (int, int)? _dragHole;
  FieldRecord? _picked; // выделенное поле (всплывающая карточка)
  bool _cardOpen = false;
  bool _cardMini = false; // карточка свёрнута в полоску
  final Set<String> _fCrops = {}; // быстрые фильтры карты
  final Set<String> _fGroups = {};
  final _keys = FocusNode(debugLabel: 'map-keys');
  final _printKey = GlobalKey(); // снимок карты для печати

  // GPS
  StreamSubscription<GpsFix>? _gpsSub;
  bool _recording = false;
  bool _paused = false;
  DateTime _stillSince = DateTime.now();
  DateTime _lastBeep = DateTime(2000);
  DateTime _lastMove = DateTime(2000);
  LatLng? _lastRaw;
  GpsFix? _fix;
  LatLng? _me;

  LatLng? _infoPoint;
  LatLng? _searchPoint;
  bool _loadingInfo = false;
  LatLng _center = const LatLng(50.0, 62.0);
  double _zoom = 4;
  LatLngBounds? _visible;

  // компас
  CompassService? _compass;
  StreamSubscription<double>? _compassSub;
  bool _followHeading = false;
  double _rotation = 0;
  DateTime _lastRotate = DateTime(2000);

  final Map<String, List<List<LatLng>>> _hatchCache = {};
  static const _distance = Distance();

  @override
  void initState() {
    super.initState();
    _reloadSaved();
    AppBus.mapAction.addListener(_onBusAction);
    AppBus.dataChanged.addListener(_reloadSaved);
    AppBus.fitPoints.addListener(_onFit);
    AppBus.calibrateLayers.addListener(_startCalibration);
    AppBus.calibrateGps.addListener(_startGpsCalibration);
    AppBus.hover.addListener(_onHover);
    AppBus.startDraw.addListener(_onStartDraw);
    AppBus.openSearch.addListener(_onOpenSearch);
  }

  void _onHover() {
    if (mounted) setState(() {});
  }

  void _onStartDraw() {
    if (!mounted) return;
    setState(() {
      _mode = Mode.draw;
      _kind = MeasureType.area;
      _picked = null;
    });
    toast(context, 'Касайтесь карты, чтобы ставить точки контура');
  }

  void _onOpenSearch() {
    if (mounted) _unifiedSearch();
  }

  /// Показать все поля на экране (по центру вида).
  void _fitAllFields() {
    var list = _visibleSaved.where((f) => f.type == MeasureType.area && !f.isStrip).toList();
    if (list.isEmpty) list = _visibleSaved;
    if (list.isEmpty) list = _saved.where((f) => !f.archived).toList();
    final pts = [for (final f in list) for (final p in f.allParts) ...p.outer];
    if (pts.isEmpty) {
      toast(context, 'Нет сохранённых полей');
      return;
    }
    try {
      if (pts.length == 1) {
        _mc.move(pts.first, 16);
      } else {
        _mc.fitCamera(CameraFit.bounds(bounds: LatLngBounds.fromPoints(pts), padding: const EdgeInsets.all(48)));
      }
    } catch (_) {}
  }

  void _onFit() {
    final pts = AppBus.fitPoints.value;
    if (pts == null || pts.isEmpty) return;
    AppBus.fitPoints.value = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        if (pts.length == 1) {
          _mc.move(pts.first, 16);
        } else {
          _mc.fitCamera(CameraFit.bounds(bounds: LatLngBounds.fromPoints(pts), padding: const EdgeInsets.all(60)));
        }
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    AppBus.mapAction.removeListener(_onBusAction);
    AppBus.dataChanged.removeListener(_reloadSaved);
    AppBus.fitPoints.removeListener(_onFit);
    AppBus.calibrateLayers.removeListener(_startCalibration);
    AppBus.calibrateGps.removeListener(_startGpsCalibration);
    AppBus.hover.removeListener(_onHover);
    AppBus.startDraw.removeListener(_onStartDraw);
    AppBus.openSearch.removeListener(_onOpenSearch);
    _keys.dispose();
    _gpsSub?.cancel();
    _compassSub?.cancel();
    _compass?.dispose();
    super.dispose();
  }

  Future<void> _reloadSaved() async {
    final saved = await FieldStore.load();
    if (mounted) setState(() => _saved = saved);
  }

  /// Слои пересоздаются только при смене настроек (иначе карта мигает).
  ActiveLayers get _active {
    final cl = _s.activeCustomLayer >= 0 && _s.activeCustomLayer < _s.customLayers.length
        ? _s.customLayers[_s.activeCustomLayer].toJson()
        : null;
    final sig = jsonEncode([_s.baseMap, _s.cadastre.index, _s.gov4cDistrict, _s.gov4cEpsg, cl]);
    if (_layers == null || sig != _layerSig) {
      _layers = activeLayers(_s);
      _miniBase = baseSpecs(_s.baseMap).first;
      _layerSig = sig;
    }
    return _layers!;
  }

  void _haptic([bool strong = false]) {
    if (!_s.haptics) return;
    strong ? HapticFeedback.heavyImpact() : HapticFeedback.selectionClick();
  }

  double get _mpp => metersPerPixel(_center.latitude, _zoom);

  // ================= действия из других вкладок =================

  void _onBusAction() {
    final a = AppBus.mapAction.value;
    if (a == null) return;
    AppBus.mapAction.value = null;
    WidgetsBinding.instance.addPostFrameCallback((_) => _applyAction(a));
  }

  void _applyAction(FieldAction a) {
    if (a.records.isEmpty) return;
    final r = a.records.first;
    setState(() {
      _picked = null;
      _cutFor = null;
      _cutPts.clear();
      if (a.kind == MapActionKind.edit && r.type != MeasureType.poi) {
        _editing = r.copy();
        _kind = r.type;
        _mode = Mode.draw;
        _pts
          ..clear()
          ..addAll(r.points);
        _holes
          ..clear()
          ..addAll(r.holes.map((h) => List<LatLng>.of(h)));
        _history.clear();
        _selected = null;
      } else if (a.kind == MapActionKind.cut && r.type == MeasureType.area) {
        _cutFor = r;
        _mode = Mode.draw;
      } else if (a.records.length == 1) {
        _picked = r;
        _mode = Mode.view;
      }
    });
    final allPts = a.records.expand((e) => [...e.points, ...e.parts.expand((x) => x.outer)]).toList();
    if (allPts.isEmpty) return;
    if (a.kind == MapActionKind.edit && r.multiPart) {
      WidgetsBinding.instance.addPostFrameCallback(
          (_) => toast(context, 'Поле из ${r.parts.length + 1} частей: правится основная часть, остальные сохранятся'));
    }
    try {
      if (allPts.length == 1) {
        _mc.move(allPts.first, 17);
      } else {
        _mc.fitCamera(CameraFit.bounds(bounds: LatLngBounds.fromPoints(allPts), padding: const EdgeInsets.all(70)));
      }
    } catch (_) {}
  }

  // ================= правка точек с отменой =================

  void _push() {
    _history.add(_Snapshot(List.of(_pts), _holes.map((h) => List<LatLng>.of(h)).toList()));
    if (_history.length > 200) _history.removeAt(0);
  }

  void _undo() {
    if (_holeMode && _holeDraft.isNotEmpty) {
      setState(() => _holeDraft.removeLast());
      return;
    }
    if (_cutFor != null && _cutPts.isNotEmpty) {
      setState(() => _cutPts.removeLast());
      return;
    }
    if (_history.isEmpty) return;
    _haptic();
    setState(() {
      final h = _history.removeLast();
      _pts
        ..clear()
        ..addAll(h.pts);
      _holes
        ..clear()
        ..addAll(h.holes);
      _selected = null;
    });
  }

  Iterable<LatLng> get _snapCandidates sync* {
    for (final f in _visibleSaved) {
      if (f.type == MeasureType.poi) continue;
      yield* f.points;
      for (final h in f.holes) {
        yield* h;
      }
    }
  }

  LatLng _snap(LatLng p, {Iterable<LatLng> extra = const []}) {
    if (!_s.snapping) return p;
    final s = snapTo(p, [..._snapCandidates, ...extra], _mpp * _s.snapPx);
    if (s != null) {
      _haptic();
      return s;
    }
    return p;
  }

  void _addPoint(LatLng p) {
    setState(() {
      _push();
      _pts.add(p);
      _selected = null;
    });
    _haptic();
  }

  void _insertAt(int i, LatLng p) {
    setState(() {
      _push();
      _pts.insert(i, p);
      _selected = i;
    });
    _haptic();
  }

  void _removeSelected() {
    final i = _selected;
    if (i == null || i >= _pts.length) return;
    setState(() {
      _push();
      _pts.removeAt(i);
      _selected = null;
    });
  }

  void _moveSelectedToCenter() {
    final i = _selected;
    if (i == null || i >= _pts.length) return;
    setState(() {
      _push();
      _pts[i] = _mc.camera.center;
    });
  }

  /// Для полей из нескольких частей: какую часть сейчас править.
  Widget _partSwitcher() {
    final e = _editing!;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Wrap(spacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text('Часть:', style: TextStyle(color: Agro.of(context).onMapPanel)),
        const ChoiceChip(label: Text('текущая'), selected: true, onSelected: null),
        for (var k = 0; k < e.parts.length; k++)
          ActionChip(
            label: Text('${k + 2}'),
            onPressed: () => setState(() {
              // меняем местами: текущая правка уходит в части, выбранная часть — в правку
              final cur = FieldPart(List.of(_pts), _holes.map((h) => List.of(h)).toList());
              final next = e.parts[k];
              e.parts[k] = cur;
              _pts
                ..clear()
                ..addAll(next.outer);
              _holes
                ..clear()
                ..addAll(next.holes.map((h) => List<LatLng>.of(h)));
              _history.clear();
              _selected = null;
              _selHole = null;
            }),
          ),
      ]),
    );
  }

  void _clear() {
    setState(() {
      if (_pts.isNotEmpty || _holes.isNotEmpty) _push();
      _pts.clear();
      _holes.clear();
      _holeDraft.clear();
      _holeMode = false;
      _selected = null;
    });
  }

  void _cancelEditing() {
    setState(() {
      _mode = Mode.view;
      _editing = null;
      _pts.clear();
      _holes.clear();
      _history.clear();
      _selected = null;
      _holeMode = false;
    });
  }

  LatLng? _globalToLatLng(Offset global) {
    final box = _mapKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return null;
    return _mc.camera.offsetToCrs(box.globalToLocal(global));
  }

  // ================= GPS =================

  Future<bool> _ensurePermission() async {
    final err = await PositionService.instance.ensurePermission();
    if (err != null) {
      if (mounted) toast(context, err);
      return false;
    }
    return true;
  }

  Future<void> _locateMe() async {
    try {
      final f = await PositionService.instance.current();
      if (f == null) return;
      setState(() {
        _fix = f;
        _me = LatLng(f.lat, f.lon);
      });
      _mc.move(_me!, _mc.camera.zoom < 15 ? 17 : _mc.camera.zoom);
    } catch (e) {
      if (mounted) toast(context, 'Не удалось получить координаты: ${e.toString().replaceFirst('Exception: ', '')}');
    }
  }

  /// Точка по GPS: с усреднением (если включено) или по одному замеру.
  Future<LatLng?> _gpsFix() async {
    if (!await _ensurePermission()) return null;
    if (_s.gpsAveraging) {
      if (!mounted) return null;
      final r = await GpsAverageDialog.show(context, _s.gpsAvgSeconds, _s.gpsMinAccuracy);
      if (r == null) return null;
      setState(() => _me = r.point);
      if (mounted) toast(context, 'Усреднено ${r.samples} замеров, ±${r.accuracy.toStringAsFixed(2)} м');
      return r.point;
    }
    try {
      final f = await PositionService.instance.current();
      if (f == null) return null;
      if (mounted) toast(context, 'Точность ±${f.accuracy.toStringAsFixed(1)} м');
      return LatLng(f.lat, f.lon);
    } catch (e) {
      if (mounted) toast(context, '$e');
      return null;
    }
  }

  Future<void> _gpsPointHere() async {
    final p = await _gpsFix();
    if (p == null) return;
    if (_mode == Mode.poi) {
      await _createPoi(p);
    } else {
      _addPoint(p);
    }
  }

  LatLng _applyOffset(LatLng raw) {
    final prev = _lastRaw;
    _lastRaw = raw;
    if (_s.gpsOffset <= 0 || prev == null) return raw;
    final pr = LocalProj(prev);
    final a = pr.fwd(prev), b = pr.fwd(raw);
    final dx = b.x - a.x, dy = b.y - a.y;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len < 0.2) return raw;
    // нормаль вправо от направления движения
    final nx = dy / len * _s.gpsOffsetSide, ny = -dx / len * _s.gpsOffsetSide;
    return pr.inv(math.Point(b.x + nx * _s.gpsOffset, b.y + ny * _s.gpsOffset));
  }

  Future<void> _toggleRecording() async {
    if (_recording) {
      await _gpsSub?.cancel();
      _gpsSub = null;
      setState(() {
        _recording = false;
        _paused = false;
      });
      _haptic(true);
      return;
    }
    if (!await _ensurePermission()) return;
    setState(() {
      _push();
      _pts.clear();
      _holes.clear();
      _recording = true;
      _paused = false;
      _lastRaw = null;
      _stillSince = DateTime.now();
    });
    _haptic(true);
    _gpsSub = PositionService.instance.stream(background: true).listen(_onRecordFix, onError: (e) {
      if (mounted) toast(context, 'GPS: $e');
    });
  }

  void _onRecordFix(GpsFix f) {
    final now = DateTime.now();
    final raw = LatLng(f.lat, f.lon);
    // сигнал о плохой точности
    if (_s.gpsBeep && f.accuracy > _s.gpsMinAccuracy && now.difference(_lastBeep).inSeconds >= 5) {
      _lastBeep = now;
      NativeBridge.beep();
    }
    // автопауза на остановке
    var paused = _paused;
    if (_s.autoPause) {
      if (f.speed < 0.3) {
        if (now.difference(_stillSince).inSeconds >= 4) paused = true;
      } else {
        _stillSince = now;
        if (f.speed > 0.6) paused = false;
      }
    }
    setState(() {
      _fix = f;
      _me = raw;
      _paused = paused;
      if (!paused &&
          f.accuracy <= _s.gpsMinAccuracy &&
          (_lastRaw == null || _distance(_lastRaw!, raw) >= _s.gpsMinStep)) {
        _pts.add(_applyOffset(raw));
      }
    });
    final moveEvery = _s.batterySaver ? 5 : 1;
    if (now.difference(_lastMove).inSeconds >= moveEvery) {
      _lastMove = now;
      try {
        _mc.move(raw, _mc.camera.zoom);
      } catch (_) {}
    }
  }

  // ================= компас =================

  void _toggleCompass() {
    if (_followHeading || _rotation.abs() > 0.5) {
      _compassSub?.cancel();
      _compassSub = null;
      setState(() => _followHeading = false);
      _mc.rotate(0);
      return;
    }
    if (!_s.compassEnabled) {
      toast(context, 'Компас выключен в Настройках');
      return;
    }
    _compass ??= CompassService()..start();
    _compassSub = _compass!.stream.listen((h) {
      final now = DateTime.now();
      if (now.difference(_lastRotate).inMilliseconds < 120) return;
      _lastRotate = now;
      final heading = (h + _s.compassOffset + 360) % 360;
      try {
        _mc.rotate(-heading);
      } catch (_) {}
    });
    setState(() => _followHeading = true);
    toast(context, 'Карта поворачивается по компасу. Нажмите ещё раз — север вверху.');
  }

  // ================= нажатия по карте =================

  void _onTap(TapPosition _, LatLng p) {
    switch (_mode) {
      case Mode.draw:
        if (_cutFor != null) {
          setState(() => _cutPts.add(p));
          _haptic();
          return;
        }
        if (_holeMode) {
          if (!_s.smartMarker) {
            setState(() => _holeDraft.add(_snap(p, extra: _pts)));
            _haptic();
          }
          return;
        }
        if (_selected != null || _selHole != null) {
          setState(() {
            _selected = null;
            _selHole = null;
          });
          return;
        }
        if (_s.smartMarker) return;
        // замыкание контура касанием первой точки
        if (_kind == MeasureType.area && _pts.length >= 3 && _distance(p, _pts.first) < _mpp * 26) {
          _haptic(true);
          _save();
          return;
        }
        _addPoint(_snap(p));
      case Mode.poi:
        if (!_s.smartMarker) _createPoi(p);
      case Mode.view:
        _pick(p);
      case Mode.gps:
        break;
    }
  }

  void _smartAdd() {
    final c = _mc.camera.center;
    if (_mode == Mode.poi) {
      _createPoi(c);
    } else if (_holeMode) {
      setState(() => _holeDraft.add(_snap(c, extra: _pts)));
      _haptic();
    } else if (_cutFor != null) {
      setState(() => _cutPts.add(c));
    } else {
      _addPoint(_snap(c));
    }
  }

  /// Выбор поля касанием (режим «Обзор»).
  void _pick(LatLng p) {
    FieldRecord? hit;
    for (final f in _visibleSaved.reversed) {
      if (f.type == MeasureType.area && f.allParts.any((x) => pointInField(p, x.outer, x.holes))) {
        hit = f;
        break;
      }
      if (f.type == MeasureType.distance && f.points.length >= 2) {
        final (d, _) = distanceToBoundary(p, f.points, closed: false);
        if (d < _mpp * 14) {
          hit = f;
          break;
        }
      }
    }
    if (hit != null) {
      _haptic();
      setState(() => _picked = hit);
      return;
    }
    if (_picked != null) {
      setState(() => _picked = null);
      return;
    }
    if (_s.cadastre != CadastreSource.none) _showInfo(p);
  }

  Future<void> _createPoi(LatLng p) async {
    final r = FieldRecord(
      id: FieldStore.newId(),
      name: 'Точка ${_saved.where((e) => e.type == MeasureType.poi).length + 1}',
      type: MeasureType.poi,
      points: [p],
      created: DateTime.now(),
      season: _s.currentSeason,
      color: 0xFFF44336,
    );
    final res = await Navigator.push<FieldRecord>(
      context,
      MaterialPageRoute(builder: (_) => RecordEditor(record: r, settings: _s, isNew: true)),
    );
    if (res != null) {
      await _reloadSaved();
      AppBus.changed();
    }
  }

  List<FieldRecord> get _visibleSaved => _s.showSavedOnMap
      ? _saved
          .where((f) =>
              f.id != _editing?.id &&
              !f.archived &&
              (!f.hidden || f.id == _picked?.id) &&
              (_fCrops.isEmpty || _fCrops.contains(f.crop)) &&
              (_fGroups.isEmpty || _fGroups.contains(f.group)) &&
              (!_s.mapCurrentSeasonOnly || f.season == _s.currentSeason))
          .toList()
      : <FieldRecord>[];

  // ================= кадастр =================

  Future<void> _showInfo(LatLng p) async {
    setState(() {
      _infoPoint = p;
      _loadingInfo = true;
    });
    ParcelInfo? info;
    String? err;
    try {
      info = await fetchParcelInfo(_s.cadastre, _s.gov4c, p, _mc.camera.zoom);
    } catch (e) {
      err = e.toString().replaceFirst('Exception: ', '');
    }
    if (!mounted) return;
    setState(() => _loadingInfo = false);
    final ParcelInfo? info0 = info;
    final String? err0 = err;
    await showParcelSheet(context, _s, info0, err0, point: p, saved: _saved, onTakeOutline: (outline) {
      setState(() {
        _push();
        _pts
          ..clear()
          ..addAll(outline);
        _holes.clear();
        _kind = MeasureType.area;
        _mode = Mode.draw;
        _picked = null;
      });
    });
    if (mounted) setState(() => _infoPoint = null);
  }

  // ================= сохранение =================

  Future<void> _save() async {
    final need = _kind == MeasureType.area ? 3 : 2;
    if (_pts.length < need) {
      toast(context, 'Нужно минимум $need точки');
      return;
    }
    var outer = List<LatLng>.of(_pts);
    var holes = _holes.map((h) => List<LatLng>.of(h)).toList();
    // проверка самопересечений
    if (_kind == MeasureType.area) {
      final x = selfIntersections(outer);
      if (x.isNotEmpty) {
        final choice = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            icon: const Icon(Icons.warning_amber, size: 36),
            title: const Text('Контур пересекает сам себя'),
            content: Text('Найдено пересечений: ${x.length}. Площадь такого контура считается неверно.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, 'back'), child: const Text('Вернуться')),
              TextButton(onPressed: () => Navigator.pop(ctx, 'asis'), child: const Text('Как есть')),
              FilledButton(onPressed: () => Navigator.pop(ctx, 'fix'), child: const Text('Исправить')),
            ],
          ),
        );
        if (choice == null || choice == 'back') {
          setState(() {
            _searchPoint = x.first;
          });
          _mc.move(x.first, math.max(_mc.camera.zoom, 17));
          return;
        }
        if (choice == 'fix') {
          try {
            final parts = repair(Shape(outer, holes));
            if (parts.isEmpty) throw Exception('пустой результат');
            outer = parts.first.outer;
            holes = parts.first.holes;
            if (parts.length > 1 && mounted) {
              toast(context, 'Контур распался на ${parts.length} части — сохранена самая большая');
            }
          } catch (e) {
            if (mounted) toast(context, 'Не удалось исправить: $e');
            return;
          }
        }
      }
    }
    final base = _editing;
    final r = base != null
        ? (base.copy()
          ..points = outer
          ..holes = holes
          ..type = _kind
          ..updated = DateTime.now())
        : FieldRecord(
            id: FieldStore.newId(),
            name: '${_kind == MeasureType.area ? 'Поле' : 'Маршрут'} '
                '${_saved.where((e) => e.type == _kind).length + 1}',
            type: _kind,
            points: outer,
            holes: holes,
            created: DateTime.now(),
            season: _s.currentSeason,
            color: _kind == MeasureType.area ? 0xFFFFEB3B : 0xFF03A9F4,
          );
    if (!mounted) return;
    final res = await Navigator.push<FieldRecord>(
      context,
      MaterialPageRoute(builder: (_) => RecordEditor(record: r, settings: _s, isNew: base == null)),
    );
    if (res == null) return;
    await _reloadSaved();
    AppBus.changed();
    setState(() {
      _pts.clear();
      _holes.clear();
      _history.clear();
      _editing = null;
      _selected = null;
      _mode = Mode.view; // после сохранения — обратно в «Обзор»
    });
    if (mounted) toast(context, 'Сохранено: ${res.name}');
  }

  // ================= вырезы и разрезание =================

  void _finishHole() {
    if (_holeDraft.length < 3) {
      toast(context, 'Нужно минимум 3 точки выреза');
      return;
    }
    setState(() {
      _push();
      _holes.add(List.of(_holeDraft));
      _holeDraft.clear();
      _holeMode = false;
    });
    _haptic(true);
  }

  Future<void> _doCut() async {
    final f = _cutFor;
    if (f == null || _cutPts.length < 2) {
      toast(context, 'Проведите линию через поле: минимум 2 точки');
      return;
    }
    List<Shape> parts;
    try {
      parts = splitByLine(Shape(f.points, f.holes), _cutPts);
    } catch (e) {
      toast(context, 'Ошибка: $e');
      return;
    }
    if (parts.length < 2) {
      toast(context, 'Линия должна пересечь границу поля ровно два раза — проведите её насквозь, от края до края');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Разрезать на ${parts.length} части?'),
        content: Text(parts
            .asMap()
            .entries
            .map((e) => 'Часть ${e.key + 1}: ${fmtArea(e.value.area, _s.areaUnit)}')
            .join('\n')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Разрезать')),
        ],
      ),
    );
    if (ok != true) return;
    final now = DateTime.now();
    final recs = [
      for (var i = 0; i < parts.length; i++)
        f.copy()
          ..points = parts[i].outer
          ..holes = parts[i].holes
          ..updated = now,
    ];
    final created = <FieldRecord>[];
    for (var i = 0; i < recs.length; i++) {
      final j = recs[i].toJson()
        ..['id'] = FieldStore.newId()
        ..['name'] = '${f.name} (${i + 1})'
        ..['lineage'] = null;
      created.add(FieldRecord.fromJson(j));
    }
    await FieldStore.addAll(created);
    await FieldStore.remove(f.id);
    await _reloadSaved();
    AppBus.changed();
    setState(() {
      _cutFor = null;
      _cutPts.clear();
    });
    if (mounted) toast(context, 'Поле разрезано. Исходное — в корзине (30 дней).');
  }

  // ================= поиск =================

  Future<void> _geocode(String q) async {
    final ll = parseLatLng(q);
    if (ll != null) {
      setState(() => _searchPoint = ll);
      _mc.move(ll, 17);
      return;
    }
    try {
      final res = await searchPlace(q.trim());
      if (!mounted) return;
      if (res.isEmpty) {
        toast(context, 'Ничего не найдено');
        return;
      }
      final pick = res.length == 1
          ? res.first
          : await showDialog<GeoResult>(
              context: context,
              builder: (ctx) => SimpleDialog(
                title: const Text('Результаты'),
                children: res
                    .map((e) => SimpleDialogOption(onPressed: () => Navigator.pop(ctx, e), child: Text(e.name)))
                    .toList(),
              ),
            );
      if (pick == null) return;
      setState(() => _searchPoint = pick.point);
      _mc.move(pick.point, 15);
    } catch (e) {
      if (mounted) toast(context, e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _cadastreSearch([String query = '']) async {
    final r = await Navigator.push<ParcelInfo>(
      context,
      MaterialPageRoute(builder: (_) => CadastreSearchScreen(settings: _s, saved: _saved, initialQuery: query)),
    );
    final o = r?.outline;
    if (o == null) return;
    setState(() {
      _push();
      _pts
        ..clear()
        ..addAll(o);
      _holes.clear();
      _kind = MeasureType.area;
      _mode = Mode.draw;
    });
    _mc.fitCamera(CameraFit.bounds(bounds: LatLngBounds.fromPoints(o), padding: const EdgeInsets.all(70)));
  }

  // ================= общий поиск, фильтры, «Ещё», долгое нажатие =================

  static final _cadRu = RegExp(r'^\d{2}:\d{2}:\d{5,7}:\d+$');
  static final _cadKz = RegExp(r'^\d{2}[-:]\d{3}[-:]\d{3}[-:]\d{1,5}$');

  /// Одна строка поиска: поле, адрес, координаты или кадастровый номер.
  Future<void> _unifiedSearch() async {
    final c = TextEditingController();
    final q = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final t = c.text.trim().toLowerCase();
        final hits = t.isEmpty
            ? const <FieldRecord>[]
            : _saved.where((f) => !f.archived && (f.name.toLowerCase().contains(t) || f.crop.toLowerCase().contains(t))).take(8).toList();
        final cad = _cadRu.hasMatch(c.text.trim()) || _cadKz.hasMatch(c.text.trim());
        return AlertDialog(
          title: const Text('Поиск'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(
                controller: c,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Поле, село, адрес, 51.12 71.43 или кадастровый номер',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (_) => setD(() {}),
                onSubmitted: (v) => Navigator.pop(ctx, v),
              ),
              if (cad)
                ListTile(
                  leading: const Icon(Icons.travel_explore),
                  title: const Text('Найти участок по кадастровому номеру'),
                  onTap: () => Navigator.pop(ctx, '#cad'),
                ),
              for (final f in hits)
                ListTile(
                  dense: true,
                  leading: Icon(Icons.crop_square, color: Color(f.color)),
                  title: Text(f.name),
                  subtitle: Text([
                    if (f.type == MeasureType.area) fmtArea(f.area, _s.areaUnit),
                    if (f.crop.isNotEmpty) f.crop,
                    if (f.season.isNotEmpty) f.season,
                  ].join(' · ')),
                  onTap: () => Navigator.pop(ctx, '#field:${f.id}'),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Найти')),
          ],
        );
      }),
    );
    final text = c.text.trim();
    if (q == null || (q.trim().isEmpty && text.isEmpty)) return;
    if (q == '#cad' || _cadRu.hasMatch(q.trim()) || _cadKz.hasMatch(q.trim())) {
      await _cadastreSearch(text);
      return;
    }
    if (q.startsWith('#field:')) {
      final f = _saved.where((e) => e.id == q.substring(7)).firstOrNull;
      if (f != null) _applyAction(FieldAction([f]));
      return;
    }
    // точное совпадение с названием поля — сразу к полю
    final exact = _saved.where((f) => !f.archived && f.name.toLowerCase() == q.trim().toLowerCase()).toList();
    if (exact.length == 1) {
      _applyAction(FieldAction(exact));
      return;
    }
    await _geocode(q);
  }

  int get _filterCount => _fCrops.length + _fGroups.length + (_s.mapCurrentSeasonOnly ? 1 : 0);

  /// Быстрые фильтры: какие поля показывать на карте.
  void _filtersSheet() {
    final crops = _saved.map((f) => f.crop).where((c) => c.isNotEmpty).toSet().toList()..sort();
    final groups = _saved.map((f) => f.group).where((g) => g.isNotEmpty).toSet().toList()..sort();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        void upd(VoidCallback f) {
          setSheet(f);
          setState(() {});
        }

        final t = Theme.of(ctx).textTheme.titleMedium;
        return SafeArea(
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
            Row(children: [
              Expanded(child: Text('Фильтр полей на карте', style: t)),
              if (_filterCount > 0)
                TextButton(
                  onPressed: () {
                    upd(() {
                      _fCrops.clear();
                      _fGroups.clear();
                      _s.mapCurrentSeasonOnly = false;
                    });
                    _s.save();
                  },
                  child: const Text('Сбросить'),
                ),
            ]),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Только сезон ${_s.currentSeason}'),
              value: _s.mapCurrentSeasonOnly,
              onChanged: (v) {
                upd(() => _s.mapCurrentSeasonOnly = v);
                _s.save();
              },
            ),
            if (crops.isNotEmpty) ...[
              const SizedBox(height: 6),
              const Text('Культура'),
              const SizedBox(height: 4),
              Wrap(spacing: 6, runSpacing: 4, children: [
                for (final c in crops)
                  FilterChip(
                    avatar: CircleAvatar(backgroundColor: Color(cropByName(c)?.color ?? 0xFF9E9E9E), radius: 7),
                    label: Text(c),
                    selected: _fCrops.contains(c),
                    onSelected: (v) => upd(() => v ? _fCrops.add(c) : _fCrops.remove(c)),
                  ),
              ]),
            ],
            if (groups.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Text('Группа'),
              const SizedBox(height: 4),
              Wrap(spacing: 6, runSpacing: 4, children: [
                for (final g in groups)
                  FilterChip(
                    label: Text(g),
                    selected: _fGroups.contains(g),
                    onSelected: (v) => upd(() => v ? _fGroups.add(g) : _fGroups.remove(g)),
                  ),
              ]),
            ],
            if (crops.isEmpty && groups.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('Укажите полям культуру или группу — по ним можно будет фильтровать карту.'),
              ),
          ]),
        );
      }),
    );
  }

  /// «Ещё»: редкие действия карты.
  void _moreSheet() {
    final a = Agro.of(context);
    Widget tile(IconData icon, String label, VoidCallback onTap, {bool on = false}) => InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () {
            Navigator.pop(context);
            onTap();
          },
          child: Container(
            decoration: BoxDecoration(
              color: on ? a.accent.withValues(alpha: .14) : null,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: on ? a.accent : a.panelBorder),
            ),
            padding: const EdgeInsets.all(8),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 28, color: a.accent),
              const SizedBox(height: 6),
              Text(label, textAlign: TextAlign.center, maxLines: 2, style: const TextStyle(fontSize: 12)),
            ]),
          ),
        );
    void toggle(void Function() f) {
      setState(f);
      _s.save();
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: GridView.extent(
          shrinkWrap: true,
          maxCrossAxisExtent: 116,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          children: [
            tile(Icons.search, 'Поиск', _unifiedSearch),
            tile(Icons.filter_alt_outlined, _filterCount > 0 ? 'Фильтр ($_filterCount)' : 'Фильтр полей', _filtersSheet,
                on: _filterCount > 0),
            tile(Icons.layers_outlined, 'Слои', _layersSheet),
            tile(Icons.fit_screen, 'Все поля', _fitAllFields),
            if (_s.cadastreSearch) tile(Icons.travel_explore, 'Участок по номеру', _cadastreSearch),
            tile(Icons.explore, _followHeading ? 'Компас: вкл' : 'Компас', _toggleCompass, on: _followHeading),
            tile(Icons.picture_in_picture_alt, 'Мини-карта', () => toggle(() => _s.miniMap = !_s.miniMap), on: _s.miniMap),
            tile(Icons.list_alt, 'Легенда', () => toggle(() => _s.showLegend = !_s.showLegend), on: _s.showLegend),
            tile(Icons.center_focus_strong, 'Умный маркер', () => toggle(() {
                  _s.smartMarker = !_s.smartMarker;
                  _center = _mc.camera.center;
                }), on: _s.smartMarker),
            tile(Icons.straighten, 'Подписи площади', () => toggle(() => _s.showAreaLabels = !_s.showAreaLabels),
                on: _s.showAreaLabels),
            tile(Icons.pan_tool_alt, 'Одна рука', () => toggle(() => _s.oneHand = !_s.oneHand), on: _s.oneHand),
            tile(Icons.open_with, 'Калибровка', _startCalibration),
            tile(Icons.print, 'Печать карты', _printMap),
            tile(Icons.download_for_offline, 'Офлайн-карта', () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => OfflineScreen(
                    bounds: _mc.camera.visibleBounds,
                    currentZoom: _mc.camera.zoom.round(),
                    layers: _active.all,
                  ),
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  Future<void> _printMap() async {
    final b = _printKey.currentContext?.findRenderObject();
    if (b is! RenderRepaintBoundary) return;
    final vis = _visibleSaved.where((f) => f.type == MeasureType.area).toList();
    final total = vis.fold<double>(0, (s, f) => s + f.area);
    try {
      await printMapImage(b,
          title: _picked?.name ?? 'Карта полей',
          subtitle: _picked != null
              ? '${fmtArea(_picked!.area, _s.areaUnit)}${_picked!.crop.isEmpty ? '' : ' · ${_picked!.crop}'}'
              : 'Полей на карте: ${vis.length} · ${fmtArea(total, _s.areaUnit)}');
    } catch (e) {
      if (mounted) toast(context, 'Печать: $e');
    }
  }

  /// Долгое нажатие на пустом месте карты.
  Future<void> _longPress(TapPosition _, LatLng ll) async {
    if (_recording || _calibKey != null || _dragIndex != null || _holeMode || _cutFor != null) return;
    _haptic(true);
    final hasCad = _s.cadastre != CadastreSource.none;
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            dense: true,
            title: Text(fmtCoord(ll, _s.coordFormat), style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: const Text('Точка на карте'),
          ),
          ListTile(leading: const Icon(Icons.place_outlined), title: const Text('Поставить метку здесь'), onTap: () => Navigator.pop(ctx, 'poi')),
          if (_pts.isEmpty)
            ListTile(leading: const Icon(Icons.crop_square), title: const Text('Начать поле отсюда'), onTap: () => Navigator.pop(ctx, 'area')),
          if (_pts.isEmpty)
            ListTile(leading: const Icon(Icons.timeline), title: const Text('Начать линию отсюда'), onTap: () => Navigator.pop(ctx, 'line')),
          if (hasCad)
            ListTile(leading: const Icon(Icons.account_balance), title: const Text('Кадастровый участок здесь'), onTap: () => Navigator.pop(ctx, 'cad')),
          ListTile(leading: const Icon(Icons.copy), title: const Text('Копировать координаты'), onTap: () => Navigator.pop(ctx, 'copy')),
        ]),
      ),
    );
    if (!mounted || v == null) return;
    switch (v) {
      case 'poi':
        _createPoi(ll);
      case 'area' || 'line':
        setState(() {
          _mode = Mode.draw;
          _kind = v == 'area' ? MeasureType.area : MeasureType.distance;
          _picked = null;
          _pts.add(_snap(ll));
        });
      case 'cad':
        _showInfo(ll);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: fmtCoord(ll, _s.coordFormat)));
        if (mounted) toast(context, 'Координаты скопированы');
    }
  }

  void _setMode(Mode m) {
    if (_recording || _cutFor != null || _holeMode) return;
    _haptic();
    setState(() {
      // повторное нажатие на включённый режим — обратно в «Обзор»
      _mode = _mode == m ? Mode.view : m;
      _selected = null;
      if (_mode != Mode.view) _picked = null;
    });
  }

  /// Нижняя панель: Рисовать, GPS, Метка, Слои, Ещё.
  Widget _bottomBar() {
    final a = Agro.of(context);
    final locked = _recording || _cutFor != null || _holeMode;
    Widget b(IconData icon, String label, bool sel, VoidCallback? onTap, {String? tip, int badge = 0}) => Expanded(
          child: Tooltip(
            message: tip ?? label,
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: onTap,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                padding: EdgeInsets.symmetric(vertical: _s.cabMode ? 10 : 6),
                decoration: BoxDecoration(
                  color: sel ? a.accent.withValues(alpha: .18) : null,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Badge(
                    isLabelVisible: badge > 0,
                    label: Text('$badge'),
                    child: Icon(icon, size: _s.cabMode ? 30 : 24, color: onTap == null ? a.muted : (sel ? a.accent : a.onMapPanel)),
                  ),
                  const SizedBox(height: 2),
                  Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                          color: onTap == null ? a.muted : (sel ? a.accent : a.onMapPanel))),
                ]),
              ),
            ),
          ),
        );
    return _panel(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Row(children: [
        b(Icons.touch_app, 'Рисовать', _mode == Mode.draw, locked ? null : () => _setMode(Mode.draw),
            tip: 'Рисовать поле или линию касаниями (ещё раз — обзор)'),
        b(Icons.directions_walk, 'GPS', _mode == Mode.gps, locked ? null : () => _setMode(Mode.gps),
            tip: 'Замер обходом по GPS (ещё раз — обзор)'),
        b(Icons.place_outlined, 'Метка', _mode == Mode.poi, locked ? null : () => _setMode(Mode.poi),
            tip: 'Поставить метку (ещё раз — обзор)'),
        if (_s.oneHand) b(Icons.search, 'Поиск', false, _unifiedSearch),
        b(Icons.layers_outlined, 'Слои', false, _layersSheet),
        b(Icons.more_horiz, 'Ещё', false, _moreSheet, badge: _filterCount),
      ]),
    );
  }

  /// Вверху при рисовании: площадь или длина.
  Widget _kindBar() => SegmentedButton<MeasureType>(
        showSelectedIcon: false,
        style: const ButtonStyle(visualDensity: VisualDensity.compact),
        segments: const [
          ButtonSegment(value: MeasureType.area, icon: Icon(Icons.crop_square), label: Text('Площадь')),
          ButtonSegment(value: MeasureType.distance, icon: Icon(Icons.timeline), label: Text('Длина')),
        ],
        selected: {_kind},
        onSelectionChanged: (_recording || _holeMode) ? null : (v) => setState(() => _kind = v.first),
      );

  /// Горячие клавиши (ПК): Ctrl+F поиск, Ctrl+Z отмена, Del удалить точку, Esc снять выбор, Ctrl+L слои.
  Map<ShortcutActivator, VoidCallback> get _shortcuts => {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): _unifiedSearch,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undo,
        const SingleActivator(LogicalKeyboardKey.keyL, control: true): _layersSheet,
        const SingleActivator(LogicalKeyboardKey.delete): () {
          if (_selected != null) {
            _removeSelected();
          } else if (_selHole != null) {
            _removeHolePoint();
          }
        },
        const SingleActivator(LogicalKeyboardKey.escape): () => setState(() {
              _selected = null;
              _selHole = null;
              _picked = null;
            }),
        const SingleActivator(LogicalKeyboardKey.keyD, control: true): () => _setMode(Mode.draw),
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
          if (_mode == Mode.draw && _pts.isNotEmpty) _save();
        },
      };

  // ================= слои =================

  void _layersSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          void upd(VoidCallback f) {
            setSheet(f);
            setState(() {});
            _s.save();
          }

          final t = Theme.of(ctx).textTheme.titleMedium;
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: .7,
            maxChildSize: .95,
            builder: (ctx, sc) => ListView(
              controller: sc,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              children: [
                Text('Подложка', style: t),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 6, children: [
                  for (var i = 0; i < baseMapNames.length; i++)
                    ChoiceChip(
                      label: Text(baseMapNames[i]),
                      selected: _s.baseMap == i,
                      onSelected: (_) => upd(() => _s.baseMap = i),
                    ),
                ]),
                if (_s.baseMap >= 7)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text('Неофициальное подключение: сервис может ограничить доступ.', style: TextStyle(fontSize: 12)),
                  ),
                const SizedBox(height: 16),
                Text('Кадастровая карта', style: t),
                ...CadastreSource.values.map((c) => RadioListTile<CadastreSource>(
                      contentPadding: EdgeInsets.zero,
                      value: c,
                      groupValue: _s.cadastre,
                      title: Text(c.title),
                      subtitle: c == CadastreSource.gov4c && _s.gov4cDistrict == 0
                          ? const Text('Укажите район в Настройках → Кадастр')
                          : null,
                      onChanged: (v) => upd(() => _s.cadastre = v!),
                    )),
                if (_s.customLayers.isNotEmpty) ...[
                  Text('Свои слои', style: t),
                  RadioListTile<int>(
                    contentPadding: EdgeInsets.zero,
                    value: -1,
                    groupValue: _s.activeCustomLayer,
                    title: const Text('Выключено'),
                    onChanged: (v) => upd(() => _s.activeCustomLayer = v!),
                  ),
                  for (var i = 0; i < _s.customLayers.length; i++)
                    RadioListTile<int>(
                      contentPadding: EdgeInsets.zero,
                      value: i,
                      groupValue: _s.activeCustomLayer,
                      title: Text(_s.customLayers[i].name),
                      subtitle: Text(_s.customLayers[i].wms ? 'WMS' : 'XYZ'),
                      onChanged: (v) => upd(() => _s.activeCustomLayer = v!),
                    ),
                ],
                Text('Прозрачность наложений', style: t),
                Slider(value: _s.opacity, min: 0.2, max: 1, onChanged: (v) => upd(() => _s.opacity = v)),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Сохранённые замеры'),
                  value: _s.showSavedOnMap,
                  onChanged: (v) => upd(() => _s.showSavedOnMap = v),
                ),
                if (_saved.any((f) => f.hidden && !f.archived))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(children: [
                      Expanded(
                        child: Text('Скрыто участков: ${_saved.where((f) => f.hidden && !f.archived).length}',
                            style: const TextStyle(fontSize: 13)),
                      ),
                      TextButton.icon(
                        icon: const Icon(Icons.visibility_outlined, size: 18),
                        label: const Text('Показать все'),
                        onPressed: () async {
                          final list = _saved.where((f) => f.hidden).toList();
                          for (final f in list) {
                            f.hidden = false;
                          }
                          await FieldStore.upsertAll(list);
                          await _reloadSaved();
                          upd(() {});
                        },
                      ),
                    ]),
                  ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('Только сезон ${_s.currentSeason}'),
                  value: _s.mapCurrentSeasonOnly,
                  onChanged: (v) => upd(() => _s.mapCurrentSeasonOnly = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Подписи площади на полях'),
                  value: _s.showAreaLabels,
                  onChanged: (v) => upd(() => _s.showAreaLabels = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Длины сторон при рисовании'),
                  value: _s.showEdgeLengths,
                  onChanged: (v) => upd(() => _s.showEdgeLengths = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Легенда'),
                  value: _s.showLegend,
                  onChanged: (v) => upd(() => _s.showLegend = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Мини-карта'),
                  value: _s.miniMap,
                  onChanged: (v) => upd(() => _s.miniMap = v),
                ),
                if (_s.fortEnabled) ...[
                  const SizedBox(height: 8),
                  Text('Fort Monitor', style: t),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Геозоны'),
                    value: _s.fortShowZones,
                    onChanged: (v) {
                      upd(() => _s.fortShowZones = v);
                      if (v) {
                        FortService.instance.loadZones();
                      } else {
                        FortService.instance.zones.value = [];
                      }
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Техника'),
                    value: _s.fortShowOnMap,
                    onChanged: (v) => upd(() => _s.fortShowOnMap = v),
                  ),
                ],
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _startCalibration();
                  },
                  icon: const Icon(Icons.open_with),
                  label: const Text('Калибровать положение снимка / кадастра'),
                ),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => OfflineScreen(
                          bounds: _mc.camera.visibleBounds,
                          currentZoom: _mc.camera.zoom.round(),
                          layers: _active.all,
                        ),
                      ),
                    );
                  },
                  icon: const Icon(Icons.download_for_offline),
                  label: const Text('Скачать видимый район для офлайна'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ================= отрисовка =================

  int _hatchKind(FieldRecord f) =>
      f.hatch == 0 ? (cropByName(f.crop)?.hatch ?? 1) : f.hatch;

  List<List<LatLng>> _hatchFor(FieldRecord f) {
    final k = _hatchKind(f);
    if (k < 2) return const [];
    final key = '${f.id}_${f.updated.millisecondsSinceEpoch}_$k';
    return _hatchCache.putIfAbsent(
        key, () => [for (final p in f.allParts) ...hatchLines(p.outer, p.holes, k)]);
  }

  List<Marker> _editMarkers() {
    final out = <Marker>[];
    if (_recording || _mode != Mode.draw) return out;
    final a = Agro.of(context);
    // линия разреза
    for (final p in _cutPts) {
      out.add(Marker(point: p, width: 16, height: 16, child: _dot(Colors.redAccent, 14)));
    }
    for (final p in _holeDraft) {
      out.add(Marker(point: p, width: 16, height: 16, child: _dot(Colors.cyanAccent, 14)));
    }
    if (_pts.isEmpty || _cutFor != null) return out;
    final closed = _kind == MeasureType.area && _pts.length > 2;
    final edges = closed ? _pts.length : _pts.length - 1;
    final showLabels = _s.showEdgeLengths && _pts.length <= 80;

    if (_pts.length <= 150 && !_holeMode) {
      for (var i = 0; i < edges; i++) {
        final p1 = _pts[i], p2 = _pts[(i + 1) % _pts.length];
        final mid = LatLng((p1.latitude + p2.latitude) / 2, (p1.longitude + p2.longitude) / 2);
        final len = _distance(p1, p2);
        out.add(Marker(
          point: mid,
          width: showLabels ? 88 : 26,
          height: 26,
          child: GestureDetector(
            onTap: () => _insertAt(i + 1, mid),
            child: Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.62),
                borderRadius: BorderRadius.circular(13),
                border: Border.all(color: a.gold.withValues(alpha: .8)),
              ),
              child: Text(
                showLabels ? '+ ${fmtLength(len, _s.lengthUnit)}' : '+',
                style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ));
      }
    }

    if (_pts.length <= 500 && !_holeMode) {
      for (var i = 0; i < _pts.length; i++) {
        final sel = _selected == i;
        out.add(Marker(
          point: _pts[i],
          width: _s.cabMode ? 56.0 : 38.0,
          height: _s.cabMode ? 56.0 : 38.0,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // 1-е касание — выбрать точку (появляется капля для точного сдвига), 2-е — удалить
            onTap: () {
              if (sel) {
                _haptic(true);
                _removeSelected();
                toast(context, 'Точка удалена · вернуть: ↶');
                return;
              }
              _haptic();
              setState(() {
                _selected = i;
                _selHole = null;
              });
              if (!_s.tipPoint) {
                _s.tipPoint = true;
                _s.save();
                toast(context, 'Тяните за каплю под точкой — палец не закроет точку. Второе касание точки — удалить её.',
                    seconds: 8);
              }
            },
            // долгое нажатие и вести — надёжное перетаскивание, даже если карта перехватывает жест
            onLongPressStart: (_) {
              _haptic(true);
              setState(() {
                _push();
                _dragIndex = i;
                _selected = i;
                _cardOpen = true;
              });
            },
            onLongPressMoveUpdate: (d) {
              final ll = _globalToLatLng(d.globalPosition);
              if (ll != null && _dragIndex != null) setState(() => _pts[_dragIndex!] = ll);
            },
            onLongPressEnd: (_) {
              final i0 = _dragIndex;
              if (i0 != null && i0 < _pts.length) {
                final others = [for (var k = 0; k < _pts.length; k++) if (k != i0) _pts[k]];
                setState(() => _pts[i0] = _snap(_pts[i0], extra: others));
              }
              setState(() => _dragIndex = null);
            },
            onPanStart: (_) => setState(() {
              _push();
              _dragIndex = i;
              _selected = i;
            }),
            onPanUpdate: (d) {
              final ll = _globalToLatLng(d.globalPosition);
              if (ll != null && _dragIndex != null) setState(() => _pts[_dragIndex!] = ll);
            },
            onPanEnd: (_) {
              final i0 = _dragIndex;
              if (i0 != null && i0 < _pts.length) {
                final others = [for (var k = 0; k < _pts.length; k++) if (k != i0) _pts[k]];
                final sp = _snap(_pts[i0], extra: others);
                setState(() => _pts[i0] = sp);
              }
              setState(() => _dragIndex = null);
            },
            onPanCancel: () => setState(() => _dragIndex = null),
            child: Center(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                width: (sel ? 24.0 : (i == 0 ? 20.0 : 15.0)) * (_s.cabMode ? 1.4 : 1.0),
                height: (sel ? 24.0 : (i == 0 ? 20.0 : 15.0)) * (_s.cabMode ? 1.4 : 1.0),
                decoration: BoxDecoration(
                  color: sel ? Colors.orange : (i == 0 ? Colors.red : Colors.white),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.black87, width: 2),
                  boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 3)],
                ),
              ),
            ),
          ),
        ));
      }
    }
    // точки вырезов: перетаскивание, вставка, выбор
    if (!_holeMode && _holes.isNotEmpty) {
      for (var h = 0; h < _holes.length; h++) {
        final ring = _holes[h];
        for (var v = 0; v < ring.length; v++) {
          final p1 = ring[v], p2 = ring[(v + 1) % ring.length];
          final mid = LatLng((p1.latitude + p2.latitude) / 2, (p1.longitude + p2.longitude) / 2);
          out.add(Marker(
            point: mid,
            width: 22,
            height: 22,
            child: GestureDetector(
              onTap: () => setState(() {
                _push();
                _holes[h].insert(v + 1, mid);
                _selHole = (h, v + 1);
                _selected = null;
              }),
              child: Container(
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: .55),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.cyanAccent),
                ),
                child: const Text('+', style: TextStyle(color: Colors.cyanAccent, fontSize: 12, fontWeight: FontWeight.bold)),
              ),
            ),
          ));
          final sel = _selHole == (h, v);
          out.add(Marker(
            point: p1,
            width: 34,
            height: 34,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (sel) {
                  _haptic(true);
                  _removeHolePoint();
                  toast(context, 'Точка выреза удалена · вернуть: ↶');
                  return;
                }
                _haptic();
                setState(() {
                  _selHole = (h, v);
                  _selected = null;
                  _cardOpen = true;
                });
              },
              onPanStart: (_) => setState(() {
                _push();
                _dragHole = (h, v);
                _selHole = (h, v);
                _selected = null;
              }),
              onPanUpdate: (d) {
                final ll = _globalToLatLng(d.globalPosition);
                final dh = _dragHole;
                if (ll != null && dh != null) setState(() => _holes[dh.$1][dh.$2] = ll);
              },
              onPanEnd: (_) => setState(() => _dragHole = null),
              onPanCancel: () => setState(() => _dragHole = null),
              child: Center(
                child: Container(
                  width: sel ? 20 : 13,
                  height: sel ? 20 : 13,
                  decoration: BoxDecoration(
                    color: sel ? Colors.orange : Colors.cyanAccent,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.black87, width: 2),
                  ),
                ),
              ),
            ),
          ));
        }
      }
    }
    // капля под выбранной точкой: тянуть за неё — палец не закрывает точку
    final si = _selected;
    if (si != null && si < _pts.length && !_holeMode) {
      out.add(_dropHandle(_pts[si], () {
        _push();
        _dragIndex = si;
      }, (ll) => _pts[si] = ll, () {
        final others = [for (var k = 0; k < _pts.length; k++) if (k != si) _pts[k]];
        _pts[si] = _snap(_pts[si], extra: others);
        _dragIndex = null;
      }));
    }
    final sh = _selHole;
    if (sh != null && sh.$1 < _holes.length && sh.$2 < _holes[sh.$1].length && !_holeMode) {
      out.add(_dropHandle(_holes[sh.$1][sh.$2], () {
        _push();
        _dragHole = sh;
      }, (ll) => _holes[sh.$1][sh.$2] = ll, () => _dragHole = null));
    }
    return out;
  }

  // перетаскивание капли: сдвиг между пальцем и точкой постоянный
  LatLng? _dropStartFinger, _dropStartPoint;
  bool _dropActive = false;

  Marker _dropHandle(LatLng p, VoidCallback start, void Function(LatLng) move, VoidCallback end) {
    final k = _s.cabMode ? 1.35 : 1.0;
    void finish() {
      if (!_dropActive) return;
      _dropActive = false;
      setState(end);
      _haptic();
    }

    return Marker(
      point: p,
      width: 56 * k,
      height: 104 * k,
      alignment: Alignment.bottomCenter, // острие капли — ровно в точке, тело ниже
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onPanStart: (d) {
          final f = _globalToLatLng(d.globalPosition);
          if (f == null) return;
          _dropStartFinger = f;
          _dropStartPoint = p;
          _dropActive = true;
          _haptic();
          setState(start);
        },
        onPanUpdate: (d) {
          final f = _globalToLatLng(d.globalPosition), f0 = _dropStartFinger, p0 = _dropStartPoint;
          if (f == null || f0 == null || p0 == null) return;
          final ll = LatLng(p0.latitude + f.latitude - f0.latitude, p0.longitude + f.longitude - f0.longitude);
          setState(() => move(ll));
        },
        onPanEnd: (_) => finish(),
        onPanCancel: finish,
        child: CustomPaint(painter: DropHandlePainter(Brand.goldLight, k)),
      ),
    );
  }

  void _removeHolePoint() {
    final sh = _selHole;
    if (sh == null || sh.$1 >= _holes.length) return;
    setState(() {
      _push();
      if (_holes[sh.$1].length <= 3) {
        _holes.removeAt(sh.$1);
      } else {
        _holes[sh.$1].removeAt(sh.$2);
      }
      _selHole = null;
    });
  }

  void _removeHole() {
    final sh = _selHole;
    if (sh == null || sh.$1 >= _holes.length) return;
    setState(() {
      _push();
      _holes.removeAt(sh.$1);
      _selHole = null;
    });
  }

  /// Обработка GPS-трека: выбросы, сглаживание, упрощение.
  void _trackTools() {
    final closed = _kind == MeasureType.area;
    var tol = 1.0;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) {
          final preview = simplify(_pts, tol, closed: closed);
          String areaOf(List<LatLng> l) =>
              closed ? fmtArea(Measure.area(l), _s.areaUnit) : fmtLength(Measure.length(l, closed: false), _s.lengthUnit);
          void apply(List<LatLng> res, String what) {
            final before = _pts.length;
            setState(() {
              _push();
              _pts
                ..clear()
                ..addAll(res);
              _selected = null;
            });
            Navigator.pop(ctx);
            toast(context, '$what: точек $before → ${res.length}, ${closed ? 'площадь' : 'длина'} ${areaOf(res)}');
          }

          return SafeArea(
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
              Text('Обработка трека', style: Theme.of(ctx).textTheme.titleLarge),
              Text('Сейчас: ${_pts.length} точек, ${areaOf(_pts)}. Любое действие можно отменить кнопкой «Отменить».',
                  style: const TextStyle(fontSize: 13)),
              const SizedBox(height: 10),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.flash_off),
                title: const Text('Удалить выбросы'),
                subtitle: const Text('Точки, где GPS «прыгнул» в сторону и вернулся'),
                onTap: () => apply(removeSpikes(_pts, closed: closed), 'Выбросы удалены'),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.gesture),
                title: const Text('Сгладить'),
                subtitle: const Text('Убрать мелкое дрожание линии'),
                onTap: () => apply(smooth(_pts, closed: closed), 'Сглажено'),
              ),
              const Divider(),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.timeline),
                title: Text('Упростить с допуском ${tol.toStringAsFixed(1)} м'),
                subtitle: Text('Останется ${preview.length} точек, ${areaOf(preview)}'),
              ),
              Slider(value: tol, min: 0.2, max: 10, divisions: 49, onChanged: (v) => set(() => tol = v)),
              FilledButton.icon(
                onPressed: () => apply(preview, 'Упрощено'),
                icon: const Icon(Icons.check),
                label: const Text('Упростить'),
              ),
            ]),
          );
        },
      ),
    );
  }

  Widget _dot(Color c, double s) => Container(
        width: s,
        height: s,
        decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: Colors.black87, width: 2)),
      );

  Widget _panel({required Widget child, EdgeInsets padding = const EdgeInsets.all(10)}) {
    final a = Agro.of(context);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: a.mapPanel,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: a.panelBorder, width: a.style == AgroStyle.sun ? 2 : 1),
        boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 10, offset: Offset(0, 3))],
      ),
      child: DefaultTextStyle.merge(style: TextStyle(color: a.onMapPanel), child: child),
    );
  }

  /// Нижняя карточка замера (плавающая или прикреплённая).
  Widget _measureCard() {
    final a = Agro.of(context);
    final isArea = _kind == MeasureType.area;
    final gross = isArea ? Measure.area(_pts) : 0.0;
    final holesA = _holes.fold<double>(0, (x, h) => x + Measure.area(h));
    final net = (gross - holesA).clamp(0, double.infinity).toDouble();
    final len = Measure.length(_pts, closed: isArea && _pts.length > 2);
    final big = Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700, color: a.onMapPanel);

    Widget btn(IconData i, String t, VoidCallback? f) => TextButton.icon(
          onPressed: f,
          icon: Icon(i, size: 20),
          label: Text(t),
          style: TextButton.styleFrom(foregroundColor: a.onMapPanel),
        );

    // разрезание
    if (_cutFor != null) {
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Разрезать «${_cutFor!.name}»', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
        Text('Проведите линию через поле насквозь (точек: ${_cutPts.length})', style: TextStyle(color: a.muted)),
        const SizedBox(height: 6),
        Wrap(alignment: WrapAlignment.end, spacing: 4, children: [
          btn(Icons.undo, 'Точка', _cutPts.isEmpty ? null : _undo),
          btn(Icons.close, 'Отмена', () => setState(() {
                _cutFor = null;
                _cutPts.clear();
              })),
          FilledButton.icon(onPressed: _doCut, icon: const Icon(Icons.content_cut), label: const Text('Разрезать')),
        ]),
      ]);
    }
    // вырез
    if (_holeMode) {
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Вырез внутри поля', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
        Text('Обведите пруд, овраг или постройку (точек: ${_holeDraft.length})', style: TextStyle(color: a.muted)),
        const SizedBox(height: 6),
        Wrap(alignment: WrapAlignment.end, spacing: 4, children: [
          btn(Icons.undo, 'Точка', _holeDraft.isEmpty ? null : _undo),
          btn(Icons.close, 'Отмена', () => setState(() {
                _holeMode = false;
                _holeDraft.clear();
              })),
          FilledButton.icon(onPressed: _finishHole, icon: const Icon(Icons.check), label: const Text('Готово')),
        ]),
      ]);
    }

    final title = isArea
        ? (_pts.length >= 3 ? fmtArea(net, _s.areaUnit) : 'Поставьте точки на карте')
        : fmtLength(len, _s.lengthUnit);
    final sub = [
      if (isArea && _holes.isNotEmpty) 'брутто ${fmtArea(gross, _s.areaUnit)}, вырезы ${_holes.length}',
      if (_editing?.multiPart == true) 'ещё частей: ${_editing!.parts.length}',
      '${isArea ? 'периметр' : 'длина'} ${fmtLength(len, _s.lengthUnit)}',
      'точек ${_pts.length}',
    ].join(' · ');

    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (_editing != null)
              Text('Правка: ${_editing!.name}', style: TextStyle(color: a.gold, fontWeight: FontWeight.w600)),
            AnimatedValue(title, style: big),
            Text(sub, style: TextStyle(color: a.muted, fontSize: 13)),
          ]),
        ),
        IconButton(
          tooltip: _cardOpen ? 'Свернуть' : 'Ещё действия',
          onPressed: () => setState(() => _cardOpen = !_cardOpen),
          icon: AnimatedRotation(
            turns: _cardOpen ? .5 : 0,
            duration: const Duration(milliseconds: 200),
            child: Icon(Icons.expand_less, color: a.onMapPanel),
          ),
        ),
      ]),
      AnimatedSize(
        duration: const Duration(milliseconds: 200),
        child: !_cardOpen
            ? const SizedBox(width: double.infinity)
            : Wrap(spacing: 2, children: [
                if (_selHole != null) ...[
                  btn(Icons.remove_circle_outline, 'Удалить точку выреза', _removeHolePoint),
                  btn(Icons.layers_clear, 'Удалить этот вырез', _removeHole),
                ],
                if (_pts.length >= 5 && !_recording) btn(Icons.auto_fix_high, 'Обработать трек', _trackTools),
                if (_selected != null) ...[
                  btn(Icons.remove_circle_outline, 'Удалить точку', _removeSelected),
                  btn(Icons.center_focus_strong, 'В центр карты', _moveSelectedToCenter),
                ],
                if (_editing != null && _editing!.parts.isNotEmpty && !_recording) _partSwitcher(),
                if (isArea && _pts.length >= 3 && !_recording)
                  btn(Icons.layers_clear, 'Вырез', () => setState(() {
                        _holeMode = true;
                        _holeDraft.clear();
                      })),
                if (_holes.isNotEmpty)
                  btn(Icons.delete_sweep, 'Убрать вырезы', () => setState(() {
                        _push();
                        _holes.clear();
                      })),
                btn(Icons.delete_outline, 'Очистить', _recording ? null : _clear),
                if (_editing != null) btn(Icons.close, 'Отмена правки', _recording ? null : _cancelEditing),
              ]),
      ),
      const SizedBox(height: 4),
      Row(children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: _recording || (_history.isEmpty) ? null : _undo,
            icon: const Icon(Icons.undo),
            label: const Text('Отменить'),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 2,
          child: FilledButton.icon(
            onPressed: _recording ? null : _save,
            icon: const Icon(Icons.save_outlined),
            label: const Text('Сохранить'),
          ),
        ),
      ]),
    ]);
  }

  Widget _pickedCard(FieldRecord f) {
    final a = Agro.of(context);
    final crop = f.crop.isEmpty ? '' : ' · ${f.crop}';
    final val = switch (f.type) {
      MeasureType.area => fmtArea(f.area, _s.areaUnit),
      MeasureType.distance => fmtLength(f.perimeter, _s.lengthUnit),
      MeasureType.poi => fmtCoord(f.points.first, _s.coordFormat),
    };
    Widget act(IconData i, String t, VoidCallback onTap) => Padding(
          padding: const EdgeInsets.only(right: 6, top: 6),
          child: OutlinedButton.icon(
            onPressed: onTap,
            icon: Icon(i, size: 18),
            label: Text(t),
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40), foregroundColor: a.onMapPanel),
          ),
        );
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Container(width: 14, height: 14, decoration: BoxDecoration(color: Color(f.color), shape: BoxShape.circle)),
        const SizedBox(width: 8),
        Expanded(child: Text(f.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17))),
        IconButton(onPressed: () => setState(() => _picked = null), icon: Icon(Icons.close, color: a.onMapPanel)),
      ]),
      AnimatedValue(val, style: Theme.of(context).textTheme.titleLarge?.copyWith(color: a.onMapPanel, fontWeight: FontWeight.w700)),
      Text('${f.season.isEmpty ? '' : 'Сезон ${f.season}'}$crop${f.group.isEmpty ? '' : ' · ${f.group}'}',
          style: TextStyle(color: a.muted)),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          act(Icons.description_outlined, 'Карточка', () async {
            await Navigator.push(context,
                MaterialPageRoute(builder: (_) => RecordEditor(record: f, settings: _s, isNew: false)));
            await _reloadSaved();
            setState(() => _picked = _saved.where((e) => e.id == f.id).firstOrNull);
          }),
          if (f.type != MeasureType.poi)
            act(Icons.edit_location_alt, 'Двигать точки', () {
              _applyAction(FieldAction([f], edit: true));
              toast(context, 'Тяните точку или долго нажмите и ведите. Выберите точку — появятся стрелки для точного сдвига');
            }),
          if (f.type == MeasureType.poi)
            act(Icons.open_with, 'Перенести в центр', () => _movePoi(f)),
          if (f.type == MeasureType.area && _s.cadastre != CadastreSource.none && _s.cadastreCompare)
            act(Icons.account_balance, 'Кадастр', () => _compareCadastre(f)),
          if (f.type == MeasureType.area)
            act(Icons.content_cut, 'Разрезать', () => _applyAction(FieldAction([f], kind: MapActionKind.cut))),
          act(Icons.navigation, 'Навигация', () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => NavigateScreen(
                      target: f.type == MeasureType.poi ? f.points.first : f.center, targetName: f.name, settings: _s)))),
          if (f.type == MeasureType.area) act(Icons.picture_as_pdf, 'Паспорт', () => passportAction(context, f, _s)),
          if (f.type == MeasureType.area && _s.agroTab)
            act(Icons.eco_outlined, 'Агро', () => Navigator.push(
                context, MaterialPageRoute(builder: (_) => FieldCardScreen(settings: _s, field: f)))),
          if (f.type == MeasureType.area)
            act(Icons.alt_route, 'По дорогам', () => Navigator.push(
                context, MaterialPageRoute(builder: (_) => RouteScreen(settings: _s, field: f)))),
          if (f.type == MeasureType.area) act(Icons.social_distance, 'До границы', () => _distanceTo(f)),
          if (f.type == MeasureType.area)
            act(Icons.terrain, 'Уклоны', () => Navigator.push(
                context, MaterialPageRoute(builder: (_) => SlopeScreen(settings: _s, field: f)))),
        ]),
      ),
    ]);
  }

  /// Перенос метки в центр карты (прицел).
  Future<void> _movePoi(FieldRecord f) async {
    final c = _mc.camera.center;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Перенести «${f.name}»?'),
        content: Text('Метка встанет в центр карты (под прицел), сдвиг ${_distance(f.points.first, c).toStringAsFixed(1)} м.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Перенести')),
        ],
      ),
    );
    if (ok != true) return;
    final r = f.copy()
      ..points = [c]
      ..updated = DateTime.now();
    await FieldStore.upsert(r);
    await _reloadSaved();
    AppBus.changed();
    if (mounted) setState(() => _picked = _saved.where((e) => e.id == f.id).firstOrNull);
  }

  /// Сравнение поля с кадастровым участком под его центром.
  Future<void> _compareCadastre(FieldRecord f) async {
    setState(() => _loadingInfo = true);
    ParcelInfo? info;
    String? err;
    try {
      info = await fetchParcelInfo(_s.cadastre, _s.gov4c, f.center, math.max(_mc.camera.zoom, 15.0));
    } catch (e) {
      err = '$e';
    }
    if (!mounted) return;
    setState(() => _loadingInfo = false);
    if (info?.outline == null) {
      toast(context, err ?? 'Под центром поля нет участка в выбранном кадастре');
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CompareScreen(
          settings: _s,
          parcel: info!,
          fields: _saved.where((x) => x.type == MeasureType.area).toList(),
          initial: f,
        ),
      ),
    );
  }

  Future<void> _distanceTo(FieldRecord f) async {
    GpsFix? fix;
    try {
      fix = await PositionService.instance.current();
    } catch (e) {
      if (mounted) toast(context, '$e');
      return;
    }
    if (fix == null || !mounted) return;
    final me = LatLng(fix.lat, fix.lon);
    final (d, near) = distanceToBoundary(me, f.points);
    final inside = pointInField(me, f.points, f.holes);
    setState(() {
      _me = me;
      _searchPoint = near;
    });
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(inside ? 'Вы внутри поля' : 'Вы вне поля'),
        content: Text('До границы «${f.name}»: ${fmtLength(d, _s.lengthUnit)}\n'
            'Точность GPS: ±${fix!.accuracy.toStringAsFixed(1)} м'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  }

  Widget _legend(List<FieldRecord> vis) {
    final byCrop = <String, double>{};
    final colors = <String, int>{};
    for (final f in vis.where((e) => e.type == MeasureType.area)) {
      final k = f.crop.isEmpty ? 'Без культуры' : f.crop;
      byCrop[k] = (byCrop[k] ?? 0) + f.area;
      colors[k] = cropByName(f.crop)?.color ?? f.color;
    }
    final keys = byCrop.keys.toList()..sort((x, y) => byCrop[y]!.compareTo(byCrop[x]!));
    return _panel(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 230, maxHeight: 240),
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Легенда', style: TextStyle(fontWeight: FontWeight.w700)),
            if (keys.isEmpty) const Text('Нет полей', style: TextStyle(fontSize: 12)),
            for (final k in keys)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(children: [
                  Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                          color: Color(colors[k]!).withValues(alpha: .8),
                          border: Border.all(color: Colors.black54),
                          borderRadius: BorderRadius.circular(3))),
                  const SizedBox(width: 6),
                  Expanded(child: Text(k, style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis)),
                  Text(fmtArea(byCrop[k]!, 'ha'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                ]),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _miniMap() {
    final b = _visible;
    final base = _miniBase;
    if (base == null) return const SizedBox.shrink();
    return Container(
      width: 130,
      height: 130,
      decoration: BoxDecoration(
        border: Border.all(color: Agro.of(context).gold, width: 2),
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 8)],
      ),
      clipBehavior: Clip.antiAlias,
      child: IgnorePointer(
        child: FlutterMap(
          mapController: _miniMc,
          options: MapOptions(
            initialCenter: _center,
            initialZoom: math.max(_zoom - 5, 1),
            interactionOptions: const InteractionOptions(flags: InteractiveFlag.none),
          ),
          children: [
            base.layer,
            if (b != null)
              PolygonLayer(polygons: [
                Polygon(
                  points: [b.northWest, b.northEast, b.southEast, b.southWest],
                  color: Colors.yellow.withValues(alpha: .2),
                  borderColor: Colors.yellow,
                  borderStrokeWidth: 2,
                ),
              ]),
          ],
        ),
      ),
    );
  }

  /// Подпись на карте с чёрной обводкой: читается на снимке, схеме и снегу.
  static const _mapLabelStyle = TextStyle(
    color: Colors.white,
    fontWeight: FontWeight.bold,
    fontSize: 12,
    shadows: [
      Shadow(color: Colors.black, offset: Offset(-1, -1)),
      Shadow(color: Colors.black, offset: Offset(1, -1)),
      Shadow(color: Colors.black, offset: Offset(-1, 1)),
      Shadow(color: Colors.black, offset: Offset(1, 1)),
      Shadow(color: Colors.black87, blurRadius: 4),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    final act = _active;
    final isArea = _kind == MeasureType.area;
    final smart = _s.smartMarker && (_mode == Mode.draw || _mode == Mode.poi);
    final vis = _visibleSaved;
    final showMeasure = (_mode == Mode.draw || _mode == Mode.gps) &&
        (_pts.isNotEmpty || _editing != null || _cutFor != null || _holeMode || _recording);
    final picked = _picked;

    final polygons = <Polygon>[
      for (final f in vis.where((f) => f.type == MeasureType.area))
        Polygon(
          points: f.points,
          holePointsList: f.holes.isEmpty ? null : f.holes,
          color: Color(f.color).withValues(alpha: f.fillOpacity),
          borderColor: picked?.id == f.id || AppBus.hover.value == f.id ? Brand.goldLight : Color(f.color),
          borderStrokeWidth: picked?.id == f.id || AppBus.hover.value == f.id ? f.strokeWidth + 3 : f.strokeWidth,
          pattern: f.dashed ? StrokePattern.dashed(segments: const [12, 8]) : StrokePattern.solid(),
          // при сотнях полей на мелком масштабе подписи скрываются — карта не тормозит и не пестрит
          label: _s.showAreaLabels && (_zoom >= 12 || vis.length <= 60) ? '${f.name}\n${fmtArea(f.area, _s.areaUnit)}' : null,
          labelStyle: _mapLabelStyle,
        ),
      for (final f in vis.where((f) => f.type == MeasureType.area && f.multiPart))
        for (final part in f.parts)
          Polygon(
            points: part.outer,
            holePointsList: part.holes.isEmpty ? null : part.holes,
            color: Color(f.color).withValues(alpha: f.fillOpacity),
            borderColor: picked?.id == f.id ? Brand.goldLight : Color(f.color),
            borderStrokeWidth: picked?.id == f.id ? f.strokeWidth + 3 : f.strokeWidth,
            pattern: f.dashed ? StrokePattern.dashed(segments: const [12, 8]) : StrokePattern.solid(),
          ),
      if (isArea && _pts.length >= 3 && _cutFor == null)
        Polygon(
          points: _pts,
          holePointsList: _holes.isEmpty ? null : _holes,
          color: Colors.yellow.withValues(alpha: 0.28),
          borderColor: Colors.yellowAccent,
          borderStrokeWidth: 3,
        ),
      if (_editing != null)
        for (final part in _editing!.parts)
          Polygon(
            points: part.outer,
            holePointsList: part.holes.isEmpty ? null : part.holes,
            color: Colors.yellow.withValues(alpha: .12),
            borderColor: Colors.yellowAccent,
            borderStrokeWidth: 2,
            pattern: StrokePattern.dashed(segments: const [8, 6]),
          ),
      if (_holeDraft.length >= 3)
        Polygon(points: _holeDraft, color: Colors.cyan.withValues(alpha: .3), borderColor: Colors.cyanAccent, borderStrokeWidth: 2),
    ];

    final polylines = <Polyline>[
      if (_zoom >= 11 || vis.length <= 40)
      for (final f in vis.where((f) => f.type == MeasureType.area))
        for (final h in _hatchFor(f))
          Polyline(points: h, color: Color(f.color).withValues(alpha: .7), strokeWidth: 1.2),
      for (final f in vis.where((f) => f.type == MeasureType.distance))
        Polyline(
          points: f.points,
          color: picked?.id == f.id ? Brand.goldLight : Color(f.color),
          strokeWidth: picked?.id == f.id ? f.strokeWidth + 3 : f.strokeWidth + 0.5,
          pattern: f.dashed ? StrokePattern.dashed(segments: const [12, 8]) : StrokePattern.solid(),
        ),
      if (_pts.length >= 2 && (!isArea || _pts.length == 2) && _cutFor == null)
        Polyline(points: _pts, color: Colors.yellowAccent, strokeWidth: 3),
      if (_cutPts.length >= 2) Polyline(points: _cutPts, color: Colors.redAccent, strokeWidth: 3),
      if (_holeDraft.length == 2) Polyline(points: _holeDraft, color: Colors.cyanAccent, strokeWidth: 2),
    ];

    // нижняя зона: карточка (если есть) и панель режимов
    final hasCard = showMeasure || (picked != null && _mode == Mode.view);
    final barH = _s.cabMode ? 84.0 : 70.0;
    final cardH = !hasCard ? 0.0 : (_cardMini ? 62.0 : (_cardOpen ? 230.0 : 170.0));
    final fabBottom = barH + cardH + 12;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 8,
        title: Row(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.asset('assets/logo_round.png', width: 32, height: 32),
          ),
          const SizedBox(width: 10),
          if (_s.oneHand)
            const Text('Замер полей')
          else
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(22),
                onTap: _unifiedSearch,
                child: Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: .14),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: Colors.white.withValues(alpha: .35)),
                  ),
                  child: const Row(children: [
                    Icon(Icons.search, size: 20, color: Colors.white),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text('Поле, место, координаты, кад. №',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 15, color: Colors.white, fontWeight: FontWeight.w400)),
                    ),
                  ]),
                ),
              ),
            ),
        ]),
        actions: [
          const SyncStatusButton(),
          if (!_s.oneHand)
            IconButton(
              tooltip: 'Фильтр полей на карте',
              onPressed: _filtersSheet,
              icon: Badge(
                isLabelVisible: _filterCount > 0,
                label: Text('$_filterCount'),
                child: Icon(_filterCount > 0 ? Icons.filter_alt : Icons.filter_alt_outlined),
              ),
            ),
        ],
      ),
      body: CallbackShortcuts(
        bindings: _shortcuts,
        child: Focus(
          focusNode: _keys,
          autofocus: true,
          child: Listener(
            onPointerDown: (_) {
              if (!_keys.hasFocus) _keys.requestFocus();
            },
            child: Stack(children: [
        RepaintBoundary(
          key: _printKey,
          child: FlutterMap(
          key: _mapKey,
          mapController: _mc,
          options: MapOptions(
            initialCenter: const LatLng(50.0, 62.0),
            initialZoom: 4,
            maxZoom: 21,
            onTap: _onTap,
            onLongPress: _longPress,
            onPositionChanged: (cam, gesture) {
              _center = cam.center;
              AppBus.mapCenter = cam.center;
              _zoom = cam.zoom;
              _visible = cam.visibleBounds;
              final rot = cam.rotation;
              if (_s.miniMap) {
                try {
                  _miniMc.move(cam.center, math.max(cam.zoom - 5, 1));
                } catch (_) {}
              }
              if (smart || _s.miniMap || (rot - _rotation).abs() > 1) {
                setState(() => _rotation = rot);
              }
            },
            interactionOptions: InteractionOptions(
              flags: (_dragIndex != null || _dragHole != null || _calibKey != null)
                  ? InteractiveFlag.none
                  : InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
          ),
          children: [
            for (final l in act.base) _shifted(_baseKey, l.layer),
            if (act.custom != null) _shifted(_customKey, Opacity(opacity: _s.opacity, child: act.custom!.layer)),
            if (act.cadastre != null) _shifted(_cadKey, Opacity(opacity: _s.opacity, child: act.cadastre!.layer)),
            if (_s.themeMode == 4 || (_s.themeMode == 5 && Theme.of(context).brightness == Brightness.dark)) IgnorePointer(child: Container(color: Colors.black.withValues(alpha: .35))),
            if (_s.fortEnabled && _s.fortShowZones) ..._fortZonesLayers(),
            PolygonLayer(polygons: polygons),
            PolylineLayer(polylines: polylines),
            if (_s.fortEnabled) ..._fortTracksLayers(),
            if (_s.fortEnabled && _s.fortShowOnMap) _fortVehiclesLayer(),
            MarkerLayer(markers: [
              for (final f in vis.where((f) => f.type == MeasureType.poi))
                Marker(
                  point: f.points.first,
                  width: 40,
                  height: 40,
                  alignment: Alignment.topCenter,
                  child: GestureDetector(
                    onTap: () => setState(() {
                      _picked = f;
                      _mode = Mode.view;
                    }),
                    child: Icon(Icons.location_on,
                        color: Color(f.color), size: picked?.id == f.id ? 44 : 38,
                        shadows: const [Shadow(blurRadius: 4)]),
                  ),
                ),
              ..._editMarkers(),
              if (_meShown != null)
                Marker(
                  point: _meShown!,
                  width: _calibKey == 'gps' ? 34.0 : 24.0,
                  height: _calibKey == 'gps' ? 34.0 : 24.0,
                  child: Container(
                    decoration: BoxDecoration(
                      color: _calibKey == 'gps' ? Colors.orange : Colors.blue,
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 3),
                      boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 4)],
                    ),
                  ),
                ),
              if (_infoPoint != null)
                Marker(
                  point: _infoPoint!,
                  width: 40,
                  height: 40,
                  alignment: Alignment.topCenter,
                  child: const Icon(Icons.location_on, color: Colors.red, size: 40),
                ),
              if (_searchPoint != null)
                Marker(
                  point: _searchPoint!,
                  width: 40,
                  height: 40,
                  alignment: Alignment.topCenter,
                  child: GestureDetector(
                    onTap: () => setState(() => _searchPoint = null),
                    child: const Icon(Icons.flag, color: Colors.purpleAccent, size: 36),
                  ),
                ),
            ]),
            const SimpleAttributionWidget(source: Text('© OSM, Esri, Яндекс, 2ГИС, Google, Bing · НСПД · ЕГКН')),
          ],
        ),
        ),
        // калибровка: жест сдвигает снимок
        if (_calibKey != null)
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanUpdate: (d) {
                final r = _rotation * math.pi / 180;
                // экранный сдвиг → сдвиг на местности (с учётом поворота карты)
                final dx = d.delta.dx * math.cos(-r) - d.delta.dy * math.sin(-r);
                final dy = d.delta.dx * math.sin(-r) + d.delta.dy * math.cos(-r);
                _nudge(dx * _mpp, -dy * _mpp);
              },
            ),
          ),
        if (_calibKey != null) Positioned(top: 8, left: 8, right: 8, child: _calibPanel()),
        // при рисовании — выбор «площадь / длина»
        if (_calibKey == null && (_mode == Mode.draw || _mode == Mode.gps) && _cutFor == null)
          Positioned(
            top: 8,
            left: 0,
            right: 0,
            child: Center(child: _panel(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4), child: _kindBar())),
          ),
        // активный фильтр — заметная плашка со сбросом
        if (_calibKey == null && _filterCount > 0 && _mode == Mode.view)
          Positioned(
            top: 8,
            left: 0,
            right: 0,
            child: Center(
              child: _panel(
                padding: const EdgeInsets.fromLTRB(12, 2, 2, 2),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.filter_alt, size: 18),
                  const SizedBox(width: 6),
                  Text('Фильтр: ${[..._fCrops, ..._fGroups, if (_s.mapCurrentSeasonOnly) 'сезон ${_s.currentSeason}'].join(', ')}',
                      style: const TextStyle(fontSize: 13)),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Сбросить фильтр',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () {
                      setState(() {
                        _fCrops.clear();
                        _fGroups.clear();
                        _s.mapCurrentSeasonOnly = false;
                      });
                      _s.save();
                    },
                  ),
                ]),
              ),
            ),
          ),
        if (smart || _holeMode || _cutFor != null && _s.smartMarker)
          IgnorePointer(child: Center(child: Icon(Icons.add, size: 48, color: Brand.goldLight, shadows: const [Shadow(blurRadius: 6)]))),
        if (smart)
          Positioned(
            top: 64,
            left: 0,
            right: 0,
            child: Center(
              child: _panel(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Text(fmtCoord(_center, _s.coordFormat), style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
            ),
          ),
        if (_mode == Mode.gps && _fix != null)
          Positioned(
            top: 64,
            left: 0,
            right: 0,
            child: Center(
              child: _panel(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.gps_fixed,
                      size: 18,
                      color: _fix!.accuracy <= 5
                          ? Colors.green
                          : (_fix!.accuracy <= _s.gpsMinAccuracy ? Colors.orange : Colors.red)),
                  const SizedBox(width: 6),
                  Text('±${_fix!.accuracy.toStringAsFixed(_fix!.accuracy < 1 ? 2 : 1)} м · ${_fix!.qualityName}'
                      '${_paused ? ' · ПАУЗА' : ''}'
                      '${_s.gpsOffset > 0 ? ' · смещ. ${_s.gpsOffset.toStringAsFixed(1)} м ${_s.gpsOffsetSide > 0 ? '→' : '←'}' : ''}'),
                ]),
              ),
            ),
          ),
        if (_s.showLegend) Positioned(left: 8, top: 64, child: _legend(vis)),
        // компас — только когда карта повёрнута или включено следование (иначе в «Ещё»)
        if (_followHeading || _rotation.abs() > 0.5)
        Positioned(
          right: 10,
          top: 64,
          child: FloatingActionButton.small(
            heroTag: 'north',
            tooltip: 'Север вверху / поворот по компасу',
            backgroundColor: _followHeading ? Colors.orange : a.mapPanel,
            foregroundColor: a.onMapPanel,
            onPressed: _toggleCompass,
            child: Transform.rotate(
              angle: _rotation * math.pi / 180,
              child: const Icon(Icons.navigation, color: Colors.redAccent),
            ),
          ),
        ),
        if (_loadingInfo) const Center(child: CircularProgressIndicator()),
        // правые кнопки
        Positioned(
          right: 10,
          bottom: fabBottom,
          child: Transform.scale(
            scale: _s.cabMode ? 1.25 : 1.0,
            alignment: Alignment.bottomRight,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
            if (_mode == Mode.gps) ...[
              FloatingActionButton.extended(
                heroTag: 'rec',
                backgroundColor: _recording ? Colors.red.shade700 : null,
                foregroundColor: _recording ? Colors.white : null,
                onPressed: _toggleRecording,
                icon: Icon(_recording ? Icons.stop : Icons.fiber_manual_record),
                label: Text(_recording ? 'Стоп' : 'Авто-обход'),
              ),
              const SizedBox(height: 10),
              if (!_recording) ...[
                FloatingActionButton.extended(
                  heroTag: 'gpspt',
                  onPressed: _gpsPointHere,
                  icon: const Icon(Icons.add_location_alt),
                  label: Text(_s.gpsAveraging ? 'Точка (усредн.)' : 'Точка здесь'),
                ),
                const SizedBox(height: 10),
                FloatingActionButton.small(
                  heroTag: 'offset',
                  tooltip: 'Смещение трека',
                  onPressed: _offsetDialog,
                  child: const Icon(Icons.swap_horiz),
                ),
                const SizedBox(height: 10),
              ],
            ],
            if (_mode == Mode.poi) ...[
              FloatingActionButton.extended(
                heroTag: 'poigps',
                onPressed: _gpsPointHere,
                icon: const Icon(Icons.my_location),
                label: const Text('Метка по GPS'),
              ),
              const SizedBox(height: 10),
            ],
            if (smart || (_holeMode && _s.smartMarker) || (_cutFor != null && _s.smartMarker)) ...[
              FloatingActionButton.extended(
                heroTag: 'smart',
                onPressed: _smartAdd,
                icon: const Icon(Icons.add),
                label: const Text('В прицел'),
              ),
              const SizedBox(height: 10),
            ],
            if (_mode == Mode.draw || _mode == Mode.poi)
              FloatingActionButton.small(
                heroTag: 'smarttoggle',
                tooltip: 'Умный маркер (прицел в центре)',
                backgroundColor: _s.smartMarker ? Colors.orange : a.mapPanel,
                foregroundColor: _s.smartMarker ? Colors.white : a.onMapPanel,
                onPressed: () {
                  setState(() {
                    _s.smartMarker = !_s.smartMarker;
                    _center = _mc.camera.center;
                  });
                  _s.save();
                },
                child: const Icon(Icons.center_focus_strong),
              ),
            const SizedBox(height: 10),
            FloatingActionButton.small(
              heroTag: 'fitAll',
              tooltip: 'Все поля на экран',
              onPressed: _fitAllFields,
              child: const Icon(Icons.fit_screen),
            ),
            const SizedBox(height: 10),
            FloatingActionButton(
              heroTag: 'me',
              tooltip: 'Моё местоположение',
              onPressed: _locateMe,
              child: const Icon(Icons.my_location),
            ),
          ]),
          ),
        ),
        if (_s.miniMap)
          Positioned(
            left: 10,
            bottom: fabBottom,
            child: _miniMap(),
          ),
        // низ экрана: карточка замера / поля и панель режимов
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: SafeArea(
            top: false,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (hasCard)
          Padding(
            padding: EdgeInsets.fromLTRB(_s.floatingCard ? 10 : 0, 0, _s.floatingCard ? 10 : 0, 6),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              transitionBuilder: (c, anim) => SlideTransition(
                position: Tween(begin: const Offset(0, .3), end: Offset.zero).animate(anim),
                child: FadeTransition(opacity: anim, child: c),
              ),
              child: Container(
                key: ValueKey('${showMeasure ? 'm' : 'p${picked?.id}'}$_cardMini'),
                padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                decoration: BoxDecoration(
                  color: a.mapPanel,
                  borderRadius: _s.floatingCard ? BorderRadius.circular(18) : const BorderRadius.vertical(top: Radius.circular(18)),
                  border: Border(
                    top: BorderSide(color: a.gold, width: 3),
                    left: BorderSide(color: a.panelBorder),
                    right: BorderSide(color: a.panelBorder),
                    bottom: BorderSide(color: a.panelBorder),
                  ),
                  boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 14, offset: Offset(0, 4))],
                ),
                child: DefaultTextStyle.merge(
                  style: TextStyle(color: a.onMapPanel),
                  child: _cardMini
                      ? _miniStrip(showMeasure, picked)
                      : Stack(clipBehavior: Clip.none, children: [
                          showMeasure ? _measureCard() : _pickedCard(picked!),
                          // свернуть в полоску
                          Positioned(
                            top: -10,
                            left: 0,
                            right: 0,
                            child: Center(
                              child: InkWell(
                                onTap: () => setState(() => _cardMini = true),
                                child: Container(
                                  width: 48,
                                  height: 16,
                                  alignment: Alignment.center,
                                  child: Container(
                                    width: 36,
                                    height: 4,
                                    decoration: BoxDecoration(color: a.muted, borderRadius: BorderRadius.circular(2)),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ]),
                ),
              ),
            ),
          ),
        if (_calibKey == null)
          Padding(padding: const EdgeInsets.fromLTRB(8, 0, 8, 8), child: SizedBox(height: barH - 8, child: _bottomBar())),
            ]),
          ),
        ),
      ]),
          ),
        ),
      ),
    );
  }

  /// Свёрнутая карточка: одна строка с главным значением.
  Widget _miniStrip(bool measure, FieldRecord? picked) {
    final a = Agro.of(context);
    String title;
    if (measure) {
      final isArea = _kind == MeasureType.area;
      title = isArea
          ? (_pts.length >= 3 ? fmtArea(Measure.area(_pts) - _holes.fold<double>(0, (s, h) => s + Measure.area(h)), _s.areaUnit) : 'Точек: ${_pts.length}')
          : fmtLength(Measure.length(_pts, closed: false), _s.lengthUnit);
    } else {
      final f = picked!;
      title = '${f.name} · ${f.type == MeasureType.area ? fmtArea(f.area, _s.areaUnit) : fmtLength(f.perimeter, _s.lengthUnit)}';
    }
    return InkWell(
      onTap: () => setState(() => _cardMini = false),
      child: Row(children: [
        Expanded(
          child: Text(title,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: a.onMapPanel)),
        ),
        if (measure && _mode == Mode.draw && _pts.length >= (_kind == MeasureType.area ? 3 : 2))
          IconButton(tooltip: 'Сохранить', icon: const Icon(Icons.save_outlined), onPressed: _save),
        Icon(Icons.expand_less, color: a.onMapPanel),
      ]),
    );
  }

  // ================= калибровка слоёв =================

  String get _baseKey => 'base${_s.baseMap}';
  String get _customKey => 'custom${_s.activeCustomLayer}';
  String get _cadKey =>
      'cad${_s.cadastre.index}${_s.cadastre == CadastreSource.gov4c ? '_${_s.gov4cDistrict}' : ''}';

  // калибровка GPS перетаскиванием: исходная точка и поправка на момент начала
  LatLng? _gpsBase;
  double _gpsE0 = 0, _gpsN0 = 0;

  LatLng? get _meShown {
    if (_calibKey == 'gps' && _gpsBase != null) {
      return ShiftedLayer.shift(_gpsBase!, _s.gpsCalibE - _gpsE0, _s.gpsCalibN - _gpsN0);
    }
    return _me;
  }

  Future<void> _startGpsCalibration() async {
    if (!await _ensurePermission()) return;
    GpsFix? f;
    try {
      f = await PositionService.instance.current();
    } catch (e) {
      if (mounted) toast(context, 'Нет координат GPS: $e');
      return;
    }
    if (f == null || !mounted) return;
    final p = LatLng(f.lat, f.lon);
    setState(() {
      _gpsBase = p;
      _gpsE0 = _s.gpsCalibOn ? _s.gpsCalibE : 0;
      _gpsN0 = _s.gpsCalibOn ? _s.gpsCalibN : 0;
      if (!_s.gpsCalibOn) {
        _s.gpsCalibE = 0;
        _s.gpsCalibN = 0;
      }
      _s.gpsCalibOn = true;
      _me = p;
      _calibKey = 'gps';
      _calibTitle = 'точка GPS';
      _picked = null;
    });
    _mc.move(p, math.max(_mc.camera.zoom, 18.0));
  }

  Widget _shifted(String key, Widget child) {
    final o = _s.layerOffsets[key];
    if (o == null) return child;
    return ShiftedLayer(east: o[0], north: o[1], child: child);
  }

  void _nudge(double east, double north) {
    final k = _calibKey;
    if (k == null) return;
    if (k == 'gps') {
      setState(() {
        _s.gpsCalibE += east;
        _s.gpsCalibN += north;
      });
      return;
    }
    final o = _s.layerOffsets[k] ?? [0.0, 0.0];
    setState(() => _s.layerOffsets[k] = [o[0] + east, o[1] + north]);
  }

  Future<void> _startCalibration() async {
    final act = _active;
    final targets = <(String, String)>[
      (_baseKey, 'Подложка: ${baseMapNames[_s.baseMap]}'),
      if (act.cadastre != null) (_cadKey, act.cadastre!.title),
      if (act.custom != null) (_customKey, 'Свой слой: ${act.custom!.title}'),
      ('gps', 'Точка GPS — перетащить на ориентир'),
    ];
    if (!mounted) return;
    final pick = targets.length == 1
        ? targets.first
        : await showDialog<(String, String)>(
            context: context,
            builder: (ctx) => SimpleDialog(
              title: const Text('Что калибровать?'),
              children: [
                for (final t in targets)
                  SimpleDialogOption(onPressed: () => Navigator.pop(ctx, t), child: Text(t.$2)),
              ],
            ),
          );
    if (pick == null) return;
    if (pick.$1 == 'gps') {
      _startGpsCalibration();
      return;
    }
    setState(() {
      _calibKey = pick.$1;
      _calibTitle = pick.$2;
      _picked = null;
    });
  }

  Widget _calibPanel() {
    final a = Agro.of(context);
    final gps = _calibKey == 'gps';
    final o = gps ? [_s.gpsCalibE, _s.gpsCalibN] : (_s.layerOffsets[_calibKey] ?? [0.0, 0.0]);
    String f(double v) => '${v >= 0 ? '+' : '−'}${v.abs().toStringAsFixed(1)} м';
    Widget arrow(IconData i, double e, double n) => IconButton.filledTonal(
          onPressed: () => _nudge(e * _calibStep, n * _calibStep),
          icon: Icon(i),
        );
    return _panel(
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Калибровка: $_calibTitle', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
        Text(
            gps
                ? 'Встаньте на заметный ориентир (угол поля, столб, перекрёсток дорог) и перетащите оранжевую '
                    'точку на это место на снимке. Стрелки — точная подстройка. Снимок должен быть откалиброван заранее.'
                : 'Двигайте снимок пальцем, пока он не совпадёт с вашими полями и точками GPS. '
                    'Стрелки — точная подстройка.',
            style: TextStyle(color: a.muted, fontSize: 12)),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(child: Text('Восток ${f(o[0])}\nСевер ${f(o[1])}', style: const TextStyle(fontWeight: FontWeight.w600))),
          Column(children: [
            arrow(Icons.keyboard_arrow_up, 0, 1),
            Row(mainAxisSize: MainAxisSize.min, children: [
              arrow(Icons.keyboard_arrow_left, -1, 0),
              const SizedBox(width: 4),
              arrow(Icons.keyboard_arrow_right, 1, 0),
            ]),
            arrow(Icons.keyboard_arrow_down, 0, -1),
          ]),
        ]),
        Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          for (final st in [0.2, 1.0, 5.0])
            ChoiceChip(label: Text('шаг ${st == 0.2 ? '0,2' : st.toStringAsFixed(0)} м'), selected: _calibStep == st,
                onSelected: (_) => setState(() => _calibStep = st)),
          IconButton(
            tooltip: 'Приблизить',
            onPressed: () => _mc.move(_mc.camera.center, math.min(_mc.camera.zoom + 1, 21.0)),
            icon: const Icon(Icons.zoom_in),
          ),
          IconButton(
            tooltip: 'Отдалить',
            onPressed: () => _mc.move(_mc.camera.center, math.max(_mc.camera.zoom - 1, 3.0)),
            icon: const Icon(Icons.zoom_out),
          ),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          TextButton(
            onPressed: () => setState(() {
              if (gps) {
                _s.gpsCalibE = 0;
                _s.gpsCalibN = 0;
              } else {
                _s.layerOffsets.remove(_calibKey);
              }
            }),
            child: const Text('Сброс'),
          ),
          const Spacer(),
          FilledButton.icon(
            onPressed: () {
              if (gps) {
                _me = _meShown;
                _s.gpsCalibOn = _s.gpsCalibE != 0 || _s.gpsCalibN != 0;
                _gpsBase = null;
              }
              _s.save();
              setState(() => _calibKey = null);
              toast(context, gps ? 'Поправка GPS сохранена' : 'Смещение сохранено');
            },
            icon: const Icon(Icons.check),
            label: const Text('Готово'),
          ),
        ]),
      ]),
    );
  }

  // ================= Fort Monitor =================

  List<Widget> _fortZonesLayers() => [
        ValueListenableBuilder<List<FortZone>>(
          valueListenable: FortService.instance.zones,
          builder: (_, zones, __) => PolygonLayer(polygons: [
            for (final z in zones.where((z) => z.points.length >= 3))
              Polygon(
                points: z.points,
                color: Colors.blue.withValues(alpha: .08),
                borderColor: Colors.lightBlueAccent,
                borderStrokeWidth: 1.5,
                pattern: StrokePattern.dashed(segments: const [6, 5]),
                label: z.name,
                labelStyle: const TextStyle(color: Colors.lightBlueAccent, fontSize: 11, shadows: [Shadow(blurRadius: 3)]),
              ),
          ]),
        ),
        ValueListenableBuilder<List<FortZone>>(
          valueListenable: FortService.instance.zones,
          builder: (_, zones, __) => CircleLayer(circles: [
            for (final z in zones.where((z) => z.points.length < 3 && z.radius > 0))
              CircleMarker(
                point: z.points.first,
                radius: z.radius,
                useRadiusInMeter: true,
                color: Colors.blue.withValues(alpha: .08),
                borderColor: Colors.lightBlueAccent,
                borderStrokeWidth: 1.5,
              ),
          ]),
        ),
      ];

  List<Widget> _fortTracksLayers() => [
        ValueListenableBuilder<List<FortTrackView>>(
          valueListenable: FortService.instance.tracks,
          builder: (_, tracks, __) => PolylineLayer(polylines: [
            for (final t in tracks)
              Polyline(
                points: t.points.map((e) => e.p).toList(),
                color: Color(t.vehicle.color),
                strokeWidth: 3.5,
                borderColor: Colors.black54,
                borderStrokeWidth: 1,
              ),
          ]),
        ),
        ValueListenableBuilder<List<FortTrackView>>(
          valueListenable: FortService.instance.tracks,
          builder: (_, tracks, __) => MarkerLayer(markers: [
            for (final t in tracks)
              for (final st in t.stops)
                Marker(
                  point: st.p,
                  width: 26,
                  height: 26,
                  child: Tooltip(
                    message: 'Стоянка ${st.duration.inMinutes} мин',
                    child: Container(
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: Color(t.vehicle.color),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                      ),
                      child: const Text('P', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
                    ),
                  ),
                ),
          ]),
        ),
      ];

  Widget _fortVehiclesLayer() => ValueListenableBuilder<Map<String, FortState>>(
        valueListenable: FortService.instance.positions,
        builder: (_, pos, __) => MarkerLayer(markers: [
          for (final v in _s.fortVehicles)
            if (pos[v.id]?.p != null)
              Marker(
                point: pos[v.id]!.p!,
                width: 120,
                height: 58,
                alignment: Alignment.topCenter,
                child: GestureDetector(
                  onTap: () => showFortVehicleSheet(context, _s, v),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: .7),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Color(v.color)),
                      ),
                      child: Text(
                        '${v.name}${pos[v.id]!.speed != null ? ' · ${pos[v.id]!.speed!.toStringAsFixed(0)} км/ч' : ''}',
                        style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Icon(Icons.local_shipping, color: Color(v.color), size: 30, shadows: const [Shadow(blurRadius: 4)]),
                  ]),
                ),
              ),
        ]),
      );

  Future<void> _offsetDialog() async {
    final c = TextEditingController(text: _s.gpsOffset.toStringAsFixed(1));
    var side = _s.gpsOffsetSide;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Смещение трека'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Например, идёте вдоль забора в 1,5 м от границы поля — задайте 1,5 м и сторону, где поле.',
                style: TextStyle(fontSize: 13)),
            const SizedBox(height: 10),
            TextField(
              controller: c,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Смещение', suffixText: 'м'),
            ),
            const SizedBox(height: 10),
            SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: -1, icon: Icon(Icons.arrow_back), label: Text('Влево')),
                ButtonSegment(value: 1, icon: Icon(Icons.arrow_forward), label: Text('Вправо')),
              ],
              selected: {side},
              onSelectionChanged: (v) => set(() => side = v.first),
            ),
          ]),
          actions: [
            TextButton(
                onPressed: () {
                  c.text = '0';
                  Navigator.pop(ctx, true);
                },
                child: const Text('Без смещения')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('OK')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    setState(() {
      _s.gpsOffset = (double.tryParse(c.text.replaceAll(',', '.')) ?? 0).clamp(0, 100).toDouble();
      _s.gpsOffsetSide = side;
    });
    await _s.save();
  }
}

/// Лист с информацией об участке (используется картой и поиском по номеру).
Future<void> showParcelSheet(
  BuildContext context,
  AppSettings s,
  ParcelInfo? info,
  String? err, {
  LatLng? point,
  required List<FieldRecord> saved,
  void Function(List<LatLng> outline)? onTakeOutline,
}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.55,
      maxChildSize: 0.92,
      builder: (ctx, sc) => ListView(
        controller: sc,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          Text(
            err != null
                ? 'Ошибка запроса'
                : info == null
                    ? 'Участок не найден'
                    : 'Участок (${info.source})',
            style: Theme.of(ctx).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          if (err != null) Text(err),
          if (info == null && err == null)
            const Text('В этой точке нет участка в выбранном кадастре (или он не загружен на текущем масштабе).'),
          if (info != null) ...[
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (info.outline != null && onTakeOutline != null)
                FilledButton.icon(
                  icon: const Icon(Icons.crop_square),
                  label: Text('В замер (${fmtArea(Measure.area(info.outline!), s.areaUnit)})'),
                  onPressed: () {
                    onTakeOutline(info.outline!);
                    Navigator.pop(ctx);
                  },
                ),
              if (info.outline != null && s.cadastreCompare)
                OutlinedButton.icon(
                  icon: const Icon(Icons.compare),
                  label: const Text('Сравнить с полем'),
                  onPressed: () {
                    final cand = saved.where((f) => f.type == MeasureType.area).toList();
                    FieldRecord? best;
                    if (point != null) {
                      best = cand.where((f) => pointInField(point, f.points, f.holes)).firstOrNull;
                    }
                    Navigator.pop(ctx);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => CompareScreen(settings: s, parcel: info, fields: cand, initial: best),
                      ),
                    );
                  },
                ),
            ]),
            const SizedBox(height: 8),
            ...info.fields.map((e) => ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: SelectableText(e.value),
                  subtitle: Text(e.key),
                )),
            const Divider(),
            Text('Государственные сервисы', style: Theme.of(ctx).textTheme.titleSmall),
            for (final l in parcelLinks(info))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.open_in_new),
                title: Text(l.key),
                onTap: () => launchUrl(l.value, mode: LaunchMode.externalApplication),
              ),
          ],
        ],
      ),
    ),
  );
}
