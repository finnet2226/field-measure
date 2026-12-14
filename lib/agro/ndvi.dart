import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:latlong2/latlong.dart';

import '../data/img_cache.dart';
import '../data/storage.dart';
import '../map/tiles.dart' show sharedClient;
import 'agro_store.dart';

/// Спутниковые снимки Sentinel-2 L2A (10 м) через Microsoft Planetary Computer —
/// бесплатно, без регистрации и ключей.
const _stac = 'https://planetarycomputer.microsoft.com/api/stac/v1/search';
const _data = 'https://planetarycomputer.microsoft.com/api/data/v1';
const _coll = 'sentinel-2-l2a';
const ndviExpr = '(B08-B04)/(B08+B04)';

/// Вегетационные индексы.
enum IndexKind { ndvi, ndre, ndmi }

extension IndexKindInfo on IndexKind {
  String get title => switch (this) {
        IndexKind.ndvi => 'NDVI',
        IndexKind.ndre => 'NDRE',
        IndexKind.ndmi => 'NDMI',
      };
  String get hint => switch (this) {
        IndexKind.ndvi => 'густота и развитие посевов',
        IndexKind.ndre => 'обеспеченность азотом и хлорофилл (точнее NDVI на густых посевах)',
        IndexKind.ndmi => 'влага в листьях — засуха и водный стресс',
      };
  String get expr => switch (this) {
        IndexKind.ndvi => ndviExpr,
        IndexKind.ndre => '(B08-B05)/(B08+B05)',
        IndexKind.ndmi => '(B08-B11)/(B08+B11)',
      };
  (double, double) get range => switch (this) {
        IndexKind.ndvi => (0.0, 0.9),
        IndexKind.ndre => (0.0, 0.6),
        IndexKind.ndmi => (-0.3, 0.5),
      };
}

/// Ключ кэша ряда: NDVI хранится под id поля (для прогноза урожая), остальные — с суффиксом.
String seriesKey(FieldRecord f, IndexKind k) => k == IndexKind.ndvi ? f.id : '${f.id}|${k.name}';

class Scene {
  final String id;
  final DateTime date;
  final double cloud; // облачность всей сцены, %
  final List<double> bbox; // [запад, юг, восток, север]
  Scene(this.id, this.date, this.cloud, this.bbox);
}

class NdviError implements Exception {
  final String msg;
  NdviError(this.msg);
  @override
  String toString() => msg;
}

/// Подпись контура: если поле перерисовали, кэш NDVI сбрасывается.
String fieldSig(FieldRecord f) {
  var h = 0;
  for (final p in f.allParts.expand((x) => x.outer)) {
    h = (h * 31 + (p.latitude * 1e5).round() * 7 + (p.longitude * 1e5).round()) & 0x3fffffff;
  }
  return '$h';
}

List<double> fieldBbox(FieldRecord f) {
  final pts = f.allParts.expand((x) => x.outer).toList();
  var w = 180.0, s = 90.0, e = -180.0, n = -90.0;
  for (final p in pts) {
    w = math.min(w, p.longitude);
    e = math.max(e, p.longitude);
    s = math.min(s, p.latitude);
    n = math.max(n, p.latitude);
  }
  return [w, s, e, n];
}

List<List<double>> _ring(List<LatLng> l) {
  final r = [for (final p in l) [p.longitude, p.latitude]];
  if (r.isNotEmpty && (r.first[0] != r.last[0] || r.first[1] != r.last[1])) r.add(r.first);
  return r;
}

Map<String, dynamic> fieldGeometry(FieldRecord f) {
  final polys = [
    for (final part in f.allParts) [_ring(part.outer), for (final h in part.holes) _ring(h)]
  ];
  return polys.length == 1
      ? {'type': 'Polygon', 'coordinates': polys.first}
      : {'type': 'MultiPolygon', 'coordinates': polys};
}

Map<String, dynamic> _feature(FieldRecord f) => {'type': 'Feature', 'properties': {}, 'geometry': fieldGeometry(f)};

Future<dynamic> _postJson(Uri u, Object body) async {
  final r = await sharedClient
      .post(u, headers: {'Content-Type': 'application/json', 'Accept': 'application/json'}, body: jsonEncode(body))
      .timeout(const Duration(seconds: 60));
  if (r.statusCode != 200) {
    throw NdviError('Сервер снимков ответил ${r.statusCode}: ${utf8.decode(r.bodyBytes, allowMalformed: true).split('\n').first}');
  }
  return jsonDecode(utf8.decode(r.bodyBytes));
}

/// Снимки над полем за период: одна (лучшая) сцена на дату.
Future<List<Scene>> searchScenes(FieldRecord f, DateTime from, DateTime to, {int cloudMax = 40}) async {
  final bb = fieldBbox(f);
  final out = <Scene>[];
  String? next;
  Map<String, dynamic> body = {
    'collections': [_coll],
    'bbox': bb,
    'datetime': '${from.toUtc().toIso8601String().split('.').first}Z/${to.toUtc().toIso8601String().split('.').first}Z',
    'query': {
      'eo:cloud_cover': {'lt': cloudMax}
    },
    'sortby': [
      {'field': 'datetime', 'direction': 'desc'}
    ],
    'limit': 100,
  };
  for (var page = 0; page < 4; page++) {
    final j = await _postJson(Uri.parse(next ?? _stac), body) as Map<String, dynamic>;
    for (final ft in (j['features'] as List? ?? []).whereType<Map>()) {
      final p = (ft['properties'] as Map?) ?? {};
      final d = DateTime.tryParse('${p['datetime']}');
      final b = (ft['bbox'] as List?)?.map((e) => (e as num).toDouble()).toList();
      if (d == null || b == null || b.length < 4) continue;
      out.add(Scene('${ft['id']}', d.toLocal(), ((p['eo:cloud_cover'] ?? 0) as num).toDouble(), b));
    }
    final link = (j['links'] as List? ?? []).whereType<Map>().where((l) => l['rel'] == 'next').firstOrNull;
    if (link == null) break;
    next = '${link['href']}';
    final lb = link['body'];
    if (lb is Map) body = lb.cast<String, dynamic>();
  }
  // одна сцена на дату: целиком покрывающая поле и с меньшей облачностью
  bool covers(Scene s) => s.bbox[0] <= bb[0] && s.bbox[1] <= bb[1] && s.bbox[2] >= bb[2] && s.bbox[3] >= bb[3];
  final byDay = <String, Scene>{};
  for (final s in out) {
    final k = '${s.date.year}-${s.date.month}-${s.date.day}';
    final cur = byDay[k];
    if (cur == null ||
        (covers(s) && !covers(cur)) ||
        (covers(s) == covers(cur) && s.cloud < cur.cloud)) {
      byDay[k] = s;
    }
  }
  final res = byDay.values.toList()..sort((a, b) => a.date.compareTo(b.date));
  return res;
}

Map<String, dynamic>? _findStats(dynamic j) {
  if (j is Map) {
    final s = j['statistics'];
    if (s is Map && s.isNotEmpty) {
      final v = s.values.first;
      if (v is Map) return v.cast<String, dynamic>();
    }
    if (j['properties'] is Map) return _findStats(j['properties']);
    if (j['features'] is List && (j['features'] as List).isNotEmpty) return _findStats((j['features'] as List).first);
    // ответ без обёртки: {"b1": {...}}
    if (j.isNotEmpty && j.values.first is Map && (j.values.first as Map).containsKey('mean')) {
      return (j.values.first as Map).cast<String, dynamic>();
    }
  }
  return null;
}

double _n(dynamic v) => v is num ? v.toDouble() : double.nan;

/// Облачность над самим полем по маске SCL (облака, тени, перистые), %.
Future<double> fieldCloud(FieldRecord f, Scene s) async {
  final u = Uri.parse('$_data/item/statistics').replace(queryParameters: {
    'collection': _coll,
    'item': s.id,
    'assets': 'SCL',
    'categorical': 'true',
    'nodata': '0',
    'max_size': '512',
  });
  try {
    final st = _findStats(await _postJson(u, _feature(f)));
    final hist = st?['histogram'];
    if (hist is List && hist.length == 2) {
      final counts = (hist[0] as List).map((e) => (e as num).toDouble()).toList();
      final vals = (hist[1] as List).map((e) => (e as num).round()).toList();
      var cloud = 0.0, total = 0.0;
      for (var i = 0; i < counts.length && i < vals.length; i++) {
        if (vals[i] == 0) continue;
        total += counts[i];
        if (const {3, 8, 9, 10}.contains(vals[i])) cloud += counts[i];
      }
      if (total > 0) return cloud / total * 100;
    }
  } catch (_) {}
  return -1; // неизвестно
}

/// Индекс поля на снимке: среднее, мин/макс и 10/90 перцентили.
Future<NdviPoint> fieldNdvi(FieldRecord f, Scene s, [IndexKind k = IndexKind.ndvi]) async {
  final u = Uri.parse('$_data/item/statistics').replace(queryParameters: {
    'collection': _coll,
    'item': s.id,
    'expression': k.expr,
    'asset_as_band': 'true',
    'nodata': '0',
    'max_size': '1024',
    'p': ['10', '90'],
  });
  final st = _findStats(await _postJson(u, _feature(f)));
  if (st == null) throw NdviError('Нет данных NDVI для снимка ${s.id}');
  final cloud = await fieldCloud(f, s);
  return NdviPoint(
    s.date,
    s.id,
    _n(st['mean']),
    _n(st['min']),
    _n(st['max']),
    _n(st['percentile_10'] ?? st['percentile_2']),
    _n(st['percentile_90'] ?? st['percentile_98']),
    cloud,
  );
}

/// Ряд NDVI за сезон (кэшируется в agro.json). [onProgress] — (готово, всего).
Future<List<NdviPoint>> seasonSeries(FieldRecord f, DateTime from, DateTime to,
    {int cloudMax = 40, void Function(int, int)? onProgress, IndexKind index = IndexKind.ndvi}) async {
  final agro = await AgroStore.load();
  final key = seriesKey(f, index);
  final sig = fieldSig(f);
  if (agro.ndviSig[key] != sig) {
    agro.ndvi[key] = [];
    agro.ndviSig[key] = sig;
  }
  final cached = {for (final p in agro.ndvi[key] ?? <NdviPoint>[]) p.item: p};
  final scenes = await searchScenes(f, from, to, cloudMax: cloudMax);
  final todo = scenes.where((s) => !cached.containsKey(s.id)).toList();
  var done = 0;
  onProgress?.call(0, todo.length);
  for (final s in todo) {
    try {
      final p = await fieldNdvi(f, s, index);
      if (!p.mean.isNaN) cached[s.id] = p;
    } catch (_) {}
    done++;
    onProgress?.call(done, todo.length);
    if (done % 5 == 0) {
      agro.ndvi[key] = cached.values.toList()..sort((a, b) => a.date.compareTo(b.date));
      await AgroStore.save(agro);
    }
  }
  final list = cached.values.where((p) => !p.date.isBefore(from) && !p.date.isAfter(to)).toList()
    ..sort((a, b) => a.date.compareTo(b.date));
  agro.ndvi[key] = cached.values.toList()..sort((a, b) => a.date.compareTo(b.date));
  await AgroStore.save(agro);
  return list;
}

/// Плитки индекса для карты (цвета: красный — слабо, зелёный — сильно).
String ndviTileUrl(String item, [IndexKind k = IndexKind.ndvi]) =>
    '$_data/item/tiles/WebMercatorQuad/{z}/{x}/{y}@1x?collection=$_coll&item=$item'
    '&expression=${Uri.encodeQueryComponent(k.expr)}&asset_as_band=true&nodata=0'
    '&rescale=${k.range.$1},${k.range.$2}&colormap_name=${k == IndexKind.ndmi ? 'rdylbu' : 'rdylgn'}';

/// Плитки в естественных цветах.
String rgbTileUrl(String item) =>
    '$_data/item/tiles/WebMercatorQuad/{z}/{x}/{y}@1x?collection=$_coll&item=$item'
    '&assets=B04&assets=B03&assets=B02&nodata=0'
    '&color_formula=${Uri.encodeQueryComponent('Gamma RGB 3.2 Saturation 0.8 Sigmoidal RGB 25 0.35')}';

/// Растр NDVI в границах поля (для зон продуктивности).
class NdviRaster {
  final int w, h;
  final Float32List v; // NaN — вне поля / нет данных
  final double west, south, east, north;
  NdviRaster(this.w, this.h, this.v, this.west, this.south, this.east, this.north);

  double at(int x, int y) => v[y * w + x];
  LatLng cellCorner(int x, int y) =>
      LatLng(north - (north - south) * y / h, west + (east - west) * x / w);
}

Future<NdviRaster> fieldRaster(FieldRecord f, Scene s) async {
  final bb = fieldBbox(f);
  final u = Uri.parse('$_data/item/feature.png').replace(queryParameters: {
    'collection': _coll,
    'item': s.id,
    'expression': ndviExpr,
    'asset_as_band': 'true',
    'nodata': '0',
    'rescale': '0,1',
    'max_size': '400',
  });
  final png = await ImgCache.get('pc-ndvi|${f.id}|${f.updated.millisecondsSinceEpoch}|${s.id}', () async {
    final r = await sharedClient
        .post(u, headers: {'Content-Type': 'application/json', 'Accept': 'image/png'}, body: jsonEncode(_feature(f)))
        .timeout(const Duration(seconds: 90));
    if (r.statusCode != 200) throw NdviError('Растр NDVI: сервер ответил ${r.statusCode}');
    return r.bodyBytes;
  });
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final img = frame.image;
  final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (bd == null) throw NdviError('Не удалось прочитать растр NDVI');
  final w = img.width, h = img.height;
  final v = Float32List(w * h);
  for (var i = 0; i < w * h; i++) {
    final g = bd.getUint8(i * 4);
    final a = bd.getUint8(i * 4 + 3);
    v[i] = a < 128 ? double.nan : g / 255.0;
  }
  img.dispose();
  // пиксели вне контура поля тоже отбрасываем
  final ras = NdviRaster(w, h, v, bb[0], bb[1], bb[2], bb[3]);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (ras.at(x, y).isNaN) continue;
      final c = LatLng(bb[3] - (bb[3] - bb[1]) * (y + .5) / h, bb[0] + (bb[2] - bb[0]) * (x + .5) / w);
      if (!f.allParts.any((p) => _inside(c, p.outer, p.holes))) v[y * w + x] = double.nan;
    }
  }
  return ras;
}

bool _pip(LatLng p, List<LatLng> poly) {
  var c = false;
  for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    final a = poly[i], b = poly[j];
    if ((a.latitude > p.latitude) != (b.latitude > p.latitude) &&
        p.longitude < (b.longitude - a.longitude) * (p.latitude - a.latitude) / (b.latitude - a.latitude) + a.longitude) {
      c = !c;
    }
  }
  return c;
}

bool _inside(LatLng p, List<LatLng> outer, List<List<LatLng>> holes) =>
    _pip(p, outer) && !holes.any((h) => _pip(p, h));

/// Оценка состояния посевов по NDVI.
String ndviMeaning(double v) {
  if (v.isNaN) return '—';
  if (v < 0.15) return 'голая почва / нет всходов';
  if (v < 0.3) return 'всходы, слабая вегетация';
  if (v < 0.5) return 'умеренная вегетация';
  if (v < 0.7) return 'хорошая вегетация';
  return 'очень густой посев';
}

/// Многолетняя картина поля: средний относительный NDVI за несколько лет.
class MultiYear {
  final NdviRaster avg; // значения относительно среднего по полю (≈1.0)
  final Float32List std; // разброс между годами
  final List<(int, DateTime, double)> used; // год, дата снимка, средний NDVI
  final double unstablePct; // доля участков, которые из года в год ведут себя по-разному
  MultiYear(this.avg, this.std, this.used, this.unstablePct);
}

/// Лучший летний снимок года: наибольший средний NDVI среди малооблачных.
Future<(Scene, double)?> _bestSummer(FieldRecord f, int year, int cloudMax) async {
  final scenes = await searchScenes(f, DateTime(year, 6, 10), DateTime(year, 8, 10), cloudMax: cloudMax);
  if (scenes.isEmpty) return null;
  scenes.sort((a, b) => a.cloud.compareTo(b.cloud));
  (Scene, double)? best;
  for (final s in scenes.take(4)) {
    try {
      final p = await fieldNdvi(f, s);
      if (p.mean.isNaN || (p.cloud >= 0 && p.cloud > 15)) continue;
      if (best == null || p.mean > best.$2) best = (s, p.mean);
    } catch (_) {}
  }
  return best;
}

Future<MultiYear> multiYearRaster(FieldRecord f, List<int> years,
    {int cloudMax = 30, void Function(String)? onStatus}) async {
  final rasters = <(NdviRaster, int, DateTime, double)>[];
  for (final y in years) {
    onStatus?.call('$y: поиск летнего снимка…');
    final b = await _bestSummer(f, y, cloudMax);
    if (b == null) continue;
    onStatus?.call('$y: загрузка растра…');
    try {
      final r = await fieldRaster(f, b.$1);
      rasters.add((r, y, b.$1.date, b.$2));
    } catch (_) {}
  }
  if (rasters.length < 2) throw NdviError('Нашлось меньше двух безоблачных летних снимков — уменьшите число лет или поднимите порог облачности');
  final base = rasters.first.$1;
  final w = base.w, h = base.h;
  final sum = Float32List(w * h), sum2 = Float32List(w * h);
  final cnt = Int32List(w * h);
  for (final (r, _, _, _) in rasters) {
    var m = 0.0, n = 0;
    for (final v in r.v) {
      if (!v.isNaN) {
        m += v;
        n++;
      }
    }
    if (n == 0) continue;
    m /= n;
    for (var y = 0; y < h; y++) {
      final sy = (y * r.h / h).floor().clamp(0, r.h - 1);
      for (var x = 0; x < w; x++) {
        final sx = (x * r.w / w).floor().clamp(0, r.w - 1);
        final v = r.at(sx, sy);
        if (v.isNaN || m <= 0) continue;
        final rel = v / m;
        sum[y * w + x] += rel;
        sum2[y * w + x] += rel * rel;
        cnt[y * w + x]++;
      }
    }
  }
  final avg = Float32List(w * h), std = Float32List(w * h);
  var valid = 0, unstable = 0;
  for (var i = 0; i < w * h; i++) {
    if (base.v[i].isNaN || cnt[i] < 2) {
      avg[i] = double.nan;
      std[i] = double.nan;
      continue;
    }
    final mean = sum[i] / cnt[i];
    final varc = (sum2[i] / cnt[i] - mean * mean).clamp(0.0, 10.0);
    avg[i] = mean;
    std[i] = math.sqrt(varc);
    valid++;
    if (std[i] > 0.15) unstable++;
  }
  return MultiYear(
    NdviRaster(w, h, avg, base.west, base.south, base.east, base.north),
    std,
    [for (final r in rasters) (r.$2, r.$3, r.$4)],
    valid == 0 ? 0 : unstable / valid * 100,
  );
}


// ---------------- общие функции Planetary Computer для других спутников ----------------

/// Поиск сцен любой коллекции над полем.
Future<List<Scene>> searchCollection(FieldRecord f, String collection, DateTime from, DateTime to,
    {Map<String, dynamic>? query, int maxPages = 4}) async {
  final bb = fieldBbox(f);
  final out = <Scene>[];
  String? next;
  Map<String, dynamic> body = {
    'collections': [collection],
    'bbox': bb,
    'datetime': '${from.toUtc().toIso8601String().split('.').first}Z/${to.toUtc().toIso8601String().split('.').first}Z',
    if (query != null) 'query': query,
    'sortby': [
      {'field': 'datetime', 'direction': 'asc'}
    ],
    'limit': 200,
  };
  for (var page = 0; page < maxPages; page++) {
    final j = await _postJson(Uri.parse(next ?? _stac), body) as Map<String, dynamic>;
    for (final ft in (j['features'] as List? ?? []).whereType<Map>()) {
      final p = (ft['properties'] as Map?) ?? {};
      final d = DateTime.tryParse('${p['datetime']}');
      final b = (ft['bbox'] as List?)?.map((e) => (e as num).toDouble()).toList();
      if (d == null || b == null || b.length < 4) continue;
      out.add(Scene('${ft['id']}', d.toLocal(), ((p['eo:cloud_cover'] ?? 0) as num).toDouble(), b));
    }
    final link = (j['links'] as List? ?? []).whereType<Map>().where((l) => l['rel'] == 'next').firstOrNull;
    if (link == null) break;
    next = '${link['href']}';
    final lb = link['body'];
    if (lb is Map) body = lb.cast<String, dynamic>();
  }
  return out;
}

/// Статистика выражения по полю для сцены любой коллекции. Возвращает все полосы ответа.
Future<List<Map<String, dynamic>>> fieldStats(FieldRecord f, String collection, String item, String expression,
    {String? nodata}) async {
  final u = Uri.parse('$_data/item/statistics').replace(queryParameters: {
    'collection': collection,
    'item': item,
    'expression': expression,
    'asset_as_band': 'true',
    if (nodata != null) 'nodata': nodata,
    'max_size': '1024',
  });
  final j = await _postJson(u, _feature(f));
  final out = <Map<String, dynamic>>[];
  void walk(dynamic x) {
    if (x is Map) {
      final st = x['statistics'];
      if (st is Map) {
        for (final v in st.values) {
          if (v is Map) out.add(v.cast<String, dynamic>());
        }
        return;
      }
      if (x['properties'] is Map) return walk(x['properties']);
      if (x['features'] is List && (x['features'] as List).isNotEmpty) return walk((x['features'] as List).first);
      if (x.isNotEmpty && x.values.first is Map && (x.values.first as Map).containsKey('mean')) {
        for (final v in x.values) {
          if (v is Map) out.add(v.cast<String, dynamic>());
        }
      }
    }
  }

  walk(j);
  return out;
}

/// Плитки любой коллекции с выражением.
String exprTileUrl(String collection, String item, String expression, double lo, double hi, String colormap,
        {String? nodata}) =>
    '$_data/item/tiles/WebMercatorQuad/{z}/{x}/{y}@1x?collection=$collection&item=$item'
    '&expression=${Uri.encodeQueryComponent(expression)}&asset_as_band=true'
    '${nodata == null ? '' : '&nodata=$nodata'}&rescale=$lo,$hi&colormap_name=$colormap';

double statNum(Map<String, dynamic> m, String k) => m[k] is num ? (m[k] as num).toDouble() : double.nan;
