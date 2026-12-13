import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../data/secure.dart';
import '../data/storage.dart';
import '../geo/poly.dart';
import '../gps/position.dart';
import '../map/tiles.dart' show sharedClient;
import 'agro_store.dart';

/// Активные пожары NASA FIRMS (спутники VIIRS и MODIS, обновление несколько раз в сутки).
/// Нужен бесплатный ключ MAP_KEY: https://firms.modaps.eosdis.nasa.gov/api/map_key/
const firmsKeyName = 'firms_key';
const firmsKeyUrl = 'https://firms.modaps.eosdis.nasa.gov/api/map_key/';

class FireSpot {
  final LatLng p;
  final DateTime time; // UTC → локальное
  final String source;
  final double frp; // мощность, МВт
  final String confidence;
  String? field; // ближайшее поле
  double distKm = double.infinity;
  FireSpot(this.p, this.time, this.source, this.frp, this.confidence);

  String get key => '${p.latitude.toStringAsFixed(3)},${p.longitude.toStringAsFixed(3)},${time.toIso8601String().substring(0, 13)}';
}

class FireError implements Exception {
  final String msg;
  FireError(this.msg);
  @override
  String toString() => msg;
}

List<FireSpot> _parseCsv(String csv, String source) {
  final lines = csv.split('\n').where((l) => l.trim().isNotEmpty).toList();
  if (lines.isEmpty) return [];
  final head = lines.first.split(',').map((e) => e.trim()).toList();
  if (!head.contains('latitude')) {
    throw FireError('FIRMS: ${lines.first.length > 120 ? lines.first.substring(0, 120) : lines.first}');
  }
  int col(String n) => head.indexOf(n);
  final iLat = col('latitude'), iLon = col('longitude'), iD = col('acq_date'), iT = col('acq_time');
  final iF = col('frp'), iC = col('confidence');
  final out = <FireSpot>[];
  for (final l in lines.skip(1)) {
    final c = l.split(',');
    if (c.length < head.length) continue;
    final lat = double.tryParse(c[iLat]), lon = double.tryParse(c[iLon]);
    if (lat == null || lon == null) continue;
    final t = c[iT].padLeft(4, '0');
    final dt = DateTime.tryParse('${c[iD]}T${t.substring(0, 2)}:${t.substring(2, 4)}:00Z');
    if (dt == null) continue;
    out.add(FireSpot(LatLng(lat, lon), dt.toLocal(), source, iF >= 0 ? double.tryParse(c[iF]) ?? 0 : 0,
        iC >= 0 ? c[iC] : ''));
  }
  return out;
}

/// Пожары в прямоугольнике [w,s,e,n] за [days] (1–10) суток по нескольким спутникам.
Future<List<FireSpot>> fetchFires(List<double> bbox, int days) async {
  final key = await Secure.read(firmsKeyName) ?? '';
  if (key.isEmpty) throw FireError('Нужен ключ NASA FIRMS: Настройки → Спутники');
  final area = bbox.map((v) => v.toStringAsFixed(4)).join(',');
  final out = <FireSpot>[];
  Object? lastErr;
  var failed = 0;
  const sources = ['VIIRS_NOAA20_NRT', 'VIIRS_SNPP_NRT', 'VIIRS_NOAA21_NRT', 'MODIS_NRT'];
  for (final src in sources) {
    try {
      final r = await sharedClient
          .get(Uri.parse('https://firms.modaps.eosdis.nasa.gov/api/area/csv/$key/$src/$area/${days.clamp(1, 10)}'))
          .timeout(const Duration(seconds: 40));
      if (r.statusCode != 200) throw FireError('FIRMS ответил ${r.statusCode}');
      out.addAll(_parseCsv(r.body, src.split('_').take(2).join(' ')));
    } catch (e) {
      lastErr = e;
      failed++;
    }
  }
  // все источники не ответили (нет сети, неверный ключ) — это ошибка, а не «пожаров нет»
  if (failed == sources.length && lastErr != null) {
    throw lastErr is FireError ? lastErr : FireError('Нет связи с NASA FIRMS: $lastErr');
  }
  out.sort((a, b) => b.time.compareTo(a.time));
  return out;
}

/// Расстояние от очагов до полей (км), с привязкой к ближайшему полю.
void attachFields(List<FireSpot> spots, List<FieldRecord> fields) {
  const d = Distance();
  for (final s in spots) {
    for (final f in fields) {
      final c = f.center;
      // грубый отсев: дальше 60 км от центра поля — не считаем
      if (d(s.p, c) > 60000) continue;
      double km;
      if (f.allParts.any((x) => pointInField(s.p, x.outer, x.holes))) {
        km = 0;
      } else {
        km = f.allParts.map((x) => distanceToBoundary(s.p, x.outer).$1).reduce(math.min) / 1000;
      }
      if (km < s.distKm) {
        s.distKm = km;
        s.field = f.name;
      }
    }
  }
}

/// Прямоугольник вокруг всех полей с запасом [km].
List<double>? fieldsBbox(List<FieldRecord> fields, double km) {
  final pts = [for (final f in fields) for (final p in f.allParts) ...p.outer];
  if (pts.isEmpty) return null;
  final lat0 = pts.first.latitude;
  final dLat = km / 111.32, dLon = km / (111.32 * math.cos(lat0 * math.pi / 180));
  return [
    pts.map((p) => p.longitude).reduce(math.min) - dLon,
    pts.map((p) => p.latitude).reduce(math.min) - dLat,
    pts.map((p) => p.longitude).reduce(math.max) + dLon,
    pts.map((p) => p.latitude).reduce(math.max) + dLat,
  ];
}

/// Фоновая проверка: уведомить о новых очагах ближе [AppSettings.fireRadiusKm] к полям.
Future<int> checkFires(AppSettings s, List<FieldRecord> fields) async {
  if (!s.fireAlerts || fields.isEmpty) return 0;
  if ((await Secure.read(firmsKeyName) ?? '').isEmpty) return 0;
  final bb = fieldsBbox(fields, s.fireRadiusKm);
  if (bb == null) return 0;
  final spots = await fetchFires(bb, 1);
  attachFields(spots, fields);
  final near = spots.where((x) => x.distKm <= s.fireRadiusKm).toList();
  final d = await AgroStore.load();
  var n = 0;
  for (final x in near) {
    final k = 'fire:${x.key}';
    if (d.seenAlerts.contains(k)) continue;
    d.seenAlerts.add(k);
    n++;
    NativeBridge.notify(
      x.distKm == 0 ? '🔥 Пожар на поле «${x.field}»' : '🔥 Пожар в ${x.distKm.toStringAsFixed(1)} км от поля «${x.field}»',
      'Обнаружен спутником ${x.source} в ${x.time.hour.toString().padLeft(2, '0')}:${x.time.minute.toString().padLeft(2, '0')}'
          ', мощность ${x.frp.toStringAsFixed(0)} МВт',
      id: k.hashCode & 0x7fffffff,
    );
  }
  if (d.seenAlerts.length > 500) d.seenAlerts = d.seenAlerts.sublist(d.seenAlerts.length - 500);
  if (n > 0) await AgroStore.save(d);
  return n;
}
