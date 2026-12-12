import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'storage.dart';

String _esc(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

String toKml(List<FieldRecord> fields) {
  final b = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln('<kml xmlns="http://www.opengis.net/kml/2.2"><Document>')
    ..writeln('<name>Field Measure</name>')
    ..writeln('<Style id="f"><LineStyle><color>ff00d7ff</color><width>2</width></LineStyle>'
        '<PolyStyle><color>4000d7ff</color></PolyStyle></Style>');
  for (final f in fields) {
    final ring = [...f.points, f.points.first]
        .map((p) => '${p.longitude.toStringAsFixed(8)},${p.latitude.toStringAsFixed(8)},0')
        .join(' ');
    final ha = (f.area / 10000).toStringAsFixed(4);
    final per = f.perimeter.toStringAsFixed(1);
    final desc = _esc('Площадь: $ha га; периметр: $per м. ${f.note}');
    b
      ..writeln('<Placemark><name>${_esc(f.name)}</name><styleUrl>#f</styleUrl>')
      ..writeln('<description>$desc</description>')
      ..writeln('<ExtendedData>'
          '<Data name="area_m2"><value>${f.area.toStringAsFixed(1)}</value></Data>'
          '<Data name="area_ha"><value>${(f.area / 10000).toStringAsFixed(4)}</value></Data>'
          '<Data name="perimeter_m"><value>${f.perimeter.toStringAsFixed(1)}</value></Data>'
          '</ExtendedData>')
      ..writeln('<Polygon><outerBoundaryIs><LinearRing><coordinates>$ring'
          '</coordinates></LinearRing></outerBoundaryIs></Polygon></Placemark>');
  }
  b.writeln('</Document></kml>');
  return b.toString();
}

String toGeoJson(List<FieldRecord> fields) => const JsonEncoder.withIndent(' ').convert({
      'type': 'FeatureCollection',
      'features': fields
          .map((f) => {
                'type': 'Feature',
                'properties': {
                  'name': f.name,
                  'note': f.note,
                  'area_m2': double.parse(f.area.toStringAsFixed(1)),
                  'area_ha': double.parse((f.area / 10000).toStringAsFixed(4)),
                  'perimeter_m': double.parse(f.perimeter.toStringAsFixed(1)),
                  'created': f.created.toIso8601String(),
                },
                'geometry': {
                  'type': 'Polygon',
                  'coordinates': [
                    [...f.points, f.points.first]
                        .map((p) => [p.longitude, p.latitude])
                        .toList()
                  ],
                },
              })
          .toList(),
    });

bool get isDesktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

/// На телефоне — открывает «Поделиться». На ПК — сохраняет файл в
/// Документы/FieldMeasure и возвращает путь к нему.
Future<String?> shareFields(List<FieldRecord> fields, {required bool kml}) async {
  final base = fields.length == 1
      ? fields.first.name.replaceAll(RegExp(r'[^\w\-а-яА-ЯёЁ ]'), '_')
      : 'fields';
  final ext = kml ? 'kml' : 'geojson';
  final content = kml ? toKml(fields) : toGeoJson(fields);

  if (isDesktop) {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}${Platform.pathSeparator}FieldMeasure');
    await dir.create(recursive: true);
    final stamp = DateTime.now().toIso8601String().substring(0, 19).replaceAll(':', '-');
    final file = File('${dir.path}${Platform.pathSeparator}${base}_$stamp.$ext');
    await file.writeAsString(content);
    return file.path;
  }

  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/$base.$ext');
  await file.writeAsString(content);
  await Share.shareXFiles([
    XFile(file.path,
        mimeType: kml ? 'application/vnd.google-earth.kml+xml' : 'application/geo+json')
  ]);
  return null;
}
