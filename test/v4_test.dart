import 'package:field_measure/data/crops.dart';
import 'package:field_measure/data/importers.dart';
import 'package:field_measure/data/storage.dart';
import 'package:field_measure/geo/geom_ops.dart';
import 'package:field_measure/geo/measure.dart';
import 'package:field_measure/geo/poly.dart';
import 'package:field_measure/geo/utm.dart';
import 'package:field_measure/gps/position.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

List<LatLng> sq(double lat, double lon, double d) =>
    [LatLng(lat, lon), LatLng(lat, lon + d), LatLng(lat + d, lon + d), LatLng(lat + d, lon)];

void main() {
  test('UTM туда-обратно', () {
    final u = Utm.fromLatLon(43.2389, 76.8897);
    final ll = Utm.toLatLon(u.easting, u.northing, u.zone);
    expect(ll[0], closeTo(43.2389, 1e-7));
    expect(ll[1], closeTo(76.8897, 1e-7));
  });

  test('Объединение соседних полей', () {
    final a = Shape(sq(51.0, 71.0, 0.01));
    final b = Shape(sq(51.0, 71.01, 0.01));
    final u = unionShapes([a, b]);
    expect(u, isNotNull);
    expect((u!.area - (a.area + b.area)).abs() / (a.area + b.area), lessThan(0.002));
    final far = Shape(sq(51.5, 71.5, 0.01));
    expect(unionShapes([a, far]), isNull);
  });

  test('Разрезание линией', () {
    final f = Shape(sq(51.0, 71.0, 0.01));
    final parts = splitByLine(f, [const LatLng(50.99, 71.005), const LatLng(51.02, 71.005)]);
    expect(parts.length, 2);
    expect((sumArea(parts) - f.area).abs() / f.area, lessThan(0.002));
  });

  test('Поворотная полоса', () {
    final f = Shape(sq(51.0, 71.0, 0.01));
    final (work, band) = headland(f, 20);
    expect((sumArea(work) + sumArea(band) - f.area).abs() / f.area, lessThan(0.003));
    expect(sumArea(band), greaterThan(0));
  });

  test('Самопересечение', () {
    final bow = [
      const LatLng(51.0, 71.0),
      const LatLng(51.01, 71.01),
      const LatLng(51.0, 71.01),
      const LatLng(51.01, 71.0),
    ];
    expect(selfIntersections(bow).length, 1);
    expect(selfIntersections(sq(51, 71, 0.01)), isEmpty);
    expect(repair(Shape(bow)).isNotEmpty, true);
  });

  test('Вырез уменьшает площадь', () {
    final r = FieldRecord(
      id: 'x',
      name: 'x',
      points: sq(51.0, 71.0, 0.01),
      holes: [sq(51.002, 71.002, 0.002)],
      created: DateTime(2026),
    );
    expect(r.area, closeTo(r.grossArea - Measure.area(sq(51.002, 71.002, 0.002)), 1));
    expect(pointInField(const LatLng(51.003, 71.003), r.points, r.holes), false);
    expect(pointInField(const LatLng(51.008, 71.008), r.points, r.holes), true);
  });

  test('NMEA GGA + RMC', () {
    final p = NmeaParser('test');
    p.feed(r'$GNRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,230394,003.1,W*6A');
    final f = p.feed(r'$GNGGA,123520,4807.038,N,01131.000,E,4,12,0.9,545.4,M,46.9,M,,*47');
    expect(f, isNotNull);
    expect(f!.lat, closeTo(48.1173, 1e-4));
    expect(f.lon, closeTo(11.5167, 1e-4));
    expect(f.quality, 4);
    expect(f.accuracy, lessThan(0.1));
  });

  test('Импорт CSV и GPX', () {
    final csv = 'name;type;group;point;lat;lon\n"Поле";area;Г;1;51.0;71.0\n"Поле";area;Г;2;51.0;71.01\n"Поле";area;Г;3;51.01;71.01\n';
    final r = parseCsv(csv);
    expect(r.length, 1);
    expect(r.first.type, MeasureType.area);
    final gpx = '<gpx><wpt lat="51.1" lon="71.2"><name>Колодец</name></wpt>'
        '<trk><name>Т</name><trkseg><trkpt lat="51" lon="71"/><trkpt lat="51.01" lon="71.01"/></trkseg></trk></gpx>';
    final g = parseGpx(gpx);
    expect(g.where((e) => e.type == MeasureType.poi).length, 1);
    expect(g.where((e) => e.type == MeasureType.distance).length, 1);
  });

  test('Импорт DXF (LWPOLYLINE в градусах)', () {
    const dxf = '0\nSECTION\n2\nENTITIES\n0\nLWPOLYLINE\n8\nПоля\n70\n1\n10\n71.0\n20\n51.0\n10\n71.01\n20\n51.0\n10\n71.01\n20\n51.01\n0\nENDSEC\n0\nEOF\n';
    final r = parseDxf(dxf);
    expect(r.length, 1);
    expect(r.first.type, MeasureType.area);
    expect(r.first.group, 'Поля');
  });

  test('Севооборот', () {
    final w = rotationWarnings(const [
      MapEntry('2023', 'Подсолнечник'),
      MapEntry('2024', 'Пшеница яровая'),
      MapEntry('2025', 'Подсолнечник'),
    ]);
    expect(w.length, 1);
    final ok = rotationWarnings(const [MapEntry('2024', 'Горох'), MapEntry('2025', 'Пшеница яровая')]);
    expect(ok, isEmpty);
  });

  test('Штриховка внутри поля', () {
    final lines = hatchLines(sq(51.0, 71.0, 0.01), const [], 2);
    expect(lines.length, greaterThan(10));
  });
}
