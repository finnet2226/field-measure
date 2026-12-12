import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_selector/file_selector.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'shapefile.dart';
import 'storage.dart';
import 'xlsx.dart';

enum ExportFormat { xlsx, kml, kmz, geojson, csv, gpx, shp, dxf }

extension ExportFormatInfo on ExportFormat {
  String get ext => this == ExportFormat.shp ? 'shp.zip' : name;
  String get title => switch (this) {
        ExportFormat.xlsx => 'Excel (таблица полей, урожай, работы)',
        ExportFormat.kml => 'KML (Google Earth)',
        ExportFormat.kmz => 'KMZ (сжатый KML)',
        ExportFormat.geojson => 'GeoJSON (QGIS, веб-карты)',
        ExportFormat.csv => 'CSV (Excel, координаты точек)',
        ExportFormat.gpx => 'GPX (навигаторы)',
        ExportFormat.shp => 'Shapefile (ГИС: QGIS, ArcGIS)',
        ExportFormat.dxf => 'DXF (AutoCAD, метры UTM)',
      };
  String get mime => switch (this) {
        ExportFormat.xlsx => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        ExportFormat.kml => 'application/vnd.google-earth.kml+xml',
        ExportFormat.kmz => 'application/vnd.google-earth.kmz',
        ExportFormat.geojson => 'application/geo+json',
        ExportFormat.csv => 'text/csv',
        ExportFormat.gpx => 'application/gpx+xml',
        ExportFormat.shp => 'application/zip',
        ExportFormat.dxf => 'application/dxf',
      };
}

bool get isDesktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

String _esc(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String _kmlColor(int argb) {
  // KML: aabbggrr
  final r = (argb >> 16) & 0xFF, g = (argb >> 8) & 0xFF, b = argb & 0xFF;
  String h(int v) => v.toRadixString(16).padLeft(2, '0');
  return '${h(b)}${h(g)}${h(r)}';
}

String _coords(List<LatLng> pts) => pts
    .map((p) => '${p.longitude.toStringAsFixed(8)},${p.latitude.toStringAsFixed(8)},0')
    .join(' ');

String toKml(List<FieldRecord> fields) {
  final b = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln('<kml xmlns="http://www.opengis.net/kml/2.2"><Document>')
    ..writeln('<name>Field Measure</name>');
  final groups = <String, List<FieldRecord>>{};
  for (final f in fields) {
    groups.putIfAbsent(f.group, () => []).add(f);
  }
  groups.forEach((g, list) {
    if (g.isNotEmpty) b.writeln('<Folder><name>${_esc(g)}</name>');
    for (final f in list) {
      final c = _kmlColor(f.color);
      final ha = (f.area / 10000).toStringAsFixed(4);
      final per = f.perimeter.toStringAsFixed(1);
      final desc = switch (f.type) {
        MeasureType.area => 'Площадь: $ha га; периметр: $per м. ${f.note}',
        MeasureType.distance => 'Длина: $per м. ${f.note}',
        MeasureType.poi => f.note,
      };
      b
        ..writeln('<Placemark><name>${_esc(f.name)}</name>')
        ..writeln('<description>${_esc(desc)}</description>')
        ..writeln('<Style><LineStyle><color>ff$c</color><width>2</width></LineStyle>'
            '<PolyStyle><color>40$c</color></PolyStyle></Style>')
        ..writeln('<ExtendedData>'
            '<Data name="type"><value>${f.type.name}</value></Data>'
            '<Data name="area_m2"><value>${f.area.toStringAsFixed(1)}</value></Data>'
            '<Data name="length_m"><value>$per</value></Data>'
            '</ExtendedData>');
      switch (f.type) {
        case MeasureType.area:
          String poly(FieldPart p) => '<Polygon><outerBoundaryIs><LinearRing><coordinates>'
              '${_coords([...p.outer, p.outer.first])}</coordinates></LinearRing></outerBoundaryIs>'
              '${p.holes.map((h) => '<innerBoundaryIs><LinearRing><coordinates>${_coords([...h, h.first])}</coordinates></LinearRing></innerBoundaryIs>').join()}'
              '</Polygon>';
          if (f.multiPart) {
            b.writeln('<MultiGeometry>${f.allParts.map(poly).join()}</MultiGeometry>');
          } else {
            b.writeln(poly(FieldPart(f.points, f.holes)));
          }
        case MeasureType.distance:
          b.writeln('<LineString><coordinates>${_coords(f.points)}</coordinates></LineString>');
        case MeasureType.poi:
          b.writeln('<Point><coordinates>${_coords(f.points.take(1).toList())}</coordinates></Point>');
      }
      b.writeln('</Placemark>');
    }
    if (g.isNotEmpty) b.writeln('</Folder>');
  });
  b.writeln('</Document></kml>');
  return b.toString();
}

String toGeoJson(List<FieldRecord> fields) => const JsonEncoder.withIndent(' ').convert({
      'type': 'FeatureCollection',
      'features': fields.map((f) {
        final ring = f.points.map((p) => [p.longitude, p.latitude]).toList();
        List<List<List<double>>> rings(FieldPart p) => [
              for (final r in [p.outer, ...p.holes])
                [...r.map((x) => [x.longitude, x.latitude]), [r.first.longitude, r.first.latitude]]
            ];
        final geom = switch (f.type) {
          MeasureType.area => f.multiPart
              ? {'type': 'MultiPolygon', 'coordinates': f.allParts.map(rings).toList()}
              : {'type': 'Polygon', 'coordinates': rings(FieldPart(f.points, f.holes))},
          MeasureType.distance => {'type': 'LineString', 'coordinates': ring},
          MeasureType.poi => {'type': 'Point', 'coordinates': ring.first},
        };
        return {
          'type': 'Feature',
          'properties': {
            'name': f.name,
            'type': f.type.name,
            'group': f.group,
            'note': f.note,
            'area_m2': double.parse(f.area.toStringAsFixed(1)),
            'area_ha': double.parse((f.area / 10000).toStringAsFixed(4)),
            'length_m': double.parse(f.perimeter.toStringAsFixed(1)),
            'created': f.created.toIso8601String(),
          },
          'geometry': geom,
        };
      }).toList(),
    });

String toCsv(List<FieldRecord> fields) {
  final b = StringBuffer('﻿name;type;group;point;lat;lon;area_m2;length_m\n');
  String q(String s) => '"${s.replaceAll('"', '""')}"';
  for (final f in fields) {
    final pts = [...f.points, ...f.parts.expand((x) => x.outer)];
    for (var i = 0; i < pts.length; i++) {
      final p = pts[i];
      b.writeln('${q(f.name)};${f.type.name};${q(f.group)};${i + 1};'
          '${p.latitude.toStringAsFixed(8)};${p.longitude.toStringAsFixed(8)};'
          '${f.area.toStringAsFixed(1)};${f.perimeter.toStringAsFixed(1)}');
    }
  }
  return b.toString();
}

String toGpx(List<FieldRecord> fields) {
  final b = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln('<gpx version="1.1" creator="Field Measure" xmlns="http://www.topografix.com/GPX/1/1">');
  for (final f in fields.where((f) => f.type == MeasureType.poi)) {
    final p = f.points.first;
    b.writeln('<wpt lat="${p.latitude}" lon="${p.longitude}"><name>${_esc(f.name)}</name>'
        '<desc>${_esc(f.note)}</desc></wpt>');
  }
  for (final f in fields.where((f) => f.type != MeasureType.poi)) {
    final rings = f.type == MeasureType.area
        ? f.allParts.map((p) => [...p.outer, p.outer.first]).toList()
        : [f.points];
    b.writeln('<trk><name>${_esc(f.name)}</name>');
    for (final pts in rings) {
      b.writeln('<trkseg>');
      for (final p in pts) {
        b.writeln('<trkpt lat="${p.latitude}" lon="${p.longitude}"/>');
      }
      b.writeln('</trkseg>');
    }
    b.writeln('</trk>');
  }
  b.writeln('</gpx>');
  return b.toString();
}

List<int> _encode(List<FieldRecord> fields, ExportFormat f) {
  switch (f) {
    case ExportFormat.xlsx:
      return <int>[]; // собирается асинхронно в exportFields
    case ExportFormat.kml:
      return utf8.encode(toKml(fields));
    case ExportFormat.kmz:
      final kml = utf8.encode(toKml(fields));
      final arch = Archive()..addFile(ArchiveFile('doc.kml', kml.length, kml));
      final List<int>? zip = ZipEncoder().encode(arch);
      return zip ?? <int>[];
    case ExportFormat.geojson:
      return utf8.encode(toGeoJson(fields));
    case ExportFormat.csv:
      return utf8.encode(toCsv(fields));
    case ExportFormat.gpx:
      return utf8.encode(toGpx(fields));
    case ExportFormat.shp:
      return shapefileZip(fields);
    case ExportFormat.dxf:
      return dxfBytes(fields).$1;
  }
}

/// На телефоне открывает «Поделиться». На ПК сохраняет в Документы/FieldMeasure
/// и возвращает путь к файлу.
Future<String?> exportFields(List<FieldRecord> fields, ExportFormat fmt) async {
  var base = fields.length == 1
      ? fields.first.name.replaceAll(RegExp(r'[^\w\-а-яА-ЯёЁ ]'), '_')
      : 'fields';
  if (fmt == ExportFormat.dxf) base = '${base}_${dxfBytes(fields).$2}';
  final bytes = fmt == ExportFormat.xlsx ? await fieldsXlsx(fields) : _encode(fields, fmt);

  if (isDesktop) {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}${Platform.pathSeparator}FieldMeasure');
    await dir.create(recursive: true);
    final stamp = DateTime.now().toIso8601String().substring(0, 19).replaceAll(':', '-');
    final file = File('${dir.path}${Platform.pathSeparator}${base}_$stamp.${fmt.ext}');
    await file.writeAsBytes(bytes);
    return file.path;
  }

  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/$base.${fmt.ext}');
  await file.writeAsBytes(bytes);
  await Share.shareXFiles([XFile(file.path, mimeType: fmt.mime)]);
  return null;
}

// ------------------------- ИМПОРТ -------------------------

List<LatLng> _parseKmlCoords(String s) {
  final out = <LatLng>[];
  for (final t in s.trim().split(RegExp(r'\s+'))) {
    final c = t.split(',');
    if (c.length < 2) continue;
    final lon = double.tryParse(c[0]), lat = double.tryParse(c[1]);
    if (lat != null && lon != null) out.add(LatLng(lat, lon));
  }
  return out;
}

List<FieldRecord> parseKml(String kml) {
  final res = <FieldRecord>[];
  final now = DateTime.now();
  var n = 0;
  final pm = RegExp(r'<Placemark[\s\S]*?</Placemark>', caseSensitive: false);
  String? tag(String src, String t) =>
      RegExp('<$t[^>]*>([\\s\\S]*?)</$t>', caseSensitive: false).firstMatch(src)?.group(1);
  for (final m in pm.allMatches(kml)) {
    final s = m.group(0)!;
    var name = (tag(s, 'name') ?? 'Импорт ${++n}').replaceAll(RegExp(r'<!\[CDATA\[|\]\]>'), '').trim();
    final desc = (tag(s, 'description') ?? '').replaceAll(RegExp(r'<!\[CDATA\[|\]\]>'), '').trim();
    MeasureType type;
    String? coords;
    final kmlParts = <FieldPart>[];
    final kmlHoles = <List<LatLng>>[];
    if (RegExp('<Polygon', caseSensitive: false).hasMatch(s)) {
      type = MeasureType.area;
      final polys = RegExp(r'<Polygon[\s\S]*?</Polygon>', caseSensitive: false).allMatches(s).map((m) => m.group(0)!).toList();
      coords = tag(tag(polys.first, 'outerBoundaryIs') ?? polys.first, 'coordinates');
      List<List<LatLng>> innersOf(String poly) => RegExp(r'<innerBoundaryIs[\s\S]*?</innerBoundaryIs>', caseSensitive: false)
          .allMatches(poly)
          .map((m) => _open(_parseKmlCoords(tag(m.group(0)!, 'coordinates') ?? '')))
          .where((h) => h.length >= 3)
          .toList();
      kmlHoles.addAll(innersOf(polys.first));
      for (final poly in polys.skip(1)) {
        final o = _open(_parseKmlCoords(tag(tag(poly, 'outerBoundaryIs') ?? poly, 'coordinates') ?? ''));
        if (o.length >= 3) kmlParts.add(FieldPart(o, innersOf(poly)));
      }
    } else if (RegExp('<LineString', caseSensitive: false).hasMatch(s)) {
      type = MeasureType.distance;
      coords = tag(tag(s, 'LineString') ?? s, 'coordinates');
    } else {
      type = MeasureType.poi;
      coords = tag(s, 'coordinates');
    }
    if (coords == null) continue;
    var pts = _parseKmlCoords(coords);
    if (type == MeasureType.area && pts.length > 3 && pts.first == pts.last) {
      pts = pts.sublist(0, pts.length - 1);
    }
    if (pts.isEmpty) continue;
    if (name.isEmpty) name = 'Импорт ${++n}';
    res.add(FieldRecord(
      id: '${FieldStore.newId()}_${res.length}',
      name: name,
      type: type,
      points: type == MeasureType.poi ? [pts.first] : pts,
      holes: kmlHoles,
      parts: kmlParts,
      note: desc,
      group: 'Импорт',
      created: now,
    ));
  }
  return res;
}

List<LatLng> _open(List<LatLng> r) => (r.length > 3 && r.first == r.last) ? r.sublist(0, r.length - 1) : r;

List<FieldRecord> parseGeoJson(String src) {
  final data = jsonDecode(src);
  final feats = data is Map && data['type'] == 'FeatureCollection'
      ? (data['features'] as List)
      : [data];
  final res = <FieldRecord>[];
  final now = DateTime.now();
  for (final f in feats) {
    if (f is! Map) continue;
    final g = f['geometry'] as Map?;
    final props = (f['properties'] as Map?) ?? {};
    if (g == null) continue;
    LatLng ll(dynamic c) => LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble());
    MeasureType type;
    List<LatLng> pts;
    var extraParts = <FieldPart>[];
    var holesOut = <List<LatLng>>[];
    switch (g['type']) {
      case 'Polygon':
        type = MeasureType.area;
        final rings = (g['coordinates'] as List).cast<List>();
        pts = rings.first.map(ll).toList();
        holesOut = [for (final h in rings.skip(1)) _open(h.map(ll).toList())];
      case 'MultiPolygon':
        type = MeasureType.area;
        final polys = (g['coordinates'] as List).cast<List>();
        pts = (polys.first.first as List).map(ll).toList();
        extraParts = [
          for (final poly in polys.skip(1))
            FieldPart(_open((poly.first as List).map(ll).toList()),
                [for (final h in poly.skip(1)) _open((h as List).map(ll).toList())])
        ];
        holesOut = [for (final h in polys.first.skip(1)) _open((h as List).map(ll).toList())];
      case 'LineString':
        type = MeasureType.distance;
        pts = (g['coordinates'] as List).map(ll).toList();
      case 'Point':
        type = MeasureType.poi;
        pts = [ll(g['coordinates'])];
      default:
        continue;
    }
    if (type == MeasureType.area && pts.length > 3 && pts.first == pts.last) {
      pts.removeLast();
    }
    res.add(FieldRecord(
      id: '${FieldStore.newId()}_${res.length}',
      name: (props['name'] ?? 'Импорт ${res.length + 1}').toString(),
      type: type,
      points: pts,
      holes: holesOut,
      parts: extraParts,
      note: (props['note'] ?? props['description'] ?? '').toString(),
      group: (props['group'] ?? 'Импорт').toString(),
      created: now,
    ));
  }
  return res;
}

/// Выбор файла KML / KMZ / GeoJSON и разбор. Возвращает null, если отменено.
Future<List<FieldRecord>?> pickAndImport() async {
  final XFile? f = await openFile();
  if (f == null) return null;
  final List<int> bytes = await f.readAsBytes();
  final name = f.name.toLowerCase();
  if (name.endsWith('.kmz')) {
    final arch = ZipDecoder().decodeBytes(bytes);
    for (final af in arch.files) {
      if (af.name.toLowerCase().endsWith('.kml')) {
        return parseKml(utf8.decode(af.content as List<int>, allowMalformed: true));
      }
    }
    throw Exception('В KMZ нет файла .kml');
  }
  final text = utf8.decode(bytes, allowMalformed: true);
  if (name.endsWith('.json') || name.endsWith('.geojson') || text.trimLeft().startsWith('{')) {
    return parseGeoJson(text);
  }
  return parseKml(text);
}
