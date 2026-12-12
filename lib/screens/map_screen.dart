import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../cadastre/cadastre.dart';
import '../data/storage.dart';
import '../data/units.dart';
import '../geo/coords.dart';
import '../geo/measure.dart';
import '../map/layers.dart';
import 'fields_screen.dart';
import 'gps_average_dialog.dart';
import 'navigate_screen.dart';
import 'offline_screen.dart';
import 'record_editor.dart';
import 'settings_screen.dart';

enum Mode { view, draw, gps, poi }

class MapScreen extends StatefulWidget {
  final AppSettings settings;
  const MapScreen({super.key, required this.settings});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  final _mc = MapController();
  final _mapKey = GlobalKey();
  late final AppSettings _s = widget.settings;
  ActiveLayers? _layers;
  String _layerSig = '';
  List<FieldRecord> _saved = [];

  Mode _mode = Mode.draw;
  MeasureType _kind = MeasureType.area;
  final List<LatLng> _pts = [];
  final List<List<LatLng>> _history = [];
  FieldRecord? _editing;
  int? _selected;
  int? _dragIndex;

  StreamSubscription<Position>? _gpsSub;
  bool _recording = false;
  LatLng? _me;
  double? _acc;
  double? _alt;
  LatLng? _infoPoint;
  LatLng? _searchPoint;
  bool _loadingInfo = false;
  LatLng _center = const LatLng(50.0, 62.0);

  static const _distance = Distance();

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final saved = await FieldStore.load();
    if (!mounted) return;
    setState(() => _saved = saved);
  }

  /// Слои пересоздаются только при смене настроек (иначе карта мигает).
  ActiveLayers get _active {
    final cl = _s.activeCustomLayer >= 0 && _s.activeCustomLayer < _s.customLayers.length
        ? _s.customLayers[_s.activeCustomLayer].toJson()
        : null;
    final sig = jsonEncode([_s.baseMap, _s.cadastre.index, _s.gov4cDistrict, _s.gov4cEpsg, cl]);
    if (_layers == null || sig != _layerSig) {
      _layers = activeLayers(_s);
      _layerSig = sig;
    }
    return _layers!;
  }

  @override
  void dispose() {
    _gpsSub?.cancel();
    super.dispose();
  }

  // ================= Правка точек с отменой =================

  void _push() {
    _history.add(List.of(_pts));
    if (_history.length > 200) _history.removeAt(0);
  }

  void _undo() {
    if (_history.isEmpty) return;
    setState(() {
      _pts
        ..clear()
        ..addAll(_history.removeLast());
      _selected = null;
    });
  }

  void _addPoint(LatLng p) {
    setState(() {
      _push();
      _pts.add(p);
      _selected = null;
    });
  }

  void _insertAt(int i, LatLng p) {
    setState(() {
      _push();
      _pts.insert(i, p);
      _selected = i;
    });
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

  void _clear() {
    setState(() {
      if (_pts.isNotEmpty) _push();
      _pts.clear();
      _selected = null;
    });
  }

  void _cancelEditing() {
    setState(() {
      _editing = null;
      _pts.clear();
      _history.clear();
      _selected = null;
    });
  }

  LatLng? _globalToLatLng(Offset global) {
    final box = _mapKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return null;
    return _mc.camera.offsetToCrs(box.globalToLocal(global));
  }

  // ================= GPS =================

  Future<bool> _ensurePermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      _toast('Включите геолокацию (GPS)');
      return false;
    }
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
    if (p == LocationPermission.denied || p == LocationPermission.deniedForever) {
      _toast('Нет доступа к геолокации');
      return false;
    }
    return true;
  }

  Future<Position?> _currentPosition() async {
    if (!await _ensurePermission()) return null;
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.best),
      );
      setState(() {
        _me = LatLng(pos.latitude, pos.longitude);
        _acc = pos.accuracy;
        _alt = pos.altitude;
      });
      return pos;
    } catch (e) {
      _toast('Не удалось получить координаты: $e');
      return null;
    }
  }

  Future<void> _locateMe() async {
    final pos = await _currentPosition();
    if (pos == null) return;
    _mc.move(LatLng(pos.latitude, pos.longitude), _mc.camera.zoom < 15 ? 17 : _mc.camera.zoom);
  }

  /// Точка по GPS: с усреднением (если включено) или по одному замеру.
  Future<LatLng?> _gpsFix() async {
    if (_s.gpsAveraging) {
      if (!await _ensurePermission()) return null;
      if (!mounted) return null;
      final r = await GpsAverageDialog.show(context, _s.gpsAvgSeconds, _s.gpsMinAccuracy);
      if (r == null) return null;
      setState(() {
        _me = r.point;
        _acc = r.accuracy;
      });
      _toast('Усреднено ${r.samples} замеров, ±${r.accuracy.toStringAsFixed(1)} м');
      return r.point;
    }
    final pos = await _currentPosition();
    if (pos == null) return null;
    _toast('Точность ±${pos.accuracy.toStringAsFixed(1)} м');
    return LatLng(pos.latitude, pos.longitude);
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

  Future<void> _toggleRecording() async {
    if (_recording) {
      await _gpsSub?.cancel();
      _gpsSub = null;
      setState(() => _recording = false);
      return;
    }
    if (!await _ensurePermission()) return;
    setState(() {
      _push();
      _pts.clear();
      _recording = true;
    });
    final LocationSettings settings = Platform.isAndroid
        ? AndroidSettings(
            accuracy: LocationAccuracy.best,
            distanceFilter: 1,
            intervalDuration: const Duration(seconds: 1),
            foregroundNotificationConfig: const ForegroundNotificationConfig(
              notificationTitle: 'Замер поля',
              notificationText: 'Идёт запись GPS-обхода',
              enableWakeLock: true,
            ),
          )
        : const LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: 1);
    _gpsSub = Geolocator.getPositionStream(locationSettings: settings).listen((pos) {
      final p = LatLng(pos.latitude, pos.longitude);
      setState(() {
        _me = p;
        _acc = pos.accuracy;
        _alt = pos.altitude;
        if (pos.accuracy <= _s.gpsMinAccuracy &&
            (_pts.isEmpty || _distance(_pts.last, p) >= _s.gpsMinStep)) {
          _pts.add(p);
        }
      });
      _mc.move(p, _mc.camera.zoom);
    }, onError: (e) => _toast('Ошибка GPS: $e'));
  }

  // ================= Нажатия по карте =================

  void _onTap(TapPosition _, LatLng p) {
    switch (_mode) {
      case Mode.draw:
        if (_selected != null) {
          setState(() => _selected = null);
        } else if (!_s.smartMarker) {
          _addPoint(p);
        }
      case Mode.poi:
        if (!_s.smartMarker) _createPoi(p);
      case Mode.view:
        _showInfo(p);
      case Mode.gps:
        break;
    }
  }

  void _smartAdd() {
    final c = _mc.camera.center;
    if (_mode == Mode.poi) {
      _createPoi(c);
    } else {
      _addPoint(c);
    }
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
      MaterialPageRoute(
        builder: (_) => RecordEditor(record: r, settings: _s, isNew: true),
      ),
    );
    if (res != null) await _reloadSaved();
  }

  Future<void> _reloadSaved() async {
    final saved = await FieldStore.load();
    if (mounted) setState(() => _saved = saved);
  }

  // ================= Информация об участке =================

  Future<void> _showInfo(LatLng p) async {
    if (_s.cadastre == CadastreSource.none) {
      _toast('Включите кадастровый слой (кнопка «Слои»)');
      return;
    }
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
    await _infoSheet(info0, err0);
    if (mounted) setState(() => _infoPoint = null);
  }

  Future<void> _infoSheet(ParcelInfo? info, String? err) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.5,
        maxChildSize: 0.9,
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
              const Text('В этой точке нет участка в выбранном кадастре '
                  '(или он ещё не загружен на текущем масштабе).'),
            if (info != null) ...[
              if (info.outline != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: FilledButton.icon(
                    icon: const Icon(Icons.crop_square),
                    label: Text('Взять контур в замер '
                        '(${fmtArea(Measure.area(info.outline!), _s.areaUnit)})'),
                    onPressed: () {
                      setState(() {
                        _push();
                        _pts
                          ..clear()
                          ..addAll(info.outline!);
                        _kind = MeasureType.area;
                        _mode = Mode.draw;
                      });
                      Navigator.pop(ctx);
                    },
                  ),
                ),
              ...info.fields.map((e) => ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: SelectableText(e.value),
                    subtitle: Text(e.key),
                  )),
            ],
          ],
        ),
      ),
    );
  }

  // ================= Сохранение =================

  Future<void> _save() async {
    final need = _kind == MeasureType.area ? 3 : 2;
    if (_pts.length < need) {
      _toast('Нужно минимум $need точки');
      return;
    }
    final base = _editing;
    final r = base != null
        ? (FieldRecord.fromJson(base.toJson())
          ..points = List.of(_pts)
          ..type = _kind
          ..updated = DateTime.now())
        : FieldRecord(
            id: FieldStore.newId(),
            name: '${_kind == MeasureType.area ? 'Поле' : 'Маршрут'} '
                '${_saved.where((e) => e.type == _kind).length + 1}',
            type: _kind,
            points: List.of(_pts),
            created: DateTime.now(),
            season: _s.currentSeason,
            color: _kind == MeasureType.area ? 0xFFFFEB3B : 0xFF03A9F4,
          );
    final res = await Navigator.push<FieldRecord>(
      context,
      MaterialPageRoute(
        builder: (_) => RecordEditor(record: r, settings: _s, isNew: base == null),
      ),
    );
    if (res == null) return;
    await _reloadSaved();
    setState(() {
      _pts.clear();
      _history.clear();
      _editing = null;
      _selected = null;
    });
    _toast('Сохранено: ${res.name}');
  }

  Future<void> _openList() async {
    final a = await Navigator.push<FieldAction>(
      context,
      MaterialPageRoute(builder: (_) => FieldsScreen(settings: _s)),
    );
    await _reloadSaved();
    if (a == null || a.records.isEmpty) return;
    final r = a.records.first;
    if (a.edit && r.type != MeasureType.poi) {
      setState(() {
        _editing = r;
        _kind = r.type;
        _mode = Mode.draw;
        _pts
          ..clear()
          ..addAll(r.points);
        _history.clear();
        _selected = null;
      });
    }
    final allPts = a.records.expand((e) => e.points).toList();
    if (allPts.isEmpty) return;
    if (allPts.length == 1) {
      _mc.move(allPts.first, 17);
    } else {
      _mc.fitCamera(CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(allPts),
        padding: const EdgeInsets.all(60),
      ));
    }
  }

  void _openOffline() {
    final b = _mc.camera.visibleBounds;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => OfflineScreen(
          bounds: b,
          currentZoom: _mc.camera.zoom.round(),
          layers: _active.all,
        ),
      ),
    );
  }

  // ================= Поиск =================

  Future<void> _search() async {
    final c = TextEditingController();
    final q = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Поиск'),
        content: TextField(
          controller: c,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Адрес, село или координаты 51.12, 71.43',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Найти')),
        ],
      ),
    );
    if (q == null || q.trim().isEmpty) return;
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
        _toast('Ничего не найдено');
        return;
      }
      final pick = res.length == 1
          ? res.first
          : await showDialog<GeoResult>(
              context: context,
              builder: (ctx) => SimpleDialog(
                title: const Text('Результаты'),
                children: res
                    .map((e) => SimpleDialogOption(
                          onPressed: () => Navigator.pop(ctx, e),
                          child: Text(e.name),
                        ))
                    .toList(),
              ),
            );
      if (pick == null) return;
      setState(() => _searchPoint = pick.point);
      _mc.move(pick.point, 15);
    } catch (e) {
      _toast(e.toString().replaceFirst('Exception: ', ''));
    }
  }

  // ================= Слои =================

  void _layersSheet() {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          void upd(VoidCallback f) {
            setSheet(f);
            setState(() {});
            _s.save();
          }

          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              children: [
                Text('Подложка', style: Theme.of(ctx).textTheme.titleMedium),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (var i = 0; i < baseMapNames.length; i++)
                      ChoiceChip(
                        label: Text(baseMapNames[i]),
                        selected: _s.baseMap == i,
                        onSelected: (_) => upd(() => _s.baseMap = i),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                Text('Кадастровая карта', style: Theme.of(ctx).textTheme.titleMedium),
                ...CadastreSource.values.map((c) => RadioListTile<CadastreSource>(
                      contentPadding: EdgeInsets.zero,
                      value: c,
                      groupValue: _s.cadastre,
                      title: Text(c.title),
                      subtitle: c == CadastreSource.gov4c && _s.gov4cDistrict == 0
                          ? const Text('Нужно указать district_id в настройках')
                          : null,
                      onChanged: (v) => upd(() => _s.cadastre = v!),
                    )),
                if (_s.customLayers.isNotEmpty) ...[
                  Text('Свои слои', style: Theme.of(ctx).textTheme.titleMedium),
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
                const SizedBox(height: 8),
                Text('Прозрачность наложений', style: Theme.of(ctx).textTheme.titleMedium),
                Slider(
                  value: _s.opacity,
                  min: 0.2,
                  max: 1,
                  onChanged: (v) => upd(() => _s.opacity = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Показывать сохранённые замеры'),
                  value: _s.showSavedOnMap,
                  onChanged: (v) => upd(() => _s.showSavedOnMap = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('Только текущий сезон (${_s.currentSeason})'),
                  value: _s.mapCurrentSeasonOnly,
                  onChanged: (v) => upd(() => _s.mapCurrentSeasonOnly = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Длины сторон на карте'),
                  value: _s.showEdgeLengths,
                  onChanged: (v) => upd(() => _s.showEdgeLengths = v),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _openOffline();
                  },
                  icon: const Icon(Icons.download_for_offline),
                  label: const Text('Скачать видимый район для офлайна'),
                ),
                const SizedBox(height: 8),
                const Text('Границы участков кадастра видны с масштаба ~14 и крупнее. '
                    'Свои слои (дрон-снимки, WMS) добавляются в Настройках.',
                    style: TextStyle(fontSize: 12)),
              ],
            ),
          );
        },
      ),
    );
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  // ================= Отрисовка =================

  List<Marker> _editMarkers() {
    final out = <Marker>[];
    if (_pts.isEmpty || _recording) return out;
    final closed = _kind == MeasureType.area && _pts.length > 2;
    final edges = closed ? _pts.length : _pts.length - 1;
    final showLabels = _s.showEdgeLengths && _pts.length <= 80;

    // середины сторон: длина + вставка точки
    if (_mode == Mode.draw && _pts.length <= 150) {
      for (var i = 0; i < edges; i++) {
        final a = _pts[i], b = _pts[(i + 1) % _pts.length];
        final mid = LatLng((a.latitude + b.latitude) / 2, (a.longitude + b.longitude) / 2);
        final len = _distance(a, b);
        out.add(Marker(
          point: mid,
          width: showLabels ? 84 : 22,
          height: 22,
          child: GestureDetector(
            onTap: () => _insertAt(i + 1, mid),
            child: Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: Colors.white70),
              ),
              child: Text(
                showLabels ? '+ ${fmtLength(len, _s.lengthUnit)}' : '+',
                style: const TextStyle(color: Colors.white, fontSize: 11),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ));
      }
    }

    // вершины: нажатие — выбрать, перетаскивание — двигать
    if (_mode == Mode.draw && _pts.length <= 300) {
      for (var i = 0; i < _pts.length; i++) {
        final sel = _selected == i;
        out.add(Marker(
          point: _pts[i],
          width: 34,
          height: 34,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _selected = sel ? null : i),
            onPanStart: (_) => setState(() {
              _push();
              _dragIndex = i;
              _selected = i;
            }),
            onPanUpdate: (d) {
              final ll = _globalToLatLng(d.globalPosition);
              if (ll != null && _dragIndex != null) setState(() => _pts[_dragIndex!] = ll);
            },
            onPanEnd: (_) => setState(() => _dragIndex = null),
            onPanCancel: () => setState(() => _dragIndex = null),
            child: Center(
              child: Container(
                width: sel ? 22 : (i == 0 ? 18 : 14),
                height: sel ? 22 : (i == 0 ? 18 : 14),
                decoration: BoxDecoration(
                  color: sel ? Colors.orange : (i == 0 ? Colors.red : Colors.white),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.black87, width: 2),
                ),
              ),
            ),
          ),
        ));
      }
    }
    return out;
  }

  Widget _modeBar() {
    Widget chip(Mode m, IconData icon, String label) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: ChoiceChip(
            avatar: Icon(icon, size: 18),
            label: Text(label),
            selected: _mode == m,
            onSelected: _recording ? null : (_) => setState(() {
                  _mode = m;
                  _selected = null;
                }),
          ),
        );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(children: [
        chip(Mode.draw, Icons.touch_app, 'Рисовать'),
        chip(Mode.gps, Icons.directions_walk, 'GPS'),
        chip(Mode.poi, Icons.place, 'Метка'),
        chip(Mode.view, Icons.info_outline, 'Инфо'),
        if (_mode == Mode.draw || _mode == Mode.gps) ...[
          const SizedBox(width: 8),
          SegmentedButton<MeasureType>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: MeasureType.area, icon: Icon(Icons.crop_square), label: Text('Площадь')),
              ButtonSegment(value: MeasureType.distance, icon: Icon(Icons.timeline), label: Text('Длина')),
            ],
            selected: {_kind},
            onSelectionChanged: _recording ? null : (v) => setState(() => _kind = v.first),
          ),
        ],
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final act = _active;
    final isArea = _kind == MeasureType.area;
    final area = isArea ? Measure.area(_pts) : 0.0;
    final len = Measure.length(_pts, closed: isArea && _pts.length > 2);
    final smart = _s.smartMarker && (_mode == Mode.draw || _mode == Mode.poi);
    final savedVisible = _s.showSavedOnMap
        ? _saved
            .where((f) =>
                f.id != _editing?.id &&
                !f.archived &&
                (!_s.mapCurrentSeasonOnly || f.season == _s.currentSeason))
            .toList()
        : <FieldRecord>[];

    return Scaffold(
      appBar: AppBar(
        title: Text(_editing == null ? 'Замер полей' : 'Правка: ${_editing!.name}'),
        actions: [
          IconButton(icon: const Icon(Icons.search), tooltip: 'Поиск', onPressed: _search),
          IconButton(
            icon: const Icon(Icons.explore),
            tooltip: 'Компас',
            onPressed: () => Navigator.push(
                context, MaterialPageRoute(builder: (_) => NavigateScreen(settings: _s))),
          ),
          IconButton(icon: const Icon(Icons.layers), tooltip: 'Слои', onPressed: _layersSheet),
          IconButton(icon: const Icon(Icons.folder_open), tooltip: 'Мои замеры', onPressed: _openList),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Настройки',
            onPressed: () async {
              await Navigator.push(
                  context, MaterialPageRoute(builder: (_) => SettingsScreen(settings: _s)));
              await _reloadSaved();
              setState(() {});
            },
          ),
        ],
      ),
      body: Column(children: [
        Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: _modeBar()),
        Expanded(
          child: Stack(children: [
            FlutterMap(
              key: _mapKey,
              mapController: _mc,
              options: MapOptions(
                initialCenter: const LatLng(50.0, 62.0),
                initialZoom: 4,
                maxZoom: 21,
                onTap: _onTap,
                onPositionChanged: (cam, _) {
                  if (smart) setState(() => _center = cam.center);
                },
                interactionOptions: InteractionOptions(
                  flags: _dragIndex != null
                      ? InteractiveFlag.none
                      : InteractiveFlag.all & ~InteractiveFlag.rotate,
                ),
              ),
              children: [
                for (final l in act.base) l.layer,
                if (act.custom != null) Opacity(opacity: _s.opacity, child: act.custom!.layer),
                if (act.cadastre != null) Opacity(opacity: _s.opacity, child: act.cadastre!.layer),
                PolygonLayer(polygons: [
                  for (final f in savedVisible.where((f) => f.type == MeasureType.area))
                    Polygon(
                      points: f.points,
                      color: Color(f.color).withValues(alpha: 0.18),
                      borderColor: Color(f.color),
                      borderStrokeWidth: 2,
                      label: f.name,
                      labelStyle: const TextStyle(
                          color: Colors.white, fontWeight: FontWeight.bold,
                          shadows: [Shadow(blurRadius: 3)]),
                    ),
                  if (isArea && _pts.length >= 3)
                    Polygon(
                      points: _pts,
                      color: Colors.yellow.withValues(alpha: 0.28),
                      borderColor: Colors.yellowAccent,
                      borderStrokeWidth: 3,
                    ),
                ]),
                PolylineLayer(polylines: [
                  for (final f in savedVisible.where((f) => f.type == MeasureType.distance))
                    Polyline(points: f.points, color: Color(f.color), strokeWidth: 3),
                  if (_pts.length >= 2 && (!isArea || _pts.length == 2))
                    Polyline(points: _pts, color: Colors.yellowAccent, strokeWidth: 3),
                ]),
                MarkerLayer(markers: [
                  for (final f in savedVisible.where((f) => f.type == MeasureType.poi))
                    Marker(
                      point: f.points.first,
                      width: 36,
                      height: 36,
                      alignment: Alignment.topCenter,
                      child: GestureDetector(
                        onTap: () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => RecordEditor(record: f, settings: _s, isNew: false),
                            ),
                          );
                          await _reloadSaved();
                        },
                        child: Icon(Icons.location_on, color: Color(f.color), size: 36),
                      ),
                    ),
                  ..._editMarkers(),
                  if (_me != null)
                    Marker(
                      point: _me!,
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
                const SimpleAttributionWidget(
                  source: Text('© OpenStreetMap, Esri, OpenTopoMap · НСПД · ЕГКН'),
                ),
              ],
            ),
            if (smart)
              const IgnorePointer(
                child: Center(child: Icon(Icons.add, size: 44, color: Colors.redAccent)),
              ),
            if (smart)
              Positioned(
                top: 8,
                left: 0,
                right: 0,
                child: Center(
                  child: Chip(label: Text(fmtCoord(_center, _s.coordFormat))),
                ),
              ),
            if (_loadingInfo) const Center(child: CircularProgressIndicator()),
            if (_mode == Mode.gps && _acc != null)
              Positioned(
                top: 8,
                left: 0,
                right: 0,
                child: Center(
                  child: Chip(
                    avatar: Icon(Icons.gps_fixed,
                        color: _acc! <= 5
                            ? Colors.green
                            : (_acc! <= _s.gpsMinAccuracy ? Colors.orange : Colors.red)),
                    label: Text('±${_acc!.toStringAsFixed(1)} м'
                        '${_alt != null ? ' · выс. ${_alt!.toStringAsFixed(0)} м' : ''}'
                        ' · точек ${_pts.length}'),
                  ),
                ),
              ),
          ]),
        ),
      ]),
      floatingActionButton: Column(mainAxisSize: MainAxisSize.min, children: [
        if (_mode == Mode.gps) ...[
          FloatingActionButton.extended(
            heroTag: 'rec',
            backgroundColor: _recording ? Colors.red : null,
            onPressed: _toggleRecording,
            icon: Icon(_recording ? Icons.stop : Icons.fiber_manual_record),
            label: Text(_recording ? 'Стоп' : 'Авто-обход'),
          ),
          const SizedBox(height: 10),
          if (!_recording)
            FloatingActionButton.extended(
              heroTag: 'gpspt',
              onPressed: _gpsPointHere,
              icon: const Icon(Icons.add_location_alt),
              label: Text(_s.gpsAveraging ? 'Точка здесь (усредн.)' : 'Точка здесь'),
            ),
          const SizedBox(height: 10),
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
        if (smart) ...[
          FloatingActionButton.extended(
            heroTag: 'smart',
            onPressed: _smartAdd,
            icon: const Icon(Icons.add),
            label: Text(_mode == Mode.poi ? 'Метка в прицел' : 'Точка в прицел'),
          ),
          const SizedBox(height: 10),
        ],
        FloatingActionButton.small(
          heroTag: 'smarttoggle',
          tooltip: 'Умный маркер (прицел)',
          backgroundColor: _s.smartMarker ? Colors.orange : null,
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
        FloatingActionButton(
          heroTag: 'me',
          onPressed: _locateMe,
          child: const Icon(Icons.my_location),
        ),
      ]),
      bottomNavigationBar: (_pts.isEmpty && _editing == null)
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(
                    isArea
                        ? (_pts.length >= 3 ? fmtArea(area, _s.areaUnit) : 'Добавьте ещё точки')
                        : fmtLength(len, _s.lengthUnit),
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  Text('${isArea ? 'Периметр' : 'Длина'}: ${fmtLength(len, _s.lengthUnit)}'
                      ' · точек: ${_pts.length}'),
                  const SizedBox(height: 4),
                  Wrap(alignment: WrapAlignment.center, spacing: 4, children: [
                    if (_selected != null) ...[
                      TextButton.icon(
                        onPressed: _removeSelected,
                        icon: const Icon(Icons.remove_circle_outline),
                        label: const Text('Удалить точку'),
                      ),
                      if (_s.smartMarker)
                        TextButton.icon(
                          onPressed: _moveSelectedToCenter,
                          icon: const Icon(Icons.center_focus_strong),
                          label: const Text('В прицел'),
                        ),
                    ],
                    TextButton.icon(
                      onPressed: _recording || _history.isEmpty ? null : _undo,
                      icon: const Icon(Icons.undo),
                      label: const Text('Отменить'),
                    ),
                    TextButton.icon(
                      onPressed: _recording ? null : _clear,
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('Очистить'),
                    ),
                    if (_editing != null)
                      TextButton.icon(
                        onPressed: _recording ? null : _cancelEditing,
                        icon: const Icon(Icons.close),
                        label: const Text('Отмена правки'),
                      ),
                    FilledButton.icon(
                      onPressed: _recording ? null : _save,
                      icon: const Icon(Icons.save),
                      label: const Text('Сохранить'),
                    ),
                  ]),
                ]),
              ),
            ),
    );
  }
}
