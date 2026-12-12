import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cadastre/cadastre.dart';
import '../geo/measure.dart';

/// Тип замера: площадь (полигон), расстояние (линия), точка интереса.
enum MeasureType { area, distance, poi }

extension MeasureTypeName on MeasureType {
  String get title => switch (this) {
        MeasureType.area => 'Площадь',
        MeasureType.distance => 'Расстояние',
        MeasureType.poi => 'Точка',
      };
}

/// Палитра цветов для замеров.
const measureColors = <int>[
  0xFFFFEB3B, 0xFF4CAF50, 0xFF03A9F4, 0xFFFF9800,
  0xFFE91E63, 0xFF9C27B0, 0xFFF44336, 0xFFFFFFFF,
];

String defaultSeason() => '${DateTime.now().year}';

class FieldRecord {
  final String id;
  String name;
  MeasureType type;
  List<LatLng> points;
  final DateTime created;
  DateTime updated;
  String note;
  String group;
  String season;
  bool archived;
  int color;
  List<String> photos;

  FieldRecord({
    required this.id,
    required this.name,
    required this.points,
    required this.created,
    DateTime? updated,
    this.type = MeasureType.area,
    this.note = '',
    this.group = '',
    this.season = '',
    this.archived = false,
    this.color = 0xFFFFEB3B,
    List<String>? photos,
  })  : updated = updated ?? created,
        photos = photos ?? [];

  double get area => type == MeasureType.area ? Measure.area(points) : 0;
  double get perimeter => switch (type) {
        MeasureType.area => Measure.length(points),
        MeasureType.distance => Measure.length(points, closed: false),
        MeasureType.poi => 0,
      };

  /// Центр (среднее вершин) — для навигации к полю.
  LatLng get center {
    var la = 0.0, lo = 0.0;
    for (final p in points) {
      la += p.latitude;
      lo += p.longitude;
    }
    return LatLng(la / points.length, lo / points.length);
  }

  FieldRecord copy() => FieldRecord.fromJson(toJson());

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'type': type.name,
        'note': note,
        'group': group,
        'season': season,
        'archived': archived,
        'color': color,
        'photos': photos,
        'created': created.toIso8601String(),
        'updated': updated.toIso8601String(),
        'points': points.map((p) => [p.latitude, p.longitude]).toList(),
      };

  factory FieldRecord.fromJson(Map<String, dynamic> j) => FieldRecord(
        id: j['id'] as String,
        name: j['name'] as String,
        type: MeasureType.values.firstWhere((t) => t.name == j['type'],
            orElse: () => MeasureType.area),
        note: (j['note'] ?? '') as String,
        group: (j['group'] ?? '') as String,
        season: (j['season'] ?? '') as String,
        archived: (j['archived'] ?? false) as bool,
        color: (j['color'] ?? 0xFFFFEB3B) as int,
        photos: ((j['photos'] ?? []) as List).cast<String>(),
        created: DateTime.parse(j['created'] as String),
        updated: j['updated'] == null ? null : DateTime.parse(j['updated'] as String),
        points: (j['points'] as List)
            .map((p) => LatLng((p[0] as num).toDouble(), (p[1] as num).toDouble()))
            .toList(),
      );
}

class FieldStore {
  static Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}${Platform.pathSeparator}fields.json');
  }

  /// Папка для фотографий к замерам.
  static Future<Directory> photoDir() async {
    final dir = await getApplicationSupportDirectory();
    final d = Directory('${dir.path}${Platform.pathSeparator}photos');
    await d.create(recursive: true);
    return d;
  }

  static Future<List<FieldRecord>> load() async {
    final f = await _file();
    if (!await f.exists()) return [];
    try {
      final list = jsonDecode(await f.readAsString()) as List;
      return list.map((e) => FieldRecord.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveAll(List<FieldRecord> items) async {
    final f = await _file();
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(items.map((e) => e.toJson()).toList()));
    if (await f.exists()) await f.delete();
    await tmp.rename(f.path);
  }

  /// Добавляет или обновляет запись (по id).
  static Future<void> upsert(FieldRecord r) => upsertAll([r]);

  static Future<void> upsertAll(List<FieldRecord> rs) async {
    final all = await load();
    for (final r in rs) {
      final i = all.indexWhere((e) => e.id == r.id);
      if (i >= 0) {
        all[i] = r;
      } else {
        all.add(r);
      }
    }
    await saveAll(all);
  }

  static Future<void> addAll(List<FieldRecord> rs) => upsertAll(rs);

  static Future<void> remove(String id) => removeAll({id});

  static Future<void> removeAll(Set<String> ids) async {
    final all = await load();
    all.removeWhere((e) => ids.contains(e.id));
    await saveAll(all);
  }

  static int _seq = 0;
  static String newId() => '${DateTime.now().microsecondsSinceEpoch}${(_seq++ % 1000).toString().padLeft(3, '0')}';
}

/// Пользовательский слой карты (XYZ-тайлы или WMS).
class CustomLayer {
  String name;
  bool wms;
  String url;
  String layers;

  CustomLayer({required this.name, required this.wms, required this.url, this.layers = ''});

  Map<String, dynamic> toJson() => {'name': name, 'wms': wms, 'url': url, 'layers': layers};

  factory CustomLayer.fromJson(Map<String, dynamic> j) => CustomLayer(
        name: j['name'] as String,
        wms: j['wms'] as bool,
        url: j['url'] as String,
        layers: (j['layers'] ?? '') as String,
      );
}

class AppSettings {
  int baseMap = 1; // 0 схема, 1 спутник, 2 гибрид, 3 рельеф
  CadastreSource cadastre = CadastreSource.none;
  double opacity = 0.85;
  int gov4cDistrict = 0;
  int gov4cEpsg = 0;
  String areaUnit = 'auto';
  String lengthUnit = 'auto';
  bool showEdgeLengths = true;
  bool showSavedOnMap = true;
  bool smartMarker = false;
  int coordFormat = 0; // 0 градусы, 1 г°м′с″, 2 UTM
  double gpsMinAccuracy = 20;
  double gpsMinStep = 2;
  bool gpsAveraging = true;
  int gpsAvgSeconds = 10;
  List<CustomLayer> customLayers = [];
  int activeCustomLayer = -1;
  String currentSeason = defaultSeason();
  bool mapCurrentSeasonOnly = false;
  int themeMode = 0; // 0 системная, 1 светлая, 2 тёмная
  bool largeUi = false;

  /// Сигнал для перерисовки темы приложения.
  static final appearance = ValueNotifier<int>(0);

  Gov4cSettings get gov4c => Gov4cSettings(districtId: gov4cDistrict, epsg: gov4cEpsg);

  Map<String, dynamic> toJson() => {
        'baseMap': baseMap,
        'cadastre': cadastre.index,
        'opacity': opacity,
        'gov4cDistrict': gov4cDistrict,
        'gov4cEpsg': gov4cEpsg,
        'areaUnit': areaUnit,
        'lengthUnit': lengthUnit,
        'showEdgeLengths': showEdgeLengths,
        'showSavedOnMap': showSavedOnMap,
        'smartMarker': smartMarker,
        'coordFormat': coordFormat,
        'gpsMinAccuracy': gpsMinAccuracy,
        'gpsMinStep': gpsMinStep,
        'gpsAveraging': gpsAveraging,
        'gpsAvgSeconds': gpsAvgSeconds,
        'customLayers': customLayers.map((e) => e.toJson()).toList(),
        'activeCustomLayer': activeCustomLayer,
        'currentSeason': currentSeason,
        'mapCurrentSeasonOnly': mapCurrentSeasonOnly,
        'themeMode': themeMode,
        'largeUi': largeUi,
      };

  void applyJson(Map<String, dynamic> j) {
    T v<T>(String k, T d) {
      final x = j[k];
      if (x is T) return x;
      if (T == double && x is num) return x.toDouble() as T;
      return d;
    }

    baseMap = v('baseMap', baseMap);
    cadastre = CadastreSource.values[
        v<int>('cadastre', cadastre.index).clamp(0, CadastreSource.values.length - 1)];
    opacity = v('opacity', opacity);
    gov4cDistrict = v('gov4cDistrict', gov4cDistrict);
    gov4cEpsg = v('gov4cEpsg', gov4cEpsg);
    areaUnit = v('areaUnit', areaUnit);
    lengthUnit = v('lengthUnit', lengthUnit);
    showEdgeLengths = v('showEdgeLengths', showEdgeLengths);
    showSavedOnMap = v('showSavedOnMap', showSavedOnMap);
    smartMarker = v('smartMarker', smartMarker);
    coordFormat = v('coordFormat', coordFormat);
    gpsMinAccuracy = v('gpsMinAccuracy', gpsMinAccuracy);
    gpsMinStep = v('gpsMinStep', gpsMinStep);
    gpsAveraging = v('gpsAveraging', gpsAveraging);
    gpsAvgSeconds = v('gpsAvgSeconds', gpsAvgSeconds);
    final cl = j['customLayers'];
    if (cl is List) {
      customLayers = cl.whereType<Map>().map((e) => CustomLayer.fromJson(e.cast<String, dynamic>())).toList();
    }
    activeCustomLayer = v('activeCustomLayer', activeCustomLayer);
    if (activeCustomLayer >= customLayers.length) activeCustomLayer = -1;
    currentSeason = v('currentSeason', currentSeason);
    mapCurrentSeasonOnly = v('mapCurrentSeasonOnly', mapCurrentSeasonOnly);
    themeMode = v('themeMode', themeMode);
    largeUi = v('largeUi', largeUi);
  }

  static Future<AppSettings> load() async {
    final p = await SharedPreferences.getInstance();
    final s = AppSettings();
    final raw = p.getString('settings_v2');
    if (raw != null) {
      try {
        s.applyJson(jsonDecode(raw) as Map<String, dynamic>);
      } catch (_) {}
    } else {
      // перенос из первой версии
      s.gov4cDistrict = p.getInt('gov4cDistrict') ?? 0;
      s.gov4cEpsg = p.getInt('gov4cEpsg') ?? 0;
      s.baseMap = p.getInt('baseMap') ?? 1;
    }
    return s;
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('settings_v2', jsonEncode(toJson()));
    appearance.value++;
  }
}
