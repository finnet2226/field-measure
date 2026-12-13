import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import '../data/secure.dart';
import '../data/storage.dart';
import '../geo/poly.dart';
import '../gps/position.dart';
import 'fort_client.dart';

/// Событие по технике (выезд с поля, долгая стоянка).
class FortEvent {
  final DateTime time;
  final String vehicle;
  final String text;
  FortEvent(this.time, this.vehicle, this.text);
}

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
  final events = ValueNotifier<List<FortEvent>>([]);
  List<FieldRecord>? _fields;
  DateTime _fieldsAt = DateTime(2000);
  final _lastField = <String, String?>{};
  final _stillSince = <String, DateTime>{};
  final _stopNotified = <String>{};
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
    if ((settings.fortShowOnMap || settings.fortAlerts) && settings.fortVehicles.isNotEmpty) {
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
      if (settings.fortAlerts) {
        try {
          await _checkAlerts(out);
        } catch (_) {}
      }
      final now = DateTime.now();
      status.value = 'Обновлено ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    } catch (e) {
      status.value = 'Fort Monitor: $e';
    } finally {
      _busy = false;
    }
  }

  /// Поля текущего сезона для проверки «на каком поле техника».
  Future<List<FieldRecord>> _seasonFields() async {
    if (_fields == null || DateTime.now().difference(_fieldsAt).inMinutes >= 5) {
      _fields = (await FieldStore.load())
          .where((f) => f.type == MeasureType.area && !f.isStrip && !f.archived && f.season == settings.currentSeason)
          .toList();
      _fieldsAt = DateTime.now();
    }
    return _fields!;
  }

  /// Сбросить кэш полей (после правки замеров).
  void fieldsChanged() => _fields = null;

  void _event(FortVehicle v, String text) {
    final e = FortEvent(DateTime.now(), v.name, text);
    events.value = [e, ...events.value].take(100).toList();
    NativeBridge.notify(v.name, text, id: v.id.hashCode & 0x7fffffff);
  }

  Future<void> _checkAlerts(Map<String, FortState> st) async {
    final fields = await _seasonFields();
    String name(String? id) => fields.where((f) => f.id == id).map((f) => f.name).firstOrNull ?? 'поле';
    final now = DateTime.now();
    for (final v in settings.fortVehicles) {
      final s = st[v.id];
      final p = s?.p;
      if (s == null || p == null) continue;
      // данные устарели больше чем на 30 минут — не судим
      if (s.time != null && now.difference(s.time!).inMinutes > 30) continue;
      final f = fields.where((x) => x.allParts.any((part) => pointInField(p, part.outer, part.holes))).firstOrNull;
      final known = _lastField.containsKey(v.id);
      final prev = _lastField[v.id];
      _lastField[v.id] = f?.id;
      if (settings.fortAlertLeave && known && prev != f?.id) {
        if (prev != null && f == null) {
          _event(v, 'Выехал с поля «${name(prev)}»');
        } else if (prev != null && f != null) {
          _event(v, 'Переехал с поля «${name(prev)}» на «${f.name}»');
        } else if (prev == null && f != null) {
          _event(v, 'Заехал на поле «${f.name}»');
        }
      }
      if (settings.fortAlertStopMin > 0) {
        if ((s.speed ?? 0) <= 1) {
          final since = _stillSince.putIfAbsent(v.id, () => now);
          final mins = now.difference(since).inMinutes;
          if (mins >= settings.fortAlertStopMin && _stopNotified.add(v.id)) {
            _event(v, 'Стоит $mins мин${f == null ? '' : ' на поле «${f.name}»'}');
          }
        } else {
          _stillSince.remove(v.id);
          _stopNotified.remove(v.id);
        }
      }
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
