import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import '../data/secure.dart';
import '../data/storage.dart';
import 'fort_client.dart';

/// Трек техники, показанный на карте.
class FortTrackView {
  final FortVehicle vehicle;
  final DateTime from, to;
  final List<FortPoint> points;
  final List<FortStop> stops;
  FortTrackView(this.vehicle, this.from, this.to, this.points, this.stops);

  double get distance {
    const d = Distance();
    var sum = 0.0;
    for (var i = 1; i < points.length; i++) {
      sum += d(points[i - 1].p, points[i].p);
    }
    return sum;
  }
}

/// Служба Fort Monitor: положение выбранной техники, геозоны и треки для карты.
class FortService {
  FortService._();
  static final instance = FortService._();

  late AppSettings settings;
  final positions = ValueNotifier<Map<String, FortState>>({});
  final zones = ValueNotifier<List<FortZone>>([]);
  final tracks = ValueNotifier<List<FortTrackView>>([]);
  final status = ValueNotifier<String>('');
  Timer? _timer;
  FortClient? _client;
  String _sig = '';
  bool _busy = false;

  static const passwordKey = 'fort_password';

  bool get active => settings.fortEnabled;

  Future<FortClient> client() async {
    final pass = await Secure.read(passwordKey) ?? '';
    final sig = '${settings.fortUrl}|${settings.fortLogin}|${pass.hashCode}|${settings.fortUtc}';
    if (_client == null || sig != _sig) {
      _client?.close();
      _client = FortClient(url: settings.fortUrl, login: settings.fortLogin, password: pass, utc: settings.fortUtc);
      _sig = sig;
    }
    return _client!;
  }

  /// Запуск/остановка по настройкам (вызывается при старте и после изменения настроек).
  void reconfigure() {
    _timer?.cancel();
    _timer = null;
    if (!settings.fortEnabled) {
      positions.value = {};
      zones.value = [];
      tracks.value = [];
      status.value = '';
      return;
    }
    if (settings.fortShowOnMap && settings.fortVehicles.isNotEmpty) {
      refresh();
      _timer = Timer.periodic(Duration(seconds: settings.fortRefreshSec.clamp(15, 600)), (_) => refresh());
    } else {
      positions.value = {};
    }
    if (settings.fortShowZones && zones.value.isEmpty) loadZones();
    if (!settings.fortShowZones) zones.value = [];
  }

  Future<void> refresh() async {
    if (_busy || !settings.fortEnabled) return;
    _busy = true;
    try {
      final c = await client();
      final out = <String, FortState>{};
      for (final v in settings.fortVehicles) {
        try {
          out[v.id] = await c.state(v.id);
        } on FortError catch (e) {
          if (e.auth) rethrow;
        }
      }
      positions.value = out;
      final now = DateTime.now();
      status.value = 'Обновлено ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    } catch (e) {
      status.value = 'Fort Monitor: $e';
    } finally {
      _busy = false;
    }
  }

  Future<void> loadZones() async {
    try {
      zones.value = await (await client()).zones();
    } catch (e) {
      status.value = 'Геозоны: $e';
    }
  }

  Future<FortTrackView> loadTrack(FortVehicle v, DateTime from, DateTime to) async {
    final c = await client();
    final pts = await c.track(v.id, from, to);
    List<FortStop> st = [];
    try {
      st = await c.stops(v.id, from, to, minimum: Duration(minutes: settings.fortStopMinutes));
    } catch (_) {
      st = stopsFromTrack(pts, Duration(minutes: settings.fortStopMinutes));
    }
    return FortTrackView(v, from, to, pts, st);
  }

  void showTrack(FortTrackView t) {
    tracks.value = [...tracks.value.where((x) => x.vehicle.id != t.vehicle.id), t];
  }

  void clearTracks() => tracks.value = [];
}
