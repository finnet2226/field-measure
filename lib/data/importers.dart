import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../cadastre/cadastre.dart' show fromMerc;
import '../geo/utm.dart';
import 'export.dart';
import 'storage.dart';
import 'text_fix.dart';

/// Выбор одного или нескольких файлов и импорт:
/// KML, KMZ, GeoJSON, Shapefile (ZIP или .shp+.dbf+.prj), DXF, GPX, CSV.
Future<List<FieldRecord>?> pickAndImportAny(BuildContext context) async {
  final files = await openFiles();
  if (files.isEmpty) return null;
  final named = <String, Uint8List>{};
  for (final f in files) {
    named[f.name.toLowerCase()] = await f.readAsBytes();
  }
  if (!context.mounted) return null;
  return importNamedFiles(context, named);
}

/// Разбор набора файлов (имя в нижнем регистре → содержимое): из диалога или перетаскиванием в окно.
Future<List<FieldRecord>?> importNamedFiles(BuildContext context, Map<String, Uint8List> named) async {
  // Shapefile: ZIP с .shp или набор файлов
  final zipShp = named.entries.where((e) => e.key.endsWith('.zip')).toList();
  if (zipShp.isNotEmpty) {
    final arch = ZipDecoder().decodeBytes(zipShp.first.value);
    final inner = <String, Uint8List>{};
    for (final af in arch.files) {
      if (af.isFile) inner[af.name.toLowerCase().split('/').last] = Uint8List.fromList(af.content as List<int>);
    }
    if (inner.keys.any((k) => k.endsWith('.shp'))) return parseShapefileSet(inner);
    if (inner.keys.any((k) => k.endsWith('.kml'))) {
      return parseKml(decodeXmlBytes(inner.entries.firstWhere((e) => e.key.endsWith('.kml')).value));
    }
    throw Exception('В архиве нет .shp или .kml');
  }
  if (named.keys.any((k) => k.endsWith('.shp'))) return parseShapefileSet(named);

  final out = <FieldRecord>[];
  for (final e in named.entries) {
    final name = e.key;
    final bytes = e.value;
    if (name.endsWith('.kmz')) {
      final arch = ZipDecoder().decodeBytes(bytes);
      for (final af in arch.files) {
        if (af.name.toLowerCase().endsWith('.kml')) {
          out.addAll(parseKml(decodeXmlBytes(af.content as List<int>)));
          break;
        }
      }
    } else if (name.endsWith('.dxf')) {
      final text = _decodeText(bytes);
      int? zone;
      bool south = false;
      if (_dxfNeedsZone(text)) {
        if (!context.mounted) return out;
        final z = await _askZone(context);
        if (z == null) return null;
        zone = z.$1;
        south = z.$2;
      }
      out.addAll(parseDxf(text, zone: zone, south: south));
    } else if (name.endsWith('.gpx')) {
      out.addAll(parseGpx(decodeXmlBytes(bytes)));
    } else if (name.endsWith('.csv') || name.endsWith('.txt')) {
      out.addAll(parseCsv(_decodeText(bytes)));
    } else {
      final text = name.endsWith('.kml') ? decodeXmlBytes(bytes) : _decodeText(bytes);
      if (name.endsWith('.json') || name.endsWith('.geojson') || text.trimLeft().startsWith('{')) {
        out.addAll(parseGeoJson(text));
      } else {
        out.addAll(parseKml(text));
      }
    }
  }
  return out;
}

// ------------------------- кодировки -------------------------

const _cp1251High = 'ЂЃ‚ѓ„…†‡€‰Љ‹ЊЌЋЏђ‘’“”•–—\uFFFD™љ›њќћџ\u00A0ЎўЈ¤Ґ¦§Ё©Є«¬\u00AD®Ї°±Ііґµ¶·ё№є»јЅѕїАБВГДЕЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯабвгдежзийклмнопрстуфхцчшщъыьэюя';

String _cp1251(List<int> b) {
  final s = StringBuffer();
  for (final c in b) {
    s.write(c < 0x80 ? String.fromCharCode(c) : _cp1251High[c - 0x80]);
  }
  return s.toString();
}

String _decodeText(List<int> bytes) {
  try {
    return utf8.decode(bytes);
  } catch (_) {
    return _cp1251(bytes);
  }
}

// ------------------------- Shapefile -------------------------

LatLng Function(double x, double y) _projFromPrj(String? prj, double sampleX, double sampleY) {
  final looksDeg = sampleX.abs() <= 180 && sampleY.abs() <= 90;
  if (prj == null || prj.trim().isEmpty) {
    if (looksDeg) return (x, y) => LatLng(y, x);
    throw Exception('Нет файла .prj, а координаты в метрах. Добавьте .prj или сохраните в WGS84');
  }
  final p = prj.toUpperCase();
  if (!p.contains('PROJCS')) return (x, y) => LatLng(y, x);
  final m = RegExp(r'UTM[_ ]ZONE[_ ](\d{1,2})([NS])').firstMatch(p) ?? RegExp(r'ZONE[_ ](\d{1,2})([NS])').firstMatch(p);
  if (m != null) {
    final z = int.parse(m.group(1)!);
    final south = m.group(2) == 'S';
    return (x, y) {
      final ll = Utm.toLatLon(x, y, z, south: south);
      return LatLng(ll[0], ll[1]);
    };
  }
  if (p.contains('MERCATOR_AUXILIARY_SPHERE') || p.contains('PSEUDO') || p.contains('WEB_MERCATOR') || p.contains('3857')) {
    return (x, y) => fromMerc(x, y);
  }
  throw Exception('Система координат файла не поддерживается. Пересохраните в WGS84 (EPSG:4326) или UTM');
}

double _ringSigned(List<LatLng> r) {
  var s = 0.0;
  for (var i = 0; i < r.length; i++) {
    final a = r[i], b = r[(i + 1) % r.length];
    s += a.longitude * b.latitude - b.longitude * a.latitude;
  }
  return s / 2;
}

List<FieldRecord> parseShapefileSet(Map<String, Uint8List> files) {
  final shpKey = files.keys.firstWhere((k) => k.endsWith('.shp'));
  final base = shpKey.substring(0, shpKey.length - 4);
  final shp = files[shpKey]!;
  final dbf = files['$base.dbf'] ?? files.entries.where((e) => e.key.endsWith('.dbf')).firstOrNull?.value;
  final prjBytes = files['$base.prj'] ?? files.entries.where((e) => e.key.endsWith('.prj')).firstOrNull?.value;
  final cpg = files['$base.cpg'] ?? files.entries.where((e) => e.key.endsWith('.cpg')).firstOrNull?.value;
  final prj = prjBytes == null ? null : utf8.decode(prjBytes, allowMalformed: true);
  final names = dbf == null ? <Map<String, String>>[] : _readDbf(dbf, cpg == null ? null : utf8.decode(cpg).trim());

  final bd = ByteData.sublistView(shp);
  var off = 100;
  final raw = <(int, List<List<List<double>>>)>[]; // тип, части, точки
  while (off + 8 <= shp.length) {
    final len = bd.getInt32(off + 4, Endian.big) * 2;
    final c = off + 8;
    if (c + 4 > shp.length) break;
    final type = bd.getInt32(c, Endian.little);
    final t = type % 10;
    if (t == 1 && type != 0) {
      raw.add((1, [
        [
          [bd.getFloat64(c + 4, Endian.little), bd.getFloat64(c + 12, Endian.little)]
        ]
      ]));
    } else if (t == 3 || t == 5) {
      final nParts = bd.getInt32(c + 36, Endian.little);
      final nPts = bd.getInt32(c + 40, Endian.little);
      final parts = [for (var i = 0; i < nParts; i++) bd.getInt32(c + 44 + 4 * i, Endian.little)];
      final ptsStart = c + 44 + 4 * nParts;
      final all = [
        for (var i = 0; i < nPts; i++)
          [bd.getFloat64(ptsStart + 16 * i, Endian.little), bd.getFloat64(ptsStart + 16 * i + 8, Endian.little)]
      ];
      final rings = <List<List<double>>>[];
      for (var i = 0; i < nParts; i++) {
        final s = parts[i], e = i + 1 < nParts ? parts[i + 1] : nPts;
        rings.add(all.sublist(s, e));
      }
      raw.add((t, rings));
    } else {
      raw.add((0, []));
    }
    off = c + len;
  }
  if (raw.isEmpty) return [];
  final sample = raw.firstWhere((r) => r.$2.isNotEmpty && r.$2.first.isNotEmpty, orElse: () => raw.first);
  if (sample.$2.isEmpty) return [];
  final proj = _projFromPrj(prj, sample.$2.first.first[0], sample.$2.first.first[1]);

  final out = <FieldRecord>[];
  final now = DateTime.now();
  for (var i = 0; i < raw.length; i++) {
    final (t, rings) = raw[i];
    if (t == 0) continue;
    final attrs = i < names.length ? names[i] : <String, String>{};
    final name = _pickName(attrs) ?? 'Импорт ${i + 1}';
    final group = attrs['GROUP'] ?? attrs['ГРУППА'] ?? 'Импорт SHP';
    final season = attrs['SEASON'] ?? '';
    final note = attrs['NOTE'] ?? '';
    final ll = rings.map((r) => r.map((p) => proj(p[0], p[1])).toList()).toList();
    if (t == 1) {
      out.add(FieldRecord(
          id: '${FieldStore.newId()}_$i', name: name, type: MeasureType.poi, points: [ll.first.first],
          created: now, group: group, season: season, note: note));
    } else if (t == 3) {
      for (final r in ll) {
        if (r.length < 2) continue;
        out.add(FieldRecord(
            id: '${FieldStore.newId()}_${out.length}', name: name, type: MeasureType.distance, points: r,
            created: now, group: group, season: season, note: note, color: 0xFF03A9F4));
      }
    } else {
      // по часовой — внешний контур, против — вырез
      List<LatLng>? outer;
      var holes = <List<LatLng>>[];
      final partsAcc = <FieldPart>[];
      void flush() {
        final o = outer;
        if (o != null && o.length >= 3) partsAcc.add(FieldPart(o, holes));
      }

      for (var r in ll) {
        if (r.length > 3 && r.first == r.last) r = r.sublist(0, r.length - 1);
        if (r.length < 3) continue;
        if (_ringSigned(r) < 0 || outer == null) {
          flush();
          outer = r;
          holes = [];
        } else {
          holes.add(r);
        }
      }
      flush();
      if (partsAcc.isNotEmpty) {
        out.add(FieldRecord(
            id: '${FieldStore.newId()}_${out.length}', name: name, type: MeasureType.area,
            points: partsAcc.first.outer, holes: partsAcc.first.holes, parts: partsAcc.skip(1).toList(),
            created: now, group: group, season: season, note: note));
      }
    }
  }
  return out;
}

String? _pickName(Map<String, String> a) {
  for (final k in ['NAME', 'НАЗВАНИЕ', 'NAZV', 'FIELD', 'ПОЛЕ', 'TITLE', 'LABEL', 'KAD_NUM', 'CAD_NUM']) {
    final v = a[k];
    if (v != null && v.trim().isNotEmpty) return v.trim();
  }
  for (final v in a.values) {
    if (v.trim().isNotEmpty && double.tryParse(v.trim()) == null) return v.trim();
  }
  return null;
}

List<Map<String, String>> _readDbf(Uint8List b, String? cpg) {
  final bd = ByteData.sublistView(b);
  if (b.length < 32) return [];
  final n = bd.getUint32(4, Endian.little);
  final headLen = bd.getUint16(8, Endian.little);
  final recLen = bd.getUint16(10, Endian.little);
  final fields = <(String, int)>[];
  for (var o = 32; o + 32 <= headLen && b[o] != 0x0D; o += 32) {
    final nameBytes = b.sublist(o, o + 11).takeWhile((c) => c != 0).toList();
    fields.add((ascii.decode(nameBytes, allowInvalid: true).trim().toUpperCase(), b[o + 16]));
  }
  final useUtf = cpg == null || cpg.toUpperCase().contains('UTF');
  final out = <Map<String, String>>[];
  for (var i = 0; i < n; i++) {
    var o = headLen + i * recLen + 1;
    if (o + recLen - 1 > b.length) break;
    final m = <String, String>{};
    for (final (name, len) in fields) {
      final raw = b.sublist(o, o + len);
      String v;
      if (useUtf) {
        try {
          v = utf8.decode(raw);
        } catch (_) {
          v = _cp1251(raw);
        }
      } else {
        v = _cp1251(raw);
      }
      m[name] = v.trim();
      o += len;
    }
    out.add(m);
  }
  return out;
}

// ------------------------- DXF -------------------------

bool _dxfNeedsZone(String text) {
  final m = RegExp(r'\n\s*10\s*\r?\n\s*(-?[\d.]+)').firstMatch(text);
  if (m == null) return false;
  final x = double.tryParse(m.group(1)!) ?? 0;
  return x.abs() > 180;
}

Future<(int, bool)?> _askZone(BuildContext context) async {
  final c = TextEditingController(text: '42');
  var south = false;
  return showDialog<(int, bool)>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: const Text('Координаты DXF в метрах'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Укажите зону UTM, в которой сделан чертёж. Казахстан: 39–45, Москва: 37, Новосибирск: 44.',
              style: TextStyle(fontSize: 13)),
          TextField(controller: c, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Зона UTM')),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Южное полушарие'),
            value: south,
            onChanged: (v) => set(() => south = v ?? false),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(
            onPressed: () {
              final z = int.tryParse(c.text.trim());
              if (z != null && z >= 1 && z <= 60) Navigator.pop(ctx, (z, south));
            },
            child: const Text('OK'),
          ),
        ],
      ),
    ),
  );
}

List<FieldRecord> parseDxf(String text, {int? zone, bool south = false}) {
  final lines = const LineSplitter().convert(text);
  final pairs = <(int, String)>[];
  for (var i = 0; i + 1 < lines.length; i += 2) {
    final code = int.tryParse(lines[i].trim());
    if (code == null) continue;
    pairs.add((code, lines[i + 1].trim()));
  }
  LatLng conv(double x, double y) {
    if (zone == null) return LatLng(y, x);
    final ll = Utm.toLatLon(x, y, zone, south: south);
    return LatLng(ll[0], ll[1]);
  }

  final out = <FieldRecord>[];
  final now = DateTime.now();
  var i = 0;
  var inEntities = false;
  void add(String type, String layer, List<LatLng> pts, bool closed) {
    if (pts.isEmpty) return;
    final mt = type == 'POINT' ? MeasureType.poi : (closed && pts.length >= 3 ? MeasureType.area : MeasureType.distance);
    if (mt == MeasureType.distance && pts.length < 2) return;
    out.add(FieldRecord(
      id: '${FieldStore.newId()}_${out.length}',
      name: '${layer.isEmpty ? 'DXF' : layer} ${out.length + 1}',
      type: mt,
      points: mt == MeasureType.poi ? [pts.first] : pts,
      created: now,
      group: layer.isEmpty ? 'Импорт DXF' : layer,
      color: mt == MeasureType.area ? 0xFFFFEB3B : 0xFF03A9F4,
    ));
  }

  while (i < pairs.length) {
    final (code, val) = pairs[i];
    if (code == 2 && val == 'ENTITIES') inEntities = true;
    if (code == 0 && val == 'ENDSEC') inEntities = false;
    if (!inEntities || code != 0) {
      i++;
      continue;
    }
    final type = val;
    i++;
    var layer = '';
    var flags = 0;
    final pts = <LatLng>[];
    double? x;
    if (type == 'LWPOLYLINE' || type == 'POINT' || type == 'LINE') {
      double? x2;
      while (i < pairs.length && pairs[i].$1 != 0) {
        final (c, v) = pairs[i];
        if (c == 8) layer = v;
        if (c == 70) flags = int.tryParse(v) ?? 0;
        if (c == 10) x = double.tryParse(v);
        if (c == 20 && x != null) {
          final y = double.tryParse(v);
          if (y != null) pts.add(conv(x, y));
          x = null;
        }
        if (c == 11) x2 = double.tryParse(v);
        if (c == 21 && x2 != null) {
          final y = double.tryParse(v);
          if (y != null) pts.add(conv(x2, y));
          x2 = null;
        }
        i++;
      }
      add(type, layer, pts, type == 'LWPOLYLINE' && flags & 1 == 1);
    } else if (type == 'POLYLINE') {
      while (i < pairs.length && pairs[i].$1 != 0) {
        final (c, v) = pairs[i];
        if (c == 8) layer = v;
        if (c == 70) flags = int.tryParse(v) ?? 0;
        i++;
      }
      while (i < pairs.length && pairs[i].$2 == 'VERTEX' && pairs[i].$1 == 0) {
        i++;
        double? vx;
        while (i < pairs.length && pairs[i].$1 != 0) {
          final (c, v) = pairs[i];
          if (c == 10) vx = double.tryParse(v);
          if (c == 20 && vx != null) {
            final y = double.tryParse(v);
            if (y != null) pts.add(conv(vx, y));
          }
          i++;
        }
      }
      add(type, layer, pts, flags & 1 == 1);
    } else {
      while (i < pairs.length && pairs[i].$1 != 0) {
        i++;
      }
    }
  }
  return out;
}

// ------------------------- GPX -------------------------

List<FieldRecord> parseGpx(String xml) {
  final out = <FieldRecord>[];
  final now = DateTime.now();
  String? nameOf(String s) => RegExp(r'<name>([\s\S]*?)</name>').firstMatch(s)?.group(1)?.trim();
  List<LatLng> ptsOf(String s, String tag) => RegExp('<$tag[^>]*?lat="(-?[\\d.]+)"[^>]*?lon="(-?[\\d.]+)"|<$tag[^>]*?lon="(-?[\\d.]+)"[^>]*?lat="(-?[\\d.]+)"')
      .allMatches(s)
      .map((m) => m.group(1) != null
          ? LatLng(double.parse(m.group(1)!), double.parse(m.group(2)!))
          : LatLng(double.parse(m.group(4)!), double.parse(m.group(3)!)))
      .toList();

  for (final m in RegExp(r'<wpt[\s\S]*?(?:/>|</wpt>)').allMatches(xml)) {
    final p = ptsOf(m.group(0)!, 'wpt');
    if (p.isEmpty) continue;
    out.add(FieldRecord(
        id: '${FieldStore.newId()}_${out.length}', name: nameOf(m.group(0)!) ?? 'Точка ${out.length + 1}',
        type: MeasureType.poi, points: [p.first], created: now, group: 'Импорт GPX', color: 0xFFF44336));
  }
  for (final (tag, pt) in [('trk', 'trkpt'), ('rte', 'rtept')]) {
    for (final m in RegExp('<$tag>[\\s\\S]*?</$tag>').allMatches(xml)) {
      var pts = ptsOf(m.group(0)!, pt);
      if (pts.length < 2) continue;
      final closed = pts.length >= 4 && const Distance()(pts.first, pts.last) < 15;
      if (closed) pts = pts.sublist(0, pts.length - 1);
      out.add(FieldRecord(
          id: '${FieldStore.newId()}_${out.length}', name: nameOf(m.group(0)!) ?? 'Трек ${out.length + 1}',
          type: closed ? MeasureType.area : MeasureType.distance, points: pts, created: now, group: 'Импорт GPX',
          color: closed ? 0xFFFFEB3B : 0xFF03A9F4));
    }
  }
  return out;
}

// ------------------------- CSV -------------------------

List<FieldRecord> parseCsv(String text) {
  final lines = const LineSplitter().convert(text.replaceFirst('﻿', '')).where((l) => l.trim().isNotEmpty).toList();
  if (lines.length < 2) return [];
  final delim = lines.first.contains(';') ? ';' : (lines.first.contains('\t') ? '\t' : ',');
  List<String> split(String l) {
    final out = <String>[];
    final b = StringBuffer();
    var q = false;
    for (var i = 0; i < l.length; i++) {
      final ch = l[i];
      if (ch == '"') {
        if (q && i + 1 < l.length && l[i + 1] == '"') {
          b.write('"');
          i++;
        } else {
          q = !q;
        }
      } else if (ch == delim && !q) {
        out.add(b.toString());
        b.clear();
      } else {
        b.write(ch);
      }
    }
    out.add(b.toString());
    return out.map((e) => e.trim()).toList();
  }

  final head = split(lines.first).map((e) => e.toLowerCase()).toList();
  int col(List<String> names) => head.indexWhere((h) => names.contains(h));
  final iLat = col(['lat', 'latitude', 'широта', 'y']);
  final iLon = col(['lon', 'lng', 'long', 'longitude', 'долгота', 'x']);
  if (iLat < 0 || iLon < 0) throw Exception('В CSV нет столбцов широты и долготы (lat, lon)');
  final iName = col(['name', 'название', 'имя', 'поле']);
  final iType = col(['type', 'тип']);
  final iGroup = col(['group', 'группа']);
  final now = DateTime.now();
  final grouped = <String, List<LatLng>>{};
  final types = <String, String>{};
  final groups = <String, String>{};
  final out = <FieldRecord>[];
  for (final l in lines.skip(1)) {
    final c = split(l);
    if (c.length <= iLat || c.length <= iLon) continue;
    final lat = double.tryParse(c[iLat].replaceAll(',', '.'));
    final lon = double.tryParse(c[iLon].replaceAll(',', '.'));
    if (lat == null || lon == null) continue;
    final name = iName >= 0 && iName < c.length ? c[iName] : '';
    final type = iType >= 0 && iType < c.length ? c[iType] : '';
    if (iType >= 0 && (type == 'area' || type == 'distance') && name.isNotEmpty) {
      grouped.putIfAbsent(name, () => []).add(LatLng(lat, lon));
      types[name] = type;
      if (iGroup >= 0 && iGroup < c.length) groups[name] = c[iGroup];
    } else {
      out.add(FieldRecord(
          id: '${FieldStore.newId()}_${out.length}', name: name.isEmpty ? 'Точка ${out.length + 1}' : name,
          type: MeasureType.poi, points: [LatLng(lat, lon)], created: now,
          group: iGroup >= 0 && iGroup < c.length ? c[iGroup] : 'Импорт CSV', color: 0xFFF44336));
    }
  }
  grouped.forEach((name, pts) {
    final t = types[name] == 'area' ? MeasureType.area : MeasureType.distance;
    out.add(FieldRecord(
        id: '${FieldStore.newId()}_${out.length}', name: name, type: t, points: pts, created: now,
        group: groups[name] ?? 'Импорт CSV', color: t == MeasureType.area ? 0xFFFFEB3B : 0xFF03A9F4));
  });
  return out;
}
