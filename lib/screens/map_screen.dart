import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../cadastre/cadastre.dart';
import '../data/storage.dart';
import '../geo/measure.dart';
import 'fields_screen.dart';
import 'settings_screen.dart';

enum Mode { view, draw, gps }

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  final _mc = MapController();
  AppSettings _s = AppSettings();
  Mode _mode = Mode.draw;
  final List<LatLng> _pts = [];
  List<FieldRecord> _saved = [];

  StreamSubscription<Position>? _gpsSub;
  bool _recording = false;
  LatLng? _me;
  double? _acc;
  LatLng? _infoPoint;
  bool _loadingInfo = false;

  static const _distance = Distance();

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final s = await AppSettings.load();
    final saved = await FieldStore.load();
    if (!mounted) return;
    setState(() {
      _s = s;
      _saved = saved;
    });
  }

  @override
  void dispose() {
    _gpsSub?.cancel();
    super.dispose();
  }

  // ---------------- GPS ----------------

  Future<bool> _ensurePermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      _toast('Включите геолокацию (GPS) на телефоне');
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

  Future<void> _locateMe() async {
    if (!await _ensurePermission()) return;
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.best),
      );
      final p = LatLng(pos.latitude, pos.longitude);
      setState(() {
        _me = p;
        _acc = pos.accuracy;
      });
      _mc.move(p, _mc.camera.zoom < 15 ? 16 : _mc.camera.zoom);
    } catch (e) {
      _toast('Не удалось получить координаты: $e');
    }
  }

  Future<void> _toggleRecording() async {
    if (_recording) {
      await _gpsSub?.cancel();
      _gpsSub = null;
      setState(() => _recording = false);
      if (_pts.length >= 3) _toast('Обход завершён — контур замкнут');
      return;
    }
    if (!await _ensurePermission()) return;
    setState(() {
      _pts.clear();
      _recording = true;
    });
    final LocationSettings settings = Platform.isAndroid
        ? AndroidSettings(
            accuracy: LocationAccuracy.best,
            distanceFilter: 2,
            intervalDuration: const Duration(seconds: 1),
            foregroundNotificationConfig: const ForegroundNotificationConfig(
              notificationTitle: 'Замер поля',
              notificationText: 'Идёт запись GPS-обхода',
              enableWakeLock: true,
            ),
          )
        : const LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: 2);
    _gpsSub = Geolocator.getPositionStream(locationSettings: settings).listen((pos) {
      final p = LatLng(pos.latitude, pos.longitude);
      setState(() {
        _me = p;
        _acc = pos.accuracy;
        // отбрасываем точки с плохой точностью и «дрожание» на месте
        if (pos.accuracy <= 20 &&
            (_pts.isEmpty || _distance(_pts.last, p) >= 2)) {
          _pts.add(p);
        }
      });
      _mc.move(p, _mc.camera.zoom);
    }, onError: (e) => _toast('Ошибка GPS: $e'));
  }

  // ---------------- Карта ----------------

  void _onTap(TapPosition _, LatLng p) {
    switch (_mode) {
      case Mode.draw:
        setState(() => _pts.add(p));
      case Mode.view:
        _showInfo(p);
      case Mode.gps:
        break;
    }
  }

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
                        '(${Measure.formatArea(Measure.area(info.outline!))})'),
                    onPressed: () {
                      setState(() {
                        _pts
                          ..clear()
                          ..addAll(info.outline!);
                        _mode = Mode.draw;
                      });
                      Navigator.pop(ctx);
                    },
                  ),
                ),
              ...info.fields.map((e) => ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(e.value),
                    subtitle: Text(e.key),
                  )),
            ],
          ],
        ),
      ),
    );
  }

  // ---------------- Сохранение ----------------

  Future<void> _save() async {
    if (_pts.length < 3) {
      _toast('Нужно минимум 3 точки');
      return;
    }
    final name = TextEditingController(text: 'Поле ${_saved.length + 1}');
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Сохранить поле'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Название')),
          TextField(controller: note, decoration: const InputDecoration(labelText: 'Заметка')),
          const SizedBox(height: 12),
          Text(Measure.formatArea(Measure.area(_pts))),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Сохранить')),
        ],
      ),
    );
    if (ok != true) return;
    final r = FieldRecord(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: name.text.trim().isEmpty ? 'Поле' : name.text.trim(),
      note: note.text.trim(),
      points: List.of(_pts),
      created: DateTime.now(),
    );
    await FieldStore.add(r);
    final saved = await FieldStore.load();
    setState(() {
      _saved = saved;
      _pts.clear();
    });
    _toast('Сохранено: ${r.name}');
  }

  Future<void> _openList() async {
    final r = await Navigator.push<FieldRecord>(
        context, MaterialPageRoute(builder: (_) => const FieldsScreen()));
    final saved = await FieldStore.load();
    setState(() => _saved = saved);
    if (r != null && r.points.isNotEmpty) {
      _mc.fitCamera(CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(r.points),
        padding: const EdgeInsets.all(60),
      ));
    }
  }

  // ---------------- Слои ----------------

  void _layersSheet() {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          void upd(VoidCallback f) {
            setSheet(f);
            setState(() {});
            _s.save();
          }

          return ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              const ListTile(title: Text('Подложка')),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 0, label: Text('Схема'), icon: Icon(Icons.map)),
                  ButtonSegment(value: 1, label: Text('Спутник'), icon: Icon(Icons.satellite_alt)),
                ],
                selected: {_s.baseMap},
                onSelectionChanged: (v) => upd(() => _s.baseMap = v.first),
              ),
              const ListTile(title: Text('Кадастровая карта')),
              ...CadastreSource.values.map((c) => RadioListTile<CadastreSource>(
                    value: c,
                    groupValue: _s.cadastre,
                    title: Text(c.title),
                    subtitle: c == CadastreSource.gov4c && _s.gov4cDistrict == 0
                        ? const Text('Нужно указать district_id в настройках')
                        : null,
                    onChanged: (v) => upd(() => _s.cadastre = v!),
                  )),
              ListTile(
                title: const Text('Прозрачность кадастра'),
                subtitle: Slider(
                  value: _s.opacity,
                  min: 0.2,
                  max: 1,
                  onChanged: (v) => upd(() => _s.opacity = v),
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: Text('Границы участков видны с масштаба ~14 и крупнее.',
                    style: TextStyle(fontSize: 12)),
              ),
            ],
          );
        },
      ),
    );
  }

  void _toast(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  // ---------------- UI ----------------

  @override
  Widget build(BuildContext context) {
    final cad = cadastreLayer(_s.cadastre, _s.gov4c, _s.opacity);
    final area = Measure.area(_pts);
    final perim = Measure.length(_pts, closed: _pts.length > 2);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Замер полей'),
        actions: [
          IconButton(icon: const Icon(Icons.layers), tooltip: 'Слои', onPressed: _layersSheet),
          IconButton(icon: const Icon(Icons.list), tooltip: 'Мои поля', onPressed: _openList),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Настройки',
            onPressed: () async {
              await Navigator.push(context,
                  MaterialPageRoute(builder: (_) => SettingsScreen(settings: _s)));
              setState(() {});
            },
          ),
        ],
      ),
      body: Stack(children: [
        FlutterMap(
          mapController: _mc,
          options: MapOptions(
            initialCenter: const LatLng(50.0, 62.0),
            initialZoom: 4,
            maxZoom: 20,
            onTap: _onTap,
          ),
          children: [
            _s.baseMap == 1
                ? TileLayer(
                    key: const ValueKey('sat'),
                    urlTemplate:
                        'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
                    maxNativeZoom: 19,
                    userAgentPackageName: 'kz.fieldmeasure.app',
                  )
                : TileLayer(
                    key: const ValueKey('osm'),
                    urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    maxNativeZoom: 19,
                    userAgentPackageName: 'kz.fieldmeasure.app',
                  ),
            if (cad != null) cad,
            PolygonLayer(polygons: [
              for (final f in _saved)
                Polygon(
                  points: f.points,
                  color: Colors.lightBlueAccent.withValues(alpha: 0.18),
                  borderColor: Colors.lightBlueAccent,
                  borderStrokeWidth: 2,
                  label: f.name,
                ),
              if (_pts.length >= 3)
                Polygon(
                  points: _pts,
                  color: Colors.yellow.withValues(alpha: 0.30),
                  borderColor: Colors.yellowAccent,
                  borderStrokeWidth: 3,
                ),
            ]),
            if (_pts.length == 2)
              PolylineLayer(polylines: [
                Polyline(points: _pts, color: Colors.yellowAccent, strokeWidth: 3),
              ]),
            MarkerLayer(markers: [
              if (_mode == Mode.draw)
                for (var i = 0; i < _pts.length; i++)
                  Marker(
                    point: _pts[i],
                    width: i == 0 ? 18 : 14,
                    height: i == 0 ? 18 : 14,
                    child: Container(
                      decoration: BoxDecoration(
                        color: i == 0 ? Colors.red : Colors.white,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.black87, width: 2),
                      ),
                    ),
                  ),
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
            ]),
            const SimpleAttributionWidget(
              source: Text('© OpenStreetMap, Esri · НСПД · ЕГКН'),
            ),
          ],
        ),
        // переключатель режимов
        Positioned(
          top: 8,
          left: 8,
          right: 8,
          child: Center(
            child: Material(
              elevation: 3,
              borderRadius: BorderRadius.circular(24),
              child: SegmentedButton<Mode>(
                segments: const [
                  ButtonSegment(value: Mode.view, icon: Icon(Icons.info_outline), label: Text('Инфо')),
                  ButtonSegment(value: Mode.draw, icon: Icon(Icons.touch_app), label: Text('Точки')),
                  ButtonSegment(value: Mode.gps, icon: Icon(Icons.directions_walk), label: Text('GPS')),
                ],
                selected: {_mode},
                onSelectionChanged: _recording ? null : (v) => setState(() => _mode = v.first),
              ),
            ),
          ),
        ),
        if (_loadingInfo) const Center(child: CircularProgressIndicator()),
        if (_mode == Mode.gps && _acc != null)
          Positioned(
            top: 64,
            left: 0,
            right: 0,
            child: Center(
              child: Chip(
                avatar: Icon(Icons.gps_fixed,
                    color: _acc! <= 5 ? Colors.green : (_acc! <= 20 ? Colors.orange : Colors.red)),
                label: Text('Точность ±${_acc!.toStringAsFixed(1)} м · точек ${_pts.length}'),
              ),
            ),
          ),
      ]),
      floatingActionButton: Column(mainAxisSize: MainAxisSize.min, children: [
        if (_mode == Mode.gps)
          FloatingActionButton.extended(
            heroTag: 'rec',
            backgroundColor: _recording ? Colors.red : null,
            onPressed: _toggleRecording,
            icon: Icon(_recording ? Icons.stop : Icons.fiber_manual_record),
            label: Text(_recording ? 'Стоп' : 'Начать обход'),
          ),
        const SizedBox(height: 12),
        FloatingActionButton(
          heroTag: 'me',
          onPressed: _locateMe,
          child: const Icon(Icons.my_location),
        ),
      ]),
      bottomNavigationBar: _pts.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(
                    _pts.length >= 3 ? Measure.formatArea(area) : 'Добавьте ещё точки',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  Text('${_pts.length >= 3 ? 'Периметр' : 'Длина'}: ${Measure.formatLength(perim)}'
                      ' · точек: ${_pts.length}'),
                  const SizedBox(height: 6),
                  Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                    TextButton.icon(
                      onPressed: _recording ? null : () => setState(() => _pts.removeLast()),
                      icon: const Icon(Icons.undo),
                      label: const Text('Отменить'),
                    ),
                    TextButton.icon(
                      onPressed: _recording ? null : () => setState(_pts.clear),
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('Очистить'),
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
