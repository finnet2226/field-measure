import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:latlong2/latlong.dart';

import 'ndvi.dart';

/// Зоны продуктивности по NDVI и карты-задания для дифференцированного внесения.

class ZoneMap {
  final NdviRaster r;
  final Int8List zone; // −1 — вне поля
  final int k;
  final List<double> thresholds; // границы классов NDVI (k−1 штук)
  final List<double> meanNdvi; // по зонам
  final List<double> areaM2; // по зонам
  ZoneMap(this.r, this.zone, this.k, this.thresholds, this.meanNdvi, this.areaM2);

  double get cellM2 {
    final lat = (r.north + r.south) / 2 * math.pi / 180;
    final wm = (r.east - r.west) * 111320 * math.cos(lat) / r.w;
    final hm = (r.north - r.south) * 111320 / r.h;
    return wm * hm;
  }
}

/// Делит поле на [k] зон по NDVI (равные по площади классы) со сглаживанием «шума».
ZoneMap buildZones(NdviRaster r, int k) {
  final vals = <double>[for (final v in r.v) if (!v.isNaN) v]..sort();
  if (vals.length < k * 4) throw NdviError('Слишком мало данных по полю для зонирования');
  final th = [for (var i = 1; i < k; i++) vals[math.min((vals.length * i / k).floor(), vals.length - 1)]];
  var z = Int8List(r.w * r.h);
  for (var i = 0; i < z.length; i++) {
    final v = r.v[i];
    if (v.isNaN) {
      z[i] = -1;
      continue;
    }
    var c = 0;
    while (c < th.length && v >= th[c]) {
      c++;
    }
    z[i] = c;
  }
  // мажоритарный фильтр 3×3, два прохода — убирает одиночные пиксели
  for (var pass = 0; pass < 2; pass++) {
    final out = Int8List.fromList(z);
    for (var y = 0; y < r.h; y++) {
      for (var x = 0; x < r.w; x++) {
        final i = y * r.w + x;
        if (z[i] < 0) continue;
        final cnt = List<int>.filled(k, 0);
        for (var dy = -1; dy <= 1; dy++) {
          for (var dx = -1; dx <= 1; dx++) {
            final xx = x + dx, yy = y + dy;
            if (xx < 0 || yy < 0 || xx >= r.w || yy >= r.h) continue;
            final v = z[yy * r.w + xx];
            if (v >= 0) cnt[v]++;
          }
        }
        var best = z[i], bc = cnt[z[i]];
        for (var c = 0; c < k; c++) {
          if (cnt[c] > bc) {
            bc = cnt[c];
            best = c;
          }
        }
        if (bc >= 5) out[i] = best;
      }
    }
    z = out;
  }
  final sum = List<double>.filled(k, 0), n = List<int>.filled(k, 0);
  for (var i = 0; i < z.length; i++) {
    if (z[i] < 0) continue;
    sum[z[i]] += r.v[i];
    n[z[i]]++;
  }
  final tmp = ZoneMap(r, z, k, th, [], []);
  final cell = tmp.cellM2;
  return ZoneMap(r, z, k, th, [for (var c = 0; c < k; c++) n[c] == 0 ? double.nan : sum[c] / n[c]],
      [for (var c = 0; c < k; c++) n[c] * cell]);
}

/// Прямоугольники зоны (склейка соседних пикселей в строке) — кольца для экспорта.
List<List<LatLng>> zoneRects(ZoneMap m, int zone) {
  final r = m.r;
  final out = <List<LatLng>>[];
  for (var y = 0; y < r.h; y++) {
    var x = 0;
    while (x < r.w) {
      if (m.zone[y * r.w + x] != zone) {
        x++;
        continue;
      }
      final x0 = x;
      while (x < r.w && m.zone[y * r.w + x] == zone) {
        x++;
      }
      final a = r.cellCorner(x0, y), b = r.cellCorner(x, y + 1);
      // по часовой стрелке (для SHP внешнего кольца): СЗ → СВ → ЮВ → ЮЗ
      out.add([a, LatLng(a.latitude, b.longitude), b, LatLng(b.latitude, a.longitude)]);
    }
  }
  return out;
}

/// Нормы по зонам. strategy: 0 — компенсация (слабым больше), 1 — на урожай (сильным больше).
List<double> zoneRates(int k, double base, double spreadPct, int strategy) {
  if (k == 1) return [base];
  return [
    for (var c = 0; c < k; c++)
      base * (1 + (strategy == 0 ? -1 : 1) * spreadPct / 100 * (2 * c / (k - 1) - 1))
  ];
}

const zoneNames3 = ['Слабая', 'Средняя', 'Сильная'];
String zoneName(int k, int c) {
  if (k == 3) return zoneNames3[c];
  if (c == 0) return 'Самая слабая';
  if (c == k - 1) return 'Самая сильная';
  return 'Зона ${c + 1}';
}

// ---------------- SHP ----------------

List<int> _fit(String s, int len) {
  final out = <int>[];
  for (final r in s.runes) {
    final b = utf8.encode(String.fromCharCode(r));
    if (out.length + b.length > len) break;
    out.addAll(b);
  }
  return out;
}

/// ZIP: zones.shp/.shx/.dbf/.prj/.cpg — одна запись на зону (ZONE, NAME, NDVI, RATE, AREA_HA).
List<int> prescriptionShp(ZoneMap m, List<double> rates, String unit) {
  final recs = <(List<List<LatLng>>, List<String>)>[];
  for (var c = 0; c < m.k; c++) {
    final rings = zoneRects(m, c);
    if (rings.isEmpty) continue;
    recs.add((
      rings,
      [
        '${c + 1}',
        zoneName(m.k, c),
        m.meanNdvi[c].isNaN ? '0' : m.meanNdvi[c].toStringAsFixed(3),
        rates[c].toStringAsFixed(2),
        unit,
        (m.areaM2[c] / 10000).toStringAsFixed(3),
      ]
    ));
  }
  const fields = [('ZONE', 'N', 4, 0), ('NAME', 'C', 40, 0), ('NDVI', 'N', 8, 3), ('RATE', 'N', 12, 2), ('UNIT', 'C', 12, 0), ('AREA_HA', 'N', 14, 3)];

  // .shp/.shx
  final contents = <Uint8List>[];
  var xmin = double.infinity, ymin = double.infinity, xmax = -double.infinity, ymax = -double.infinity;
  for (final (rings, _) in recs) {
    final closed = [for (final r in rings) [...r, r.first]];
    final pts = closed.expand((e) => e).toList();
    var bx0 = double.infinity, by0 = double.infinity, bx1 = -double.infinity, by1 = -double.infinity;
    for (final p in pts) {
      bx0 = math.min(bx0, p.longitude);
      bx1 = math.max(bx1, p.longitude);
      by0 = math.min(by0, p.latitude);
      by1 = math.max(by1, p.latitude);
    }
    xmin = math.min(xmin, bx0);
    xmax = math.max(xmax, bx1);
    ymin = math.min(ymin, by0);
    ymax = math.max(ymax, by1);
    final c = ByteData(44 + 4 * closed.length + 16 * pts.length);
    c.setInt32(0, 5, Endian.little);
    c.setFloat64(4, bx0, Endian.little);
    c.setFloat64(12, by0, Endian.little);
    c.setFloat64(20, bx1, Endian.little);
    c.setFloat64(28, by1, Endian.little);
    c.setInt32(36, closed.length, Endian.little);
    c.setInt32(40, pts.length, Endian.little);
    var start = 0;
    for (var i = 0; i < closed.length; i++) {
      c.setInt32(44 + 4 * i, start, Endian.little);
      start += closed[i].length;
    }
    var o = 44 + 4 * closed.length;
    for (final p in pts) {
      c.setFloat64(o, p.longitude, Endian.little);
      c.setFloat64(o + 8, p.latitude, Endian.little);
      o += 16;
    }
    contents.add(c.buffer.asUint8List());
  }
  if (recs.isEmpty) {
    xmin = 0.0;
    ymin = 0.0;
    xmax = 0.0;
    ymax = 0.0;
  }
  Uint8List header(int words) {
    final h = ByteData(100);
    h.setInt32(0, 9994, Endian.big);
    h.setInt32(24, words, Endian.big);
    h.setInt32(28, 1000, Endian.little);
    h.setInt32(32, 5, Endian.little);
    h.setFloat64(36, xmin, Endian.little);
    h.setFloat64(44, ymin, Endian.little);
    h.setFloat64(52, xmax, Endian.little);
    h.setFloat64(60, ymax, Endian.little);
    return h.buffer.asUint8List();
  }

  final shpLen = 100 + contents.fold<int>(0, (a, c) => a + 8 + c.length);
  final shp = BytesBuilder()..add(header(shpLen ~/ 2));
  final shx = BytesBuilder()..add(header((100 + 8 * contents.length) ~/ 2));
  var off = 100;
  for (var i = 0; i < contents.length; i++) {
    shp.add((ByteData(8)
          ..setInt32(0, i + 1, Endian.big)
          ..setInt32(4, contents[i].length ~/ 2, Endian.big))
        .buffer
        .asUint8List());
    shp.add(contents[i]);
    shx.add((ByteData(8)
          ..setInt32(0, off ~/ 2, Endian.big)
          ..setInt32(4, contents[i].length ~/ 2, Endian.big))
        .buffer
        .asUint8List());
    off += 8 + contents[i].length;
  }

  // .dbf
  final recLen = 1 + fields.fold<int>(0, (a, f) => a + f.$3);
  final dbf = BytesBuilder();
  final h = ByteData(32);
  final now = DateTime.now();
  h.setUint8(0, 3);
  h.setUint8(1, now.year - 1900);
  h.setUint8(2, now.month);
  h.setUint8(3, now.day);
  h.setUint32(4, recs.length, Endian.little);
  h.setUint16(8, 32 + 32 * fields.length + 1, Endian.little);
  h.setUint16(10, recLen, Endian.little);
  dbf.add(h.buffer.asUint8List());
  for (final f in fields) {
    final d = Uint8List(32);
    final nb = ascii.encode(f.$1);
    d.setRange(0, nb.length, nb);
    d[11] = f.$2.codeUnitAt(0);
    d[16] = f.$3;
    d[17] = f.$4;
    dbf.add(d);
  }
  dbf.addByte(0x0D);
  for (final (_, vals) in recs) {
    dbf.addByte(0x20);
    for (var i = 0; i < fields.length; i++) {
      final f = fields[i];
      final cell = Uint8List(f.$3)..fillRange(0, f.$3, 0x20);
      if (f.$2 == 'C') {
        final b = _fit(vals[i], f.$3);
        cell.setRange(0, b.length, b);
      } else {
        final s = vals[i].length > f.$3 ? vals[i].substring(0, f.$3) : vals[i];
        final b = ascii.encode(s);
        cell.setRange(f.$3 - b.length, f.$3, b);
      }
      dbf.add(cell);
    }
  }
  dbf.addByte(0x1A);

  const prj = 'GEOGCS["GCS_WGS_1984",DATUM["D_WGS_1984",SPHEROID["WGS_1984",6378137.0,298.257223563]],'
      'PRIMEM["Greenwich",0.0],UNIT["Degree",0.0174532925199433]]';
  final arch = Archive();
  void add(String n, List<int> d) => arch.addFile(ArchiveFile(n, d.length, d));
  add('zones.shp', shp.toBytes());
  add('zones.shx', shx.toBytes());
  add('zones.dbf', dbf.toBytes());
  add('zones.prj', utf8.encode(prj));
  add('zones.cpg', utf8.encode('UTF-8'));
  return ZipEncoder().encode(arch) ?? <int>[];
}

// ---------------- ISOXML ----------------

String _x(String s) =>
    s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

/// ISO 11783-10 (ISOXML) TASKDATA с зонами внесения. [liquid] — л/га (иначе кг/га).
List<int> prescriptionIsoxml(ZoneMap m, List<double> rates, String fieldName, List<LatLng> boundary, bool liquid) {
  final b = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln('<ISO11783_TaskData VersionMajor="3" VersionMinor="3" ManagementSoftwareManufacturer="KFH Osyonov" '
        'ManagementSoftwareVersion="4.4" DataTransferOrigin="1">')
    ..writeln('<CTR A="CTR1" B="${_x(fieldName)}"/>');
  final area = m.areaM2.fold<double>(0, (a, v) => a + v).round();
  b.writeln('<PFD A="PFD1" C="${_x(fieldName)}" D="$area" E="CTR1">');
  b.writeln('<PLN A="1" C="${_x(fieldName)}"><LSG A="1">');
  for (final p in [...boundary, boundary.first]) {
    b.writeln('<PNT A="2" C="${p.latitude.toStringAsFixed(9)}" D="${p.longitude.toStringAsFixed(9)}"/>');
  }
  b.writeln('</LSG></PLN></PFD>');
  // DDI 0001 — объём/площадь (мм³/м²), 0006 — масса/площадь (мг/м²); 1 л/га = 1 кг/га = 100 ед.
  final ddi = liquid ? '0001' : '0006';
  b.writeln('<TSK A="TSK1" B="${_x(fieldName)} — дифф. внесение" C="CTR1" E="PFD1" G="1" I="1">');
  for (var c = 0; c < m.k; c++) {
    final rects = zoneRects(m, c);
    if (rects.isEmpty) continue;
    b.writeln('<TZN A="${c + 1}" B="${_x(zoneName(m.k, c))}">');
    b.writeln('<PDV A="$ddi" B="${(rates[c] * 100).round()}"/>');
    for (final r in rects) {
      b.writeln('<PLN A="2"><LSG A="1">');
      for (final p in [...r.reversed, r.last]) {
        b.writeln('<PNT A="2" C="${p.latitude.toStringAsFixed(9)}" D="${p.longitude.toStringAsFixed(9)}"/>');
      }
      b.writeln('</LSG></PLN>');
    }
    b.writeln('</TZN>');
  }
  b.writeln('</TSK>');
  b.writeln('</ISO11783_TaskData>');
  final data = utf8.encode(b.toString());
  final arch = Archive()..addFile(ArchiveFile('TASKDATA/TASKDATA.XML', data.length, data));
  return ZipEncoder().encode(arch) ?? <int>[];
}
