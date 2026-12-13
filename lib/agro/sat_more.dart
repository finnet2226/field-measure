import 'dart:math' as math;

import '../data/storage.dart';
import 'agro_store.dart';
import 'ndvi.dart';

/// Тепловые снимки Landsat 8/9 (температура поверхности) и снежный покров MODIS — через
/// Microsoft Planetary Computer, без ключа. Ряды кэшируются в agro.json (структура NdviPoint:
/// mean — значение, cloud — доля облаков/непригодных пикселей).

const landsatColl = 'landsat-c2-l2';
const lstExpr = 'lwir11*0.00341802+149.0-273.15';
const _lstCloud = '((qa_pixel>>3)&1)|((qa_pixel>>4)&1)';

const modisColl = 'modis-10A1-061';
const snowExpr = '(NDSI_Snow_Cover<=100)*NDSI_Snow_Cover';
const _snowValid = '(NDSI_Snow_Cover<=100)*1';

Future<List<NdviPoint>> _cached(String key, String sig) async {
  final d = await AgroStore.load();
  if (d.ndviSig[key] != sig) return [];
  return [...?d.ndvi[key]];
}

Future<void> _store(String key, String sig, List<NdviPoint> pts) async {
  final d = await AgroStore.load();
  d.ndviSig[key] = sig;
  d.ndvi[key] = [...pts]..sort((a, b) => a.date.compareTo(b.date));
  await AgroStore.save(d);
}

/// Температура поверхности поля по снимкам Landsat 8/9 (°C). Облачные сцены (>20% поля) отбрасываются.
Future<List<NdviPoint>> landsatSeries(FieldRecord f, DateTime from, DateTime to,
    {void Function(int, int)? onProgress, int maxScenes = 30}) async {
  final key = '${f.id}|lst';
  final sig = fieldSig(f);
  final cache = {for (final p in await _cached(key, sig)) p.item: p};
  List<Scene> scenes;
  try {
    scenes = await searchCollection(f, landsatColl, from, to, query: {
      'eo:cloud_cover': {'lt': 50},
      'platform': {
        'in': ['landsat-8', 'landsat-9']
      },
    });
  } catch (_) {
    scenes = await searchCollection(f, landsatColl, from, to);
  }
  scenes = scenes.where((s) => s.id.startsWith('LC08') || s.id.startsWith('LC09')).toList();
  if (scenes.length > maxScenes) scenes = scenes.sublist(scenes.length - maxScenes);
  final todo = scenes.where((s) => !cache.containsKey(s.id)).toList();
  var n = 0;
  onProgress?.call(0, todo.length);
  for (final s in todo) {
    try {
      final st = await fieldStats(f, landsatColl, s.id, '$lstExpr;$_lstCloud', nodata: '0');
      if (st.length >= 2) {
        final t = st[0], c = st[1];
        final cloud = statNum(c, 'mean') * 100;
        final med = statNum(t, 'median').isNaN ? statNum(t, 'mean') : statNum(t, 'median');
        cache[s.id] = NdviPoint(s.date, s.id, med, statNum(t, 'min'), statNum(t, 'max'),
            statNum(t, 'percentile_2'), statNum(t, 'percentile_98'), cloud.isNaN ? -1 : cloud);
      }
    } catch (_) {}
    onProgress?.call(++n, todo.length);
  }
  final all = cache.values.toList();
  await _store(key, sig, all);
  return all.where((p) => !p.date.isBefore(from) && !p.date.isAfter(to) && p.cloud < 20 && !p.mean.isNaN).toList()
    ..sort((a, b) => a.date.compareTo(b.date));
}

/// Снежный покров поля (MODIS, 500 м) за зиму: доля снега 0–100%, шаг [stepDays] дней.
Future<List<NdviPoint>> snowSeries(FieldRecord f, DateTime from, DateTime to,
    {void Function(int, int)? onProgress, int stepDays = 4}) async {
  final key = '${f.id}|snow';
  final sig = fieldSig(f);
  final cache = {for (final p in await _cached(key, sig)) p.item: p};
  final scenes = await searchCollection(f, modisColl, from, to, maxPages: 5);
  // одна сцена на день (Terra, MOD10A1, предпочтительнее), затем прореживание
  final byDay = <String, Scene>{};
  for (final s in scenes) {
    final k = '${s.date.year}-${s.date.month}-${s.date.day}';
    final cur = byDay[k];
    if (cur == null || (s.id.startsWith('MOD') && !cur.id.startsWith('MOD'))) byDay[k] = s;
  }
  final days = byDay.values.toList()..sort((a, b) => a.date.compareTo(b.date));
  final pick = <Scene>[];
  DateTime? last;
  for (final s in days) {
    if (last == null || s.date.difference(last).inDays >= stepDays) {
      pick.add(s);
      last = s.date;
    }
  }
  final todo = pick.where((s) => !cache.containsKey(s.id)).toList();
  var n = 0;
  onProgress?.call(0, todo.length);
  for (final s in todo) {
    try {
      final st = await fieldStats(f, modisColl, s.id, '$snowExpr;$_snowValid');
      if (st.length >= 2) {
        final valid = statNum(st[1], 'mean');
        final snowAll = statNum(st[0], 'mean');
        final snow = valid > 0.05 ? (snowAll / valid).clamp(0.0, 100.0) : double.nan;
        cache[s.id] = NdviPoint(s.date, s.id, snow, 0, 100, 0, 100, valid.isNaN ? -1 : (1 - valid) * 100);
      }
    } catch (_) {}
    onProgress?.call(++n, todo.length);
  }
  final all = cache.values.toList();
  await _store(key, sig, all);
  return all
      .where((p) => !p.date.isBefore(from) && !p.date.isAfter(to) && p.cloud < 70 && !p.mean.isNaN)
      .toList()
    ..sort((a, b) => a.date.compareTo(b.date));
}

class SnowSummary {
  final DateTime? firstSnow; // устойчивое появление снега
  final DateTime? meltDate; // сход снега весной
  final int snowDays; // дней со снегом > 50%
  SnowSummary(this.firstSnow, this.meltDate, this.snowDays);
}

SnowSummary summarizeSnow(List<NdviPoint> s) {
  if (s.isEmpty) return SnowSummary(null, null, 0);
  DateTime? first, melt;
  var days = 0;
  for (var i = 0; i < s.length; i++) {
    final snowy = s[i].mean >= 50;
    if (snowy && first == null) first = s[i].date;
    if (snowy) melt = null;
    if (!snowy && first != null && melt == null && i > 0 && s[i - 1].mean >= 50) melt = s[i].date;
    if (snowy && i + 1 < s.length) days += s[i + 1].date.difference(s[i].date).inDays;
  }
  return SnowSummary(first, melt, days);
}

/// Подсказка по температуре поверхности поля.
String lstHint(double t, int month) {
  if (t.isNaN) return '';
  if (month >= 5 && month <= 8) {
    if (t >= 45) return 'очень горячая поверхность — голая почва или сильный стресс посевов';
    if (t >= 38) return 'перегрев — посевы испытывают водный стресс';
    if (t >= 30) return 'тепло — норма для степи в ясный день';
    return 'прохладно — посевы хорошо испаряют влагу';
  }
  return '';
}

double maxOf(Iterable<double> v) => v.isEmpty ? double.nan : v.reduce(math.max);
