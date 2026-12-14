import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../geo/utm.dart';
import '../map/tiles.dart';

enum CadastreSource { none, nspd, gov4c }

extension CadastreSourceName on CadastreSource {
  String get title => switch (this) {
        CadastreSource.none => 'Без кадастра',
        CadastreSource.nspd => 'НСПД / Росреестр (РФ)',
        CadastreSource.gov4c => 'ЕГКН gov4c (Казахстан)',
      };
}

/// Настройки кадастрового слоя Казахстана.
class Gov4cSettings {
  /// district_id района на map.gov4c.kz/egkn (обязателен — без него сервер
  /// возвращает пустые тайлы).
  final int districtId;

  /// 0 = UTM-зона по долготе автоматически, 3857 = Web Mercator,
  /// либо конкретный EPSG (например 32641, 32642, 32643).
  final int epsg;

  const Gov4cSettings({this.districtId = 0, this.epsg = 0});
}

const _browserUa =
    'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0 Mobile Safari/537.36';

const nspdWms = 'https://nspd.gov.ru/api/aeggis/v3/36048/wms';
const gov4cWms = 'https://map.gov4c.kz/geoserver/egkn/wms';
const gov4cLayer = 'egkn:u_view';

Map<String, String> nspdHeaders() => {
      'User-Agent': _browserUa,
      'Referer':
          'https://nspd.gov.ru/map?thematic=PKK&zoom=16&theme_id=1&is_copy_url=true',
      'Origin': 'https://nspd.gov.ru',
    };

Map<String, String> gov4cHeaders() => {
      'User-Agent': _browserUa,
      'Referer': 'https://map.gov4c.kz/egkn/',
    };

// ---------- Web Mercator helpers ----------
const double _r = 6378137.0;

math.Point<double> toMerc(LatLng p) {
  final x = _r * p.longitude * math.pi / 180;
  final y = _r * math.log(math.tan(math.pi / 4 + p.latitude * math.pi / 360));
  return math.Point(x, y);
}

LatLng fromMerc(double x, double y) {
  final lon = x / _r * 180 / math.pi;
  final lat = (2 * math.atan(math.exp(y / _r)) - math.pi / 2) * 180 / math.pi;
  return LatLng(lat, lon);
}

LatLng _tileCorner(int x, int y, int z) {
  final n = math.pow(2, z).toDouble();
  final lon = x / n * 360 - 180;
  final latRad = math.atan(_sinh(math.pi * (1 - 2 * y / n)));
  return LatLng(latRad * 180 / math.pi, lon);
}

double _sinh(double v) => (math.exp(v) - math.exp(-v)) / 2;

int gov4cEpsgFor(Gov4cSettings s, double lon) {
  if (s.epsg != 0) return s.epsg;
  return 32600 + Utm.zoneFor(lon);
}

/// BBOX в нужной СК по 4 углам (min/max).
List<double> bboxIn(int epsg, List<LatLng> corners) {
  final xs = <double>[], ys = <double>[];
  for (final c in corners) {
    if (epsg == 3857) {
      final m = toMerc(c);
      xs.add(m.x);
      ys.add(m.y);
    } else {
      final u = Utm.fromLatLon(c.latitude, c.longitude, zone: epsg % 100);
      xs.add(u.easting);
      ys.add(u.northing);
    }
  }
  return [xs.reduce(math.min), ys.reduce(math.min), xs.reduce(math.max), ys.reduce(math.max)];
}

/// Тайл-провайдер для ЕГКН: сервер ждёт viewparams=district_id и СК района (UTM).
class Gov4cTileProvider extends DiskTileProvider {
  final Gov4cSettings settings;

  Gov4cTileProvider(this.settings)
      : super('gov4c_${settings.districtId}_${settings.epsg}', headers: gov4cHeaders());

  @override
  String getTileUrl(TileCoordinates c, TileLayer options) {
    final nw = _tileCorner(c.x, c.y, c.z);
    final se = _tileCorner(c.x + 1, c.y + 1, c.z);
    final ne = LatLng(nw.latitude, se.longitude);
    final sw = LatLng(se.latitude, nw.longitude);
    final epsg = gov4cEpsgFor(settings, (nw.longitude + se.longitude) / 2);
    final b = bboxIn(epsg, [nw, ne, se, sw]);
    final q = {
      'SERVICE': 'WMS',
      'VERSION': '1.3.0',
      'REQUEST': 'GetMap',
      'FORMAT': 'image/png',
      'TRANSPARENT': 'true',
      'LAYERS': gov4cLayer,
      'TILED': 'true',
      'viewparams': 'district_id:${settings.districtId}',
      'WIDTH': '256',
      'HEIGHT': '256',
      'CRS': 'EPSG:$epsg',
      'STYLES': '',
      'BBOX': b.map((v) => v.toStringAsFixed(2)).join(','),
    };
    return Uri.parse(gov4cWms).replace(queryParameters: q).toString();
  }
}

/// Кадастровый слой как LayerSpec (для карты и для офлайн-загрузки).
LayerSpec? cadastreSpec(CadastreSource src, Gov4cSettings g) {
  switch (src) {
    case CadastreSource.none:
      return null;
    case CadastreSource.nspd:
      final prov = DiskTileProvider('nspd', headers: nspdHeaders());
      return LayerSpec(
        'Кадастр НСПД',
        TileLayer(
          key: const ValueKey('nspd'),
          wmsOptions: WMSTileLayerOptions(
            baseUrl: '$nspdWms?',
            layers: const ['36048'],
            version: '1.3.0',
            format: 'image/png',
            transparent: true,
          ),
          tileProvider: prov,
          userAgentPackageName: 'kz.fieldmeasure.app',
          // плавное короткое появление; соседние тайлы держатся в памяти — без мигания при сдвиге
          tileDisplay: const TileDisplay.fadeIn(duration: Duration(milliseconds: 120)),
          keepBuffer: 3,
          panBuffer: 1,
          minZoom: 10,
          maxNativeZoom: 19,
        ),
        prov,
        19,
      );
    case CadastreSource.gov4c:
      if (g.districtId == 0) return null;
      final prov = Gov4cTileProvider(g);
      return LayerSpec(
        'Кадастр ЕГКН',
        TileLayer(
          key: ValueKey('gov4c-${g.districtId}-${g.epsg}'),
          urlTemplate: '$gov4cWms?z={z}&x={x}&y={y}',
          tileProvider: prov,
          userAgentPackageName: 'kz.fieldmeasure.app',
          // плавное короткое появление; соседние тайлы держатся в памяти — без мигания при сдвиге
          tileDisplay: const TileDisplay.fadeIn(duration: Duration(milliseconds: 120)),
          keepBuffer: 3,
          panBuffer: 1,
          minZoom: 10,
          maxNativeZoom: 19,
        ),
        prov,
        19,
      );
  }
}

// ---------- Информация об участке ----------

class ParcelInfo {
  final String source;
  final List<MapEntry<String, String>> fields;
  final List<LatLng>? outline;

  ParcelInfo(this.source, this.fields, this.outline);

  /// Кадастровый номер (если сервер его вернул).
  String? get cadNumber {
    for (final e in fields) {
      if (e.key == 'Кадастровый номер') return e.value;
    }
    for (final e in fields) {
      if (RegExp(r'^\d{2}:\d{2}:\d{6,7}:\d+$').hasMatch(e.value.trim())) return e.value.trim();
    }
    return null;
  }

  bool get russia => source == 'НСПД';
}

const _labels = {
  'cad_num': 'Кадастровый номер',
  'cad_number': 'Кадастровый номер',
  'kad_nomer': 'Кадастровый номер',
  'readable_address': 'Адрес',
  'address': 'Адрес',
  'specified_area': 'Площадь уточнённая, м²',
  'declared_area': 'Площадь декларированная, м²',
  'land_record_area': 'Площадь, м²',
  'area': 'Площадь',
  'land_record_category_type': 'Категория земель',
  'permitted_use_established_by_document': 'Вид разрешённого использования',
  'purpose': 'Целевое назначение',
  'cost_value': 'Кадастровая стоимость',
  'right_type': 'Вид права',
  'ownership_type': 'Форма собственности',
  'status': 'Статус',
  'land_record_reg_date': 'Дата постановки на учёт',
};

void _flatten(String prefix, dynamic v, List<MapEntry<String, String>> out) {
  if (v is Map) {
    v.forEach((k, val) => _flatten(k.toString(), val, out));
  } else if (v is List) {
    if (v.isNotEmpty && v.first is! Map) out.add(MapEntry(prefix, v.join(', ')));
  } else if (v != null && v.toString().trim().isNotEmpty) {
    out.add(MapEntry(prefix, v.toString()));
  }
}

List<LatLng>? _outline(dynamic geom, int epsg) {
  if (geom is! Map) return null;
  dynamic ring;
  if (geom['type'] == 'Polygon') ring = (geom['coordinates'] as List).first;
  if (geom['type'] == 'MultiPolygon') {
    ring = ((geom['coordinates'] as List).first as List).first;
  }
  if (ring is! List || ring.isEmpty) return null;
  final pts = <LatLng>[];
  for (final c in ring) {
    final x = (c[0] as num).toDouble(), y = (c[1] as num).toDouble();
    if (x.abs() <= 180 && y.abs() <= 90) {
      pts.add(LatLng(y, x));
    } else if (epsg >= 32601 && epsg <= 32760) {
      final ll = Utm.toLatLon(x, y, epsg % 100, south: epsg > 32700);
      pts.add(LatLng(ll[0], ll[1])); // UTM района (ЕГКН)
    } else if (x.abs() < 2.1e7 && y.abs() < 2.1e7) {
      pts.add(fromMerc(x, y)); // EPSG:3857
    } else {
      return null;
    }
  }
  if (pts.length > 2 && pts.first == pts.last) pts.removeLast();
  return pts.length >= 3 ? pts : null;
}

ParcelInfo? _parse(String source, String body, int epsg) {
  final data = jsonDecode(body);
  var feats = (data is Map ? data['features'] : null) as List?;
  if (feats == null && data is Map && data['data'] is Map) feats = (data['data'] as Map)['features'] as List?;
  if (feats == null || feats.isEmpty) return null;
  final f = feats.first as Map;
  final raw = <MapEntry<String, String>>[];
  _flatten('', f['properties'], raw);
  final known = <MapEntry<String, String>>[];
  final rest = <MapEntry<String, String>>[];
  final seen = <String>{};
  for (final e in raw) {
    if (!seen.add(e.key)) continue;
    final label = _labels[e.key];
    if (label != null) {
      known.add(MapEntry(label, e.value));
    } else {
      rest.add(e);
    }
  }
  return ParcelInfo(source, [...known, ...rest], _outline(f['geometry'], epsg));
}

/// GetFeatureInfo по точке. Бросает исключение с понятным текстом.
Future<ParcelInfo?> fetchParcelInfo(
    CadastreSource src, Gov4cSettings g, LatLng p, double zoom) async {
  // половина окна запроса в метрах (≈ 50 px на текущем зуме)
  final mPerPx = 156543.03 * math.cos(p.latitude * math.pi / 180) / math.pow(2, zoom);
  final half = math.max(5.0, mPerPx * 50);

  late Uri uri;
  late Map<String, String> headers;
  late String name;
  late int epsg;
  final base = {
    'SERVICE': 'WMS',
    'VERSION': '1.3.0',
    'REQUEST': 'GetFeatureInfo',
    'FORMAT': 'image/png',
    'TRANSPARENT': 'true',
    'STYLES': '',
    'WIDTH': '101',
    'HEIGHT': '101',
    'I': '50',
    'J': '50',
    'INFO_FORMAT': 'application/json',
    'FEATURE_COUNT': '5',
  };

  if (src == CadastreSource.nspd) {
    epsg = 3857;
    name = 'НСПД';
    headers = nspdHeaders();
    final m = toMerc(p);
    final k = 1 / math.cos(p.latitude * math.pi / 180); // масштаб Меркатора
    final h = half * k;
    uri = Uri.parse(nspdWms).replace(queryParameters: {
      ...base,
      'LAYERS': '36048',
      'QUERY_LAYERS': '36048',
      'CRS': 'EPSG:3857',
      'BBOX': '${m.x - h},${m.y - h},${m.x + h},${m.y + h}',
    });
  } else if (src == CadastreSource.gov4c) {
    if (g.districtId == 0) {
      throw Exception('Укажите district_id района в настройках');
    }
    epsg = gov4cEpsgFor(g, p.longitude);
    name = 'ЕГКН';
    headers = gov4cHeaders();
    double cx, cy, h = half;
    if (epsg == 3857) {
      final m = toMerc(p);
      cx = m.x;
      cy = m.y;
      h = half / math.cos(p.latitude * math.pi / 180);
    } else {
      final u = Utm.fromLatLon(p.latitude, p.longitude, zone: epsg % 100);
      cx = u.easting;
      cy = u.northing;
    }
    uri = Uri.parse(gov4cWms).replace(queryParameters: {
      ...base,
      'LAYERS': gov4cLayer,
      'QUERY_LAYERS': gov4cLayer,
      'viewparams': 'district_id:${g.districtId}',
      'CRS': 'EPSG:$epsg',
      'BBOX': '${cx - h},${cy - h},${cx + h},${cy + h}',
    });
  } else {
    return null;
  }

  final r = await sharedClient
      .get(uri, headers: headers)
      .timeout(const Duration(seconds: 20));
  if (r.statusCode != 200) {
    throw Exception('$name ответил ${r.statusCode}'
        '${r.statusCode == 403 ? ' (доступ заблокирован WAF/гео-ограничением)' : ''}');
  }
  final body = utf8.decode(r.bodyBytes);
  if (!body.trimLeft().startsWith('{')) {
    throw Exception('$name вернул не JSON: ${body.substring(0, math.min(160, body.length))}');
  }
  return _parse(name, body, epsg);
}

/// Поиск участка по кадастровому номеру (НСПД, Россия).
Future<ParcelInfo?> searchCadastral(String number) async {
  final q = number.trim();
  final uri = Uri.parse('https://nspd.gov.ru/api/geoportal/v2/search/geoportal')
      .replace(queryParameters: {'thematicSearchId': '1', 'query': q});
  final r = await sharedClient.get(uri, headers: nspdHeaders()).timeout(const Duration(seconds: 25));
  if (r.statusCode == 404 || r.statusCode == 204) return null;
  if (r.statusCode != 200) {
    throw Exception('НСПД ответил ${r.statusCode}'
        '${r.statusCode == 403 ? ' (доступ из-за пределов РФ или через VPN закрыт)' : ''}');
  }
  return _parse('НСПД', utf8.decode(r.bodyBytes), 3857);
}

/// Ссылки на государственные сервисы по участку.
List<MapEntry<String, Uri>> parcelLinks(ParcelInfo info) {
  final n = info.cadNumber;
  if (info.russia) {
    return [
      if (n != null)
        MapEntry('Открыть на НСПД', Uri.parse('https://nspd.gov.ru/map?thematic=PKK&query=${Uri.encodeComponent(n)}')),
      MapEntry('Госуслуги: выписка из ЕГРН', Uri.parse('https://www.gosuslugi.ru/')),
      MapEntry('Росреестр', Uri.parse('https://rosreestr.gov.ru/')),
    ];
  }
  return [
    MapEntry('Открыть кадастровую карту ЕГКН', Uri.parse('https://map.gov4c.kz/egkn/')),
    MapEntry('egov.kz: услуги по земле и недвижимости', Uri.parse('https://egov.kz/cms/ru')),
  ];
}
