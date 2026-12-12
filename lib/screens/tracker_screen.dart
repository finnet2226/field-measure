import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../data/storage.dart';
import '../data/units.dart';
import '../gps/track_logger.dart';
import '../map/layers.dart';
import '../ui/widgets.dart';

/// Фоновый трекинг техники и отчёт по дням.
class TrackerScreen extends StatefulWidget {
  final AppSettings settings;
  const TrackerScreen({super.key, required this.settings});

  @override
  State<TrackerScreen> createState() => _TrackerScreenState();
}

class _TrackerScreenState extends State<TrackerScreen> {
  final _log = TrackLogger.instance;
  late final _vehicle = TextEditingController(text: widget.settings.trackerVehicle);
  List<DayStats> _days = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final days = await TrackLogger.days();
    final out = <DayStats>[];
    for (final d in days.take(60)) {
      out.add(DayStats(d, await TrackLogger.load(d)));
    }
    if (mounted) {
      setState(() {
        _days = out;
        _loading = false;
      });
    }
  }

  Future<void> _toggle() async {
    try {
      if (_log.running.value) {
        await _log.stop();
        await _reload();
      } else {
        widget.settings.trackerVehicle = _vehicle.text.trim().isEmpty ? 'Техника' : _vehicle.text.trim();
        await widget.settings.save();
        await _log.start(widget.settings.trackerVehicle);
      }
      setState(() {});
    } catch (e) {
      if (mounted) toast(context, e.toString().replaceFirst('Exception: ', ''));
    }
  }

  String _dur(Duration d) => '${d.inHours} ч ${(d.inMinutes % 60).toString().padLeft(2, '0')} мин';
  String _hm(DateTime? t) =>
      t == null ? '—' : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    return Scaffold(
      appBar: AppBar(title: const Text('Треки техники')),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(14), children: [
          AgroBox(
            title: 'Запись',
            icon: Icons.agriculture,
            child: ValueListenableBuilder<bool>(
              valueListenable: _log.running,
              builder: (_, on, __) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                TextField(
                  controller: _vehicle,
                  enabled: !on,
                  decoration: const InputDecoration(labelText: 'Техника / водитель', prefixIcon: Icon(Icons.badge)),
                ),
                const SizedBox(height: 12),
                if (on)
                  ValueListenableBuilder<double>(
                    valueListenable: _log.todayDistance,
                    builder: (_, d, __) => InfoRow('Пройдено сегодня', fmtLength(d, s.lengthUnit)),
                  ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  style: on ? FilledButton.styleFrom(backgroundColor: Colors.red.shade700, foregroundColor: Colors.white) : null,
                  onPressed: _toggle,
                  icon: Icon(on ? Icons.stop : Icons.play_arrow),
                  label: Text(on ? 'Остановить запись' : 'Начать запись трека'),
                ),
                const SizedBox(height: 8),
                Text(
                  'Запись идёт в фоне, в том числе при выключенном экране (значок в шторке уведомлений). '
                  'Точки пишутся каждые 3 м или 15 с.',
                  style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor),
                ),
              ]),
            ),
          ),
          if (_loading) const Center(child: CircularProgressIndicator()),
          if (!_loading && _days.isEmpty)
            const AgroBox(child: Text('Треков пока нет.')),
          for (final d in _days)
            AgroBox(
              title: d.day,
              icon: Icons.calendar_today,
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => _DayScreen(stats: d, settings: s)))
                  .then((_) => _reload()),
              child: Column(children: [
                InfoRow('Пробег', fmtLength(d.distance, s.lengthUnit)),
                InfoRow('В движении', _dur(d.moving)),
                InfoRow('Средняя / макс. скорость',
                    '${(d.avgSpeed * 3.6).toStringAsFixed(1)} / ${(d.maxSpeed * 3.6).toStringAsFixed(0)} км/ч'),
                InfoRow('Начало — конец', '${_hm(d.start)} — ${_hm(d.end)}'),
                InfoRow('Техника', d.vehicles.join(', ')),
              ]),
            ),
        ]),
      ),
    );
  }
}

class _DayScreen extends StatelessWidget {
  final DayStats stats;
  final AppSettings settings;
  const _DayScreen({required this.stats, required this.settings});

  Future<void> _export(BuildContext context) async {
    final gpx = TrackLogger.toGpx(stats.day, stats.points);
    final tmp = await getTemporaryDirectory();
    final f = File('${tmp.path}/track_${stats.day}.gpx');
    await f.writeAsString(gpx);
    await Share.shareXFiles([XFile(f.path, mimeType: 'application/gpx+xml')]);
  }

  @override
  Widget build(BuildContext context) {
    final pts = stats.points.map((e) => e.p).toList();
    final layers = activeLayers(settings);
    return Scaffold(
      appBar: AppBar(title: Text('Трек ${stats.day}'), actions: [
        IconButton(icon: const Icon(Icons.ios_share), tooltip: 'Экспорт GPX', onPressed: () => _export(context)),
        IconButton(
          icon: const Icon(Icons.delete_outline),
          tooltip: 'Удалить день',
          onPressed: () async {
            await TrackLogger.deleteDay(stats.day);
            if (context.mounted) Navigator.pop(context);
          },
        ),
      ]),
      body: pts.length < 2
          ? const Center(child: Text('Слишком мало точек'))
          : FlutterMap(
              options: MapOptions(
                initialCameraFit: CameraFit.bounds(bounds: LatLngBounds.fromPoints(pts), padding: const EdgeInsets.all(40)),
              ),
              children: [
                for (final l in layers.base) l.layer,
                PolylineLayer(polylines: [Polyline(points: pts, color: Colors.orangeAccent, strokeWidth: 4)]),
                MarkerLayer(markers: [
                  Marker(point: pts.first, child: const Icon(Icons.play_circle, color: Colors.green, size: 28)),
                  Marker(point: pts.last, child: const Icon(Icons.stop_circle, color: Colors.red, size: 28)),
                ]),
              ],
            ),
    );
  }
}
