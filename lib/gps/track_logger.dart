import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';

import 'position.dart';

class TrackPoint {
  final DateTime t;
  final LatLng p;
  final double speed; // м/с
  final String vehicle;
  TrackPoint(this.t, this.p, this.speed, this.vehicle);

  Map<String, dynamic> toJson() =>
      {'t': t.toIso8601String(), 'la': p.latitude, 'lo': p.longitude, 's': speed, 'v': vehicle};

  factory TrackPoint.fromJson(Map<String, dynamic> j) => TrackPoint(DateTime.parse(j['t'] as String),
      LatLng((j['la'] as num).toDouble(), (j['lo'] as num).toDouble()), (j['s'] as num).toDouble(), j['v'] as String);
}

class DayStats {
  final String day;
  final List<TrackPoint> points;
  double distance = 0; // м
  Duration moving = Duration.zero;
  double maxSpeed = 0; // м/с
  DayStats(this.day, this.points) {
    const d = Distance();
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1], b = points[i];
      final dd = d(a.p, b.p);
      final dt = b.t.difference(a.t);
      if (dt.inSeconds <= 120 && dd > 0) {
        distance += dd;
        if (b.speed > 0.4 || dd / (dt.inMilliseconds / 1000 + 0.001) > 0.4) moving += dt;
      }
      if (b.speed > maxSpeed) maxSpeed = b.speed;
    }
  }
  DateTime? get start => points.isEmpty ? null : points.first.t;
  DateTime? get end => points.isEmpty ? null : points.last.t;
  double get avgSpeed => moving.inSeconds == 0 ? 0 : distance / moving.inSeconds;
  Set<String> get vehicles => points.map((e) => e.vehicle).toSet();
}

/// Фоновая запись треков техники по дням (файлы JSONL).
class TrackLogger {
  TrackLogger._();
  static final instance = TrackLogger._();

  final running = ValueNotifier<bool>(false);
  final todayDistance = ValueNotifier<double>(0);
  StreamSubscription<GpsFix>? _sub;
  TrackPoint? _last;
  String vehicle = '';

  static Future<Directory> dir() async {
    final d = await getApplicationDocumentsDirectory();
    final t = Directory('${d.path}${Platform.pathSeparator}tracks');
    await t.create(recursive: true);
    return t;
  }

  static String dayKey(DateTime t) =>
      '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  Future<void> start(String vehicleName) async {
    if (running.value) return;
    final err = await PositionService.instance.ensurePermission();
    if (err != null) throw Exception(err);
    vehicle = vehicleName;
    _last = null;
    final today = await load(dayKey(DateTime.now()));
    todayDistance.value = DayStats(dayKey(DateTime.now()), today).distance;
    _sub = PositionService.instance.stream(background: true).listen(_onFix, onError: (_) {});
    running.value = true;
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    running.value = false;
  }

  Future<void> _onFix(GpsFix f) async {
    if (f.accuracy > 30) return;
    final now = DateTime.now();
    final p = LatLng(f.lat, f.lon);
    final last = _last;
    if (last != null) {
      final d = const Distance()(last.p, p);
      if (d < 3 && now.difference(last.t).inSeconds < 15) return;
      if (dayKey(last.t) == dayKey(now)) todayDistance.value += d;
    }
    final tp = TrackPoint(now, p, f.speed, vehicle);
    _last = tp;
    final file = File('${(await dir()).path}${Platform.pathSeparator}${dayKey(now)}.jsonl');
    await file.writeAsString('${jsonEncode(tp.toJson())}\n', mode: FileMode.append, flush: false);
  }

  static Future<List<String>> days() async {
    final d = await dir();
    final out = <String>[];
    await for (final e in d.list()) {
      final n = e.path.split(Platform.pathSeparator).last;
      if (n.endsWith('.jsonl')) out.add(n.replaceAll('.jsonl', ''));
    }
    out.sort((a, b) => b.compareTo(a));
    return out;
  }

  static Future<List<TrackPoint>> load(String day) async {
    final f = File('${(await dir()).path}${Platform.pathSeparator}$day.jsonl');
    if (!await f.exists()) return [];
    final out = <TrackPoint>[];
    for (final l in await f.readAsLines()) {
      if (l.trim().isEmpty) continue;
      try {
        out.add(TrackPoint.fromJson(jsonDecode(l) as Map<String, dynamic>));
      } catch (_) {}
    }
    return out;
  }

  static Future<void> deleteDay(String day) async {
    final f = File('${(await dir()).path}${Platform.pathSeparator}$day.jsonl');
    if (await f.exists()) await f.delete();
  }

  static String toGpx(String day, List<TrackPoint> pts) {
    final b = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln('<gpx version="1.1" creator="Field Measure" xmlns="http://www.topografix.com/GPX/1/1">')
      ..writeln('<trk><name>Трек $day</name><trkseg>');
    for (final p in pts) {
      b.writeln('<trkpt lat="${p.p.latitude}" lon="${p.p.longitude}"><time>${p.t.toUtc().toIso8601String()}</time></trkpt>');
    }
    b.writeln('</trkseg></trk></gpx>');
    return b.toString();
  }
}
