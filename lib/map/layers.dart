import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import '../cadastre/cadastre.dart';
import '../data/storage.dart';
import 'tiles.dart';

const _ua = 'kz.fieldmeasure.app';

const baseMapNames = ['Схема', 'Спутник', 'Гибрид', 'Рельеф'];

LayerSpec _xyz(String title, String key, String url, int maxNative, {bool bulk = true}) {
  final prov = DiskTileProvider(key);
  return LayerSpec(
    title,
    TileLayer(
      key: ValueKey(key),
      urlTemplate: url,
      maxNativeZoom: maxNative,
      userAgentPackageName: _ua,
      tileProvider: prov,
    ),
    prov,
    maxNative,
    allowBulk: bulk,
  );
}

/// Подложка (+ подписи для гибрида).
List<LayerSpec> baseSpecs(int baseMap) {
  LayerSpec sat() => _xyz('Спутник Esri', 'sat',
      'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}', 19);
  switch (baseMap) {
    case 1:
      return [sat()];
    case 2:
      return [
        sat(),
        _xyz('Подписи', 'labels',
            'https://server.arcgisonline.com/ArcGIS/rest/services/Reference/World_Boundaries_and_Places/MapServer/tile/{z}/{y}/{x}',
            19),
      ];
    case 3:
      return [_xyz('Рельеф OpenTopoMap', 'topo', 'https://tile.opentopomap.org/{z}/{x}/{y}.png', 17)];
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
