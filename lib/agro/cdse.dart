import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../data/img_cache.dart';
import '../data/secure.dart';
import '../data/storage.dart';
import '../map/tiles.dart' show sharedClient;
import 'agro_store.dart';
import 'ndvi.dart';

/// Copernicus Data Space Ecosystem (Sentinel Hub): индексы Sentinel-2 и радар Sentinel-1.
/// Нужна бесплатная регистрация и OAuth-клиент (client id + secret) — тот же, что в «Автовесах».
class Cdse {
  static const secretKey = 'cdse_secret';
  static const _tokenUrl = 'https://identity.dataspace.copernicus.eu/auth/realms/CDSE/protocol/openid-connect/token';
  static const _statsUrl = 'https://sh.dataspace.copernicus.eu/statistics/v1';
  static const _processUrl = 'https://sh.dataspace.copernicus.eu/api/v1/process';

  static String? _token;
  static DateTime _until = DateTime(2000);

  static Future<bool> configured(AppSettings s) async =>
      s.cdseClientId.isNotEmpty && (await Secure.read(secretKey) ?? '').isNotEmpty;

  static Future<String> token(AppSettings s) async {
    if (_token != null && DateTime.now().isBefore(_until)) return _token!;
    final secret = await Secure.read(secretKey) ?? '';
    if (s.cdseClientId.isEmpty || secret.isEmpty) {
      throw NdviError('Укажите ключ Copernicus: Настройки → Спутники');
    }
    final r = await sharedClient.post(Uri.parse(_tokenUrl), body: {
      'grant_type': 'client_credentials',
      'client_id': s.cdseClientId,
      'client_secret': secret,
    }).timeout(const Duration(seconds: 30));
    if (r.statusCode != 200) throw NdviError('Ключ Copernicus не принят (код ${r.statusCode}) — проверьте client id и secret');
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    _token = '${j['access_token']}';
    _until = DateTime.now().add(Duration(seconds: ((j['expires_in'] ?? 600) as num).toInt() - 60));
    return _token!;
  }

  static void reset() => _token = null;

  static Future<dynamic> _post(AppSettings s, String url, Object body, {bool binary = false}) async {
    final t = await token(s);
    final r = await sharedClient
        .post(Uri.parse(url),
            headers: {
              'Authorization': 'Bearer $t',
              'Content-Type': 'application/json',
              'Accept': binary ? 'image/png' : 'application/json',
            },
            body: jsonEncode(body))
        .timeout(const Duration(seconds: 90));
    if (r.statusCode != 200) {
      throw NdviError('Copernicus ответил ${r.statusCode}: ${utf8.decode(r.bodyBytes, allowMalformed: true).split('\n').first}');
    }
    return binary ? r.bodyBytes : jsonDecode(utf8.decode(r.bodyBytes));
  }

  static Map<String, dynamic> _bounds(FieldRecord f) => {
        'geometry': fieldGeometry(f),
        'properties': {'crs': 'http://www.opengis.net/def/crs/EPSG/0/4326'},
      };

  static String _ts(DateTime d, {bool end = false}) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}T${end ? '23:59:59' : '00:00:00'}Z';

  static String _indexJs(IndexKind k) => switch (k) {
        IndexKind.ndvi => '(s.B08 - s.B04) / (s.B08 + s.B04 + 1e-6)',
        IndexKind.ndre => '(s.B08 - s.B05) / (s.B08 + s.B05 + 1e-6)',
        IndexKind.ndmi => '(s.B08 - s.B11) / (s.B08 + s.B11 + 1e-6)',
      };

  // ---------------- Sentinel-2 ----------------

  /// Ряд индекса по дням (облака, тени и снег исключаются маской SCL).
  static Future<List<NdviPoint>> s2Series(AppSettings s, FieldRecord f, DateTime from, DateTime to, IndexKind k) async {
    final es = '''//VERSION=3
function setup() {
  return {input: [{bands: ["B04", "B05", "B08", "B11", "SCL", "dataMask"]}],
          output: [{id: "data", bands: 1}, {id: "dataMask", bands: 1}]};
}
function evaluatePixel(s) {
  var v = ${_indexJs(k)};
  var bad = [0, 1, 3, 8, 9, 10, 11].indexOf(s.SCL) >= 0;
  return {data: [v], dataMask: [bad ? 0 : s.dataMask]};
}''';
    final j = await _post(s, _statsUrl, {
      'input': {
        'bounds': _bounds(f),
        'data': [
          {
            'type': 'sentinel-2-l2a',
            'dataFilter': {'mosaickingOrder': 'leastCC', 'maxCloudCoverage': s.ndviCloudMax}
          }
        ],
      },
      'aggregation': {
        'timeRange': {'from': _ts(from), 'to': _ts(to, end: true)},
        'aggregationInterval': {'of': 'P1D'},
        'evalscript': es,
        'resx': 0.0001,
        'resy': 0.0001,
      },
      'calculations': {
        'default': {
          'statistics': {
            'default': {
              'percentiles': {
                'k': [10, 90]
              }
            }
          }
        }
      },
    }) as Map<String, dynamic>;
    final raw = <(DateTime, Map<String, dynamic>)>[];
    for (final it in (j['data'] as List? ?? []).whereType<Map>()) {
      final st = (((it['outputs'] as Map?)?['data'] as Map?)?['bands'] as Map?)?['B0'] as Map?;
      final stats = st?['stats'] as Map?;
      final d = DateTime.tryParse('${(it['interval'] as Map?)?['from']}');
      if (stats == null || d == null) continue;
      raw.add((d.toLocal(), stats.cast<String, dynamic>()));
    }
    // доля чистых пикселей относительно лучшего дня = 100%
    double clear(Map<String, dynamic> m) {
      final c = _num(m['sampleCount'] ?? 0) - _num(m['noDataCount'] ?? 0);
      return c.isNaN ? 0 : c;
    }
    final best = raw.isEmpty ? 1.0 : raw.map((e) => clear(e.$2)).reduce(math.max);
    final out = <NdviPoint>[];
    for (final (d, m) in raw) {
      final mean = _num(m['mean']);
      if (mean.isNaN || clear(m) <= 0) continue;
      final pc = (m['percentiles'] as Map?) ?? {};
      double pv(String k) {
        for (final e in pc.entries) {
          if (double.tryParse('${e.key}') == double.parse(k)) return (e.value as num).toDouble();
        }
        return double.nan;
      }

      out.add(NdviPoint(
        d,
        'cdse:${d.toIso8601String().substring(0, 10)}',
        mean,
        _num(m['min']),
        _num(m['max']),
        pv('10'),
        pv('90'),
        best <= 0 ? -1 : (1 - clear(m) / best) * 100,
      ));
    }
    return out;
  }

  /// Ряд за сезон с сохранением в кэш (как для Planetary Computer).
  static Future<List<NdviPoint>> s2SeasonCached(AppSettings s, FieldRecord f, DateTime from, DateTime to, IndexKind k) async {
    final list = await s2Series(s, f, from, to, k);
    final agro = await AgroStore.load();
    final key = seriesKey(f, k);
    final sig = fieldSig(f);
    if (agro.ndviSig[key] != sig) {
      agro.ndvi[key] = [];
      agro.ndviSig[key] = sig;
    }
    final m = {for (final p in agro.ndvi[key] ?? <NdviPoint>[]) p.item: p};
    for (final p in list) {
      m[p.item] = p;
    }
    agro.ndvi[key] = m.values.toList()..sort((a, b) => a.date.compareTo(b.date));
    await AgroStore.save(agro);
    return list;
  }

  static (int, int) _size(FieldRecord f, int maxPx) {
    final bb = fieldBbox(f);
    final lat = (bb[1] + bb[3]) / 2 * math.pi / 180;
    final wm = (bb[2] - bb[0]) * 111320 * math.cos(lat), hm = (bb[3] - bb[1]) * 111320;
    // не мельче 10 м на пиксель
    final scale = math.min(maxPx / math.max(wm, hm), 0.1);
    return (math.max(8, (wm * scale).round()), math.max(8, (hm * scale).round()));
  }

  /// Цветная картинка индекса за день (PNG, прозрачная вне поля).
  static Future<Uint8List> s2Image(AppSettings s, FieldRecord f, DateTime day, IndexKind k) =>
      ImgCache.get('cdse-s2|${f.id}|${f.updated.millisecondsSinceEpoch}|${day.toIso8601String().substring(0, 10)}|${k.name}',
          () => _s2ImageNet(s, f, day, k));

  static Future<Uint8List> _s2ImageNet(AppSettings s, FieldRecord f, DateTime day, IndexKind k) async {
    final (lo, hi) = k.range;
    final stops = [for (var i = 0; i < 5; i++) lo + (hi - lo) * i / 4];
    final colors = k == IndexKind.ndmi
        ? '[[0.84,0.19,0.15],[0.99,0.68,0.38],[1,1,0.75],[0.57,0.75,0.86],[0.27,0.46,0.71]]'
        : '[[0.84,0.19,0.15],[0.99,0.68,0.38],[1,1,0.75],[0.65,0.85,0.42],[0.1,0.6,0.31]]';
    final es = '''//VERSION=3
function setup() {
  return {input: ["B04", "B05", "B08", "B11", "SCL", "dataMask"], output: {bands: 4}};
}
function evaluatePixel(s) {
  var v = ${_indexJs(k)};
  var c = colorBlend(v, [${stops.map((x) => x.toStringAsFixed(3)).join(',')}], $colors);
  var bad = [0, 1, 3, 8, 9, 10, 11].indexOf(s.SCL) >= 0;
  return [c[0], c[1], c[2], bad ? 0.3 * s.dataMask : s.dataMask];
}''';
    final (w, h) = _size(f, 600);
    return await _post(
        s,
        _processUrl,
        {
          'input': {
            'bounds': _bounds(f),
            'data': [
              {
                'type': 'sentinel-2-l2a',
                'dataFilter': {
                  'timeRange': {'from': _ts(day), 'to': _ts(day, end: true)},
                  'mosaickingOrder': 'leastCC'
                }
              }
            ],
          },
          'output': {
            'width': w,
            'height': h,
            'responses': [
              {
                'identifier': 'default',
                'format': {'type': 'image/png'}
              }
            ],
          },
          'evalscript': es,
        },
        binary: true) as Uint8List;
  }

  // ---------------- Sentinel-1 (радар) ----------------

  static const _s1Data = {
    'type': 'sentinel-1-grd',
    'dataFilter': {'acquisitionMode': 'IW', 'polarization': 'DV'},
    'processing': {'backCoeff': 'GAMMA0_ELLIPSOID', 'orthorectify': true},
  };

  /// Ряд радара: VV и VH (дБ), доля «воды» (VV < −18 дБ — подтопление, лужи).
  static Future<List<RadarPoint>> s1Series(AppSettings s, FieldRecord f, DateTime from, DateTime to) async {
    const es = '''//VERSION=3
function setup() {
  return {input: [{bands: ["VV", "VH", "dataMask"]}],
          output: [{id: "vv", bands: 1}, {id: "vh", bands: 1}, {id: "water", bands: 1}, {id: "dataMask", bands: 1}]};
}
function db(x) { return 10 * Math.log(Math.max(x, 1e-6)) / Math.LN10; }
function evaluatePixel(s) {
  var vv = db(s.VV);
  return {vv: [vv], vh: [db(s.VH)], water: [vv < -18 ? 1 : 0], dataMask: [s.dataMask]};
}''';
    final j = await _post(s, _statsUrl, {
      'input': {
        'bounds': _bounds(f),
        'data': [_s1Data],
      },
      'aggregation': {
        'timeRange': {'from': _ts(from), 'to': _ts(to, end: true)},
        'aggregationInterval': {'of': 'P1D'},
        'evalscript': es,
        'resx': 0.0001,
        'resy': 0.0001,
      },
    }) as Map<String, dynamic>;
    final out = <RadarPoint>[];
    double? mean(Map? outputs, String id) {
      final m = (((outputs?[id] as Map?)?['bands'] as Map?)?['B0'] as Map?)?['stats'] as Map?;
      final v = _num(m?['mean']);
      return v.isFinite ? v : null;
    }

    for (final it in (j['data'] as List? ?? []).whereType<Map>()) {
      final o = it['outputs'] as Map?;
      final d = DateTime.tryParse('${(it['interval'] as Map?)?['from']}');
      final vv = mean(o, 'vv'), vh = mean(o, 'vh'), w = mean(o, 'water');
      if (d == null || vv == null || vh == null) continue;
      out.add(RadarPoint(d.toLocal(), vv, vh, (w ?? 0) * 100));
    }
    return out;
  }

  /// Радарная картинка за день: серый — отражение VV, синий — вода.
  static Future<Uint8List> s1Image(AppSettings s, FieldRecord f, DateTime day) =>
      ImgCache.get('cdse-s1|${f.id}|${f.updated.millisecondsSinceEpoch}|${day.toIso8601String().substring(0, 10)}',
          () => _s1ImageNet(s, f, day));

  static Future<Uint8List> _s1ImageNet(AppSettings s, FieldRecord f, DateTime day) async {
    const es = '''//VERSION=3
function setup() { return {input: ["VV", "dataMask"], output: {bands: 4}}; }
function evaluatePixel(s) {
  var vv = 10 * Math.log(Math.max(s.VV, 1e-6)) / Math.LN10;
  if (vv < -18) return [0.1, 0.35, 0.95, s.dataMask];
  var g = Math.min(1, Math.max(0, (vv + 25) / 25));
  return [g, g, g, s.dataMask];
}''';
    final (w, h) = _size(f, 600);
    return await _post(
        s,
        _processUrl,
        {
          'input': {
            'bounds': _bounds(f),
            'data': [
              {
                ..._s1Data,
                'dataFilter': {
                  ...(_s1Data['dataFilter'] as Map),
                  'timeRange': {'from': _ts(day), 'to': _ts(day, end: true)}
                },
              }
            ],
          },
          'output': {
            'width': w,
            'height': h,
            'responses': [
              {
                'identifier': 'default',
                'format': {'type': 'image/png'}
              }
            ],
          },
          'evalscript': es,
        },
        binary: true) as Uint8List;
  }
}

/// Число из ответа Sentinel Hub (там бывает строка "NaN").
double _num(dynamic v) => v is num ? v.toDouble() : (double.tryParse('$v') ?? double.nan);

class RadarPoint {
  final DateTime date;
  final double vv, vh; // дБ
  final double waterPct; // доля пикселей с VV < −18 дБ
  RadarPoint(this.date, this.vv, this.vh, this.waterPct);
  double get ratio => vh - vv; // VH/VV в дБ: растёт с биомассой
}

/// Проверка, что PNG действительно картинка (для отладки ответа сервера).
Future<bool> isImage(Uint8List b) async {
  try {
    final c = await ui.instantiateImageCodec(b);
    (await c.getNextFrame()).image.dispose();
    return true;
  } catch (_) {
    return false;
  }
}
