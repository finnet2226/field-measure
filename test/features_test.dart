import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:field_measure/data/export.dart';
import 'package:field_measure/data/shapefile.dart';
import 'package:field_measure/data/storage.dart';
import 'package:field_measure/data/units.dart';
import 'package:field_measure/geo/measure.dart';
import 'package:field_measure/geo/split.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

FieldRecord _rec(String name, MeasureType t, List<LatLng> pts) => FieldRecord(
      id: name,
      name: name,
      type: t,
      points: pts,
      created: DateTime(2026, 5, 1),
      group: 'Тест',
      season: '2026',
    );

const _field = [
  LatLng(51.100, 71.400),
  LatLng(51.100, 71.420),
  LatLng(51.112, 71.420),
  LatLng(51.106, 71.410), // вогнутость
  LatLng(51.112, 71.400),
];

void main() {
  test('Загонки: сумма площадей равна площади поля', () {
    final total = Measure.area(_field);
    for (final b in [0.0, 37.0, 90.0, 145.0]) {
      final strips = splitIntoStrips(_field, 36, b);
      expect(strips.length, greaterThan(5));
      final sum = strips.fold<double>(0, (a, s) => a + Measure.area(s));
      expect((sum - total).abs() / total, lessThan(0.002), reason: 'азимут $b');
    }
  });

  test('Единицы', () {
    expect(fmtArea(10000, 'ha'), contains('1.00'));
    expect(fmtArea(4046.8564224, 'ac'), contains('1.00'));
    expect(fmtLength(1609.344, 'mi'), contains('1.00'));
  });

  test('Shapefile: корректные заголовки', () {
    final recs = [
      _rec('Поле 1', MeasureType.area, _field),
      _rec('Дорога', MeasureType.distance, _field.take(3).toList()),
      _rec('Колодец', MeasureType.poi, [_field.first]),
    ];
    final zip = ZipDecoder().decodeBytes(shapefileZip(recs));
    final names = zip.files.map((f) => f.name).toSet();
    for (final b in ['fields_polygons', 'fields_lines', 'fields_points']) {
      for (final e in ['shp', 'shx', 'dbf', 'prj', 'cpg']) {
        expect(names, contains('$b.$e'));
      }
    }
    final shp = Uint8List.fromList(zip.files.firstWhere((f) => f.name == 'fields_polygons.shp').content as List<int>);
    final bd = ByteData.sublistView(shp);
    expect(bd.getInt32(0, Endian.big), 9994);
    expect(bd.getInt32(24, Endian.big) * 2, shp.length);
    expect(bd.getInt32(32, Endian.little), 5);
    final dbf = Uint8List.fromList(zip.files.firstWhere((f) => f.name == 'fields_polygons.dbf').content as List<int>);
    final db = ByteData.sublistView(dbf);
    expect(db.getUint32(4, Endian.little), 1);
    final headLen = db.getUint16(8, Endian.little), recLen = db.getUint16(10, Endian.little);
    expect(dbf.length, headLen + recLen + 1);
  });

  test('DXF и KML формируются', () {
    final recs = [_rec('Поле', MeasureType.area, _field)];
    final (dxf, zone) = dxfBytes(recs);
    expect(zone, 'UTM42N');
    expect(String.fromCharCodes(dxf), contains('POLYLINE'));
    final kml = toKml(recs);
    final back = parseKml(kml);
    expect(back.length, 1);
    expect(back.first.points.length, _field.length);
  });
}
