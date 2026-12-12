import 'dart:convert';
import 'dart:io';

import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cadastre/cadastre.dart';
import '../geo/measure.dart';

class FieldRecord {
  final String id;
  String name;
  final List<LatLng> points;
  final DateTime created;
  String note;

  FieldRecord({
    required this.id,
    required this.name,
    required this.points,
    required this.created,
    this.note = '',
  });

  double get area => Measure.area(points);
  double get perimeter => Measure.length(points);

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'note': note,
        'created': created.toIso8601String(),
        'points': points.map((p) => [p.latitude, p.longitude]).toList(),
      };

  factory FieldRecord.fromJson(Map<String, dynamic> j) => FieldRecord(
        id: j['id'] as String,
        name: j['name'] as String,
        note: (j['note'] ?? '') as String,
        created: DateTime.parse(j['created'] as String),
        points: (j['points'] as List)
            .map((p) => LatLng((p[0] as num).toDouble(), (p[1] as num).toDouble()))
            .toList(),
      );
}

class FieldStore {
  static Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/fields.json');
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
    await tmp.rename(f.path);
  }

  static Future<void> add(FieldRecord r) async {
    final all = await load();
    all.add(r);
    await saveAll(all);
  }

  static Future<void> remove(String id) async {
    final all = await load();
    all.removeWhere((e) => e.id == id);
    await saveAll(all);
  }
}

class AppSettings {
  int baseMap; // 0 = схема OSM, 1 = спутник
  CadastreSource cadastre;
  double opacity;
  int gov4cDistrict;
  int gov4cEpsg;

  AppSettings({
    this.baseMap = 1,
    this.cadastre = CadastreSource.none,
    this.opacity = 0.85,
    this.gov4cDistrict = 0,
    this.gov4cEpsg = 0,
  });

  Gov4cSettings get gov4c => Gov4cSettings(districtId: gov4cDistrict, epsg: gov4cEpsg);

  static Future<AppSettings> load() async {
    final p = await SharedPreferences.getInstance();
    return AppSettings(
      baseMap: p.getInt('baseMap') ?? 1,
      cadastre: CadastreSource.values[(p.getInt('cadastre') ?? 0)
          .clamp(0, CadastreSource.values.length - 1)],
      opacity: p.getDouble('opacity') ?? 0.85,
      gov4cDistrict: p.getInt('gov4cDistrict') ?? 0,
      gov4cEpsg: p.getInt('gov4cEpsg') ?? 0,
    );
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setInt('baseMap', baseMap);
    await p.setInt('cadastre', cadastre.index);
    await p.setDouble('opacity', opacity);
    await p.setInt('gov4cDistrict', gov4cDistrict);
    await p.setInt('gov4cEpsg', gov4cEpsg);
  }
}
