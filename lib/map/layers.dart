import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import '../cadastre/cadastre.dart';
import '../data/storage.dart';
import 'extra_tiles.dart';
import 'tiles.dart';

const _ua = 'kz.fieldmeasure.app';

const baseMapNames = [
  'Схема OSM',
  'Спутник Esri',
  'Гибрид Esri',
  'Рельеф',
  'Яндекс схема',
  'Яндекс спутник',
  'Яндекс гибрид',
  '2ГИС',
  'Google спутник',
  'Google гибрид',
  'Bing спутник',
];

LayerSpec _xyz(String title, String key, String url, int maxNative,
    {bool bulk = true, List<String> sub = const [], DiskTileProvider? provider}) {
  final prov = provider ?? DiskTileProvider(key);
  return LayerSpec(
    title,
    TileLayer(
      key: ValueKey(key),
      urlTemplate: url,
      subdomains: sub,
      maxNativeZoom: maxNative,
      userAgentPackageName: _ua,
      // плавное короткое появление; соседние тайлы держатся в памяти — без мигания при сдвиге
      tileDisplay: const TileDisplay.fadeIn(duration: Duration(milliseconds: 120)),
      keepBuffer: 3,
      panBuffer: 1,
      tileProvider: prov,
    ),
    prov,
    maxNative,
    allowBulk: bulk,
  );
}

/// Подложка (+ подписи для гибридов).
List<LayerSpec> baseSpecs(int baseMap) {
  LayerSpec esriSat() => _xyz('Спутник Esri', 'sat',
      'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}', 19);
  LayerSpec yandex(String l, String title) =>
      _xyz(title, 'yandex_$l', 'yandex://$l/{z}/{x}/{y}', l == 'sat' ? 19 : 20,
          bulk: false, provider: YandexTileProvider(l));
  switch (baseMap) {
    case 1:
      return [esriSat()];
    case 2:
      return [
        esriSat(),
        _xyz('Подписи', 'labels',
            'https://server.arcgisonline.com/ArcGIS/rest/services/Reference/World_Boundaries_and_Places/MapServer/tile/{z}/{y}/{x}',
            19),
      ];
    case 3:
      return [_xyz('Рельеф OpenTopoMap', 'topo', 'https://{s}.tile.opentopomap.org/{z}/{x}/{y}.png', 17, sub: ['a', 'b', 'c'])];
    case 4:
      return [yandex('map', 'Яндекс схема')];
    case 5:
      return [yandex('sat', 'Яндекс спутник')];
    case 6:
      return [yandex('sat', 'Яндекс спутник'), yandex('skl', 'Яндекс подписи')];
    case 7:
      return [_xyz('2ГИС', 'dgis', 'https://tile{s}.maps.2gis.com/tiles?x={x}&y={y}&z={z}&v=1', 18, sub: ['0', '1', '2', '3'])];
    case 8:
      return [_xyz('Google спутник', 'gsat', 'https://mt{s}.google.com/vt/lyrs=s&x={x}&y={y}&z={z}', 20, sub: ['0', '1', '2', '3'])];
    case 9:
      return [_xyz('Google гибрид', 'ghyb', 'https://mt{s}.google.com/vt/lyrs=y&x={x}&y={y}&z={z}', 20, sub: ['0', '1', '2', '3'])];
    case 10:
      return [_xyz('Bing спутник', 'bing_sat', 'bing://{z}/{x}/{y}', 19, provider: BingTileProvider())];
    default:
      // Политика OSM запрещает массовое скачивание тайлов — только кэш просмотренного.
      return [_xyz('Схема OSM', 'osm', 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', 19, bulk: false)];
  }
}

/// Пользовательский слой: XYZ ({z}/{x}/{y}) или WMS (базовый адрес + имена слоёв).
LayerSpec? customSpec(CustomLayer? l) {
  if (l == null || l.url.trim().isEmpty) return null;
  final url = l.url.trim();
  final key = 'custom_${url.hashCode.toUnsigned(32).toRadixString(16)}_${l.layers.hashCode.toUnsigned(32).toRadixString(16)}';
  if (!l.wms) return _xyz(l.name, key, url, 20);
  final prov = DiskTileProvider(key);
  return LayerSpec(
    l.name,
    TileLayer(
      key: ValueKey(key),
      wmsOptions: WMSTileLayerOptions(
        baseUrl: url.contains('?') ? url : '$url?',
        layers: l.layers.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
        transparent: true,
        format: 'image/png',
      ),
      userAgentPackageName: _ua,
      // плавное короткое появление; соседние тайлы держатся в памяти — без мигания при сдвиге
      tileDisplay: const TileDisplay.fadeIn(duration: Duration(milliseconds: 120)),
      keepBuffer: 3,
      panBuffer: 1,
      tileProvider: prov,
      maxNativeZoom: 20,
    ),
    prov,
    20,
  );
}

/// Все слои, видимые сейчас: подложка, свой слой, кадастр.
class ActiveLayers {
  final List<LayerSpec> base;
  final LayerSpec? custom;
  final LayerSpec? cadastre;
  ActiveLayers(this.base, this.custom, this.cadastre);

  List<LayerSpec> get all => [...base, if (custom != null) custom!, if (cadastre != null) cadastre!];
}

ActiveLayers activeLayers(AppSettings s) => ActiveLayers(
      baseSpecs(s.baseMap),
      customSpec(s.activeCustomLayer >= 0 && s.activeCustomLayer < s.customLayers.length
          ? s.customLayers[s.activeCustomLayer]
          : null),
      cadastreSpec(s.cadastre, s.gov4c),
    );

class GeoResult {
  final String name;
  final LatLng point;
  GeoResult(this.name, this.point);
}

/// Поиск адреса / населённого пункта через OpenStreetMap Nominatim.
Future<List<GeoResult>> searchPlace(String q) async {
  final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
    'q': q,
    'format': 'json',
    'limit': '8',
    'accept-language': 'ru',
  });
  final r = await http
      .get(uri, headers: {'User-Agent': 'FieldMeasure/1.0 ($_ua)'})
      .timeout(const Duration(seconds: 15));
  if (r.statusCode != 200) throw Exception('Поиск недоступен (${r.statusCode})');
  final list = jsonDecode(utf8.decode(r.bodyBytes)) as List;
  return list
      .map((e) => GeoResult(
            e['display_name'] as String,
            LatLng(double.parse(e['lat'] as String), double.parse(e['lon'] as String)),
          ))
      .toList();
}
