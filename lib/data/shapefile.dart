import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:latlong2/latlong.dart';

import '../geo/utm.dart';
import 'storage.dart';

// ======================= ESRI Shapefile =======================

const _prjWgs84 =
    'GEOGCS["GCS_WGS_1984",DATUM["D_WGS_1984",SPHEROID["WGS_1984",6378137.0,298.257223563]],'
    'PRIMEM["Greenwich",0.0],UNIT["Degree",0.0174532925199433]]';

class _Field {
  final String name;
  final String type; // 'C' или 'N'
  final int len, dec;
  const _Field(this.name, this.type, this.len, [this.dec = 0]);
}

const _fields = [
  _Field('NAME', 'C', 100),
  _Field('GROUP', 'C', 60),
  _Field('SEASON', 'C', 20),
  _Field('AREA_HA', 'N', 16, 4),
  _Field('AREA_M2', 'N', 16, 1),
  _Field('LENGTH_M', 'N', 16, 1),
  _Field('NOTE', 'C', 254),
  _Field('ARCHIVED', 'C', 1),
];

List<String> _values(FieldRecord f) => [
      f.name,
      f.group,
      f.season,
      (f.area / 10000).toStringAsFixed(4),
      f.area.toStringAsFixed(1),
      f.perimeter.toStringAsFixed(1),
      f.note.replaceAll('\n', ' '),
      f.archived ? 'Y' : 'N',
    ];

/// UTF-8 с обрезкой по границе символа.
List<int> _fit(String s, int len) {
  final out = <int>[];
  for (final r in s.runes) {
    final b = utf8.encode(String.fromCharCode(r));
    if (out.length + b.length > len) break;
    out.addAll(b);
  }
  return out;
}

Uint8List _dbf(List<FieldRecord> recs) {
  final recLen = 1 + _fields.fold<int>(0, (a, f) => a + f.len);
  final headLen = 32 + 32 * _fields.length + 1;
  final bd = BytesBuilder();
  final h = ByteData(32);
  final now = DateTime.now();
  h.setUint8(0, 0x03);
  h.setUint8(1, now.year - 1900);
  h.setUint8(2, now.month);
  h.setUint8(3, now.day);
  h.setUint32(4, recs.length, Endian.little);
  h.setUint16(8, headLen, Endian.little);
  h.setUint16(10, recLen, Endian.little);
  bd.add(h.buffer.asUint8List());
  for (final f in _fields) {
    final d = Uint8List(32);
    final nb = ascii.encode(f.name);
    d.setRange(0, nb.length, nb);
    d[11] = f.type.codeUnitAt(0);
    d[16] = f.len;
    d[17] = f.dec;
    bd.add(d);
  }
  bd.addByte(0x0D);
  for (final r in recs) {
    bd.addByte(0x20);
    final vals = _values(r);
    for (var i = 0; i < _fields.length; i++) {
      final f = _fields[i];
      final cell = Uint8List(f.len)..fillRange(0, f.len, 0x20);
      if (f.type == 'C') {
        final b = _fit(vals[i], f.len);
        cell.setRange(0, b.length, b);
      } else {
        final b = ascii.encode(vals[i].length > f.len ? vals[i].substring(0, f.len) : vals[i]);
        cell.setRange(f.len - b.length, f.len, b);
      }
      bd.add(cell);
    }
  }
  bd.addByte(0x1A);
  return bd.toBytes();
}

class _Shp {
  final Uint8List shp, shx;
  _Shp(this.shp, this.shx);
}

/// shapeType: 1 точки, 3 линии, 5 полигоны. Координаты — долгота/широта.
_Shp _shp(List<FieldRecord> recs, int shapeType) {
  final contents = <Uint8List>[];
  var xmin = double.infinity, ymin = double.infinity, xmax = -double.infinity, ymax = -double.infinity;
  for (final r in recs) {
    // кольца записи: для полигонов — внешние по часовой, вырезы против часовой; все замкнуты
    List<List<double>> ring(List<LatLng> l, {required bool clockwise}) {
      var pts = l.map((p) => [p.longitude, p.latitude]).toList();
      var sa = 0.0;
      for (var i = 0; i < pts.length; i++) {
        final a = pts[i], b = pts[(i + 1) % pts.length];
        sa += a[0] * b[1] - b[0] * a[1];
      }
      if ((sa > 0) == clockwise) pts = pts.reversed.toList();
      return [...pts, pts.first];
    }

    final List<List<List<double>>> rings = shapeType == 5
        ? [
            for (final part in r.allParts) ...[
              ring(part.outer, clockwise: true),
              for (final h in part.holes) ring(h, clockwise: false),
            ]
          ]
        : [r.points.map((p) => [p.longitude, p.latitude]).toList()];
    final pts = rings.expand((e) => e).toList();
    for (final p in pts) {
      xmin = math.min(xmin, p[0]);
      xmax = math.max(xmax, p[0]);
      ymin = math.min(ymin, p[1]);
      ymax = math.max(ymax, p[1]);
    }
    if (shapeType == 1) {
      final c = ByteData(20);
      c.setInt32(0, 1, Endian.little);
      c.setFloat64(4, pts.first[0], Endian.little);
      c.setFloat64(12, pts.first[1], Endian.little);
      contents.add(c.buffer.asUint8List());
    } else {
      final nParts = rings.length;
      final c = ByteData(44 + 4 * nParts + 16 * pts.length);
      c.setInt32(0, shapeType, Endian.little);
      var bx0 = double.infinity, by0 = double.infinity, bx1 = -double.infinity, by1 = -double.infinity;
      for (final p in pts) {
        bx0 = math.min(bx0, p[0]);
        bx1 = math.max(bx1, p[0]);
        by0 = math.min(by0, p[1]);
        by1 = math.max(by1, p[1]);
      }
      c.setFloat64(4, bx0, Endian.little);
      c.setFloat64(12, by0, Endian.little);
      c.setFloat64(20, bx1, Endian.little);
      c.setFloat64(28, by1, Endian.little);
      c.setInt32(36, nParts, Endian.little);
      c.setInt32(40, pts.length, Endian.little);
      var start = 0;
      for (var k = 0; k < nParts; k++) {
        c.setInt32(44 + 4 * k, start, Endian.little);
        start += rings[k].length;
      }
      var o = 44 + 4 * nParts;
      for (final p in pts) {
        c.setFloat64(o, p[0], Endian.little);
        c.setFloat64(o + 8, p[1], Endian.little);
        o += 16;
      }
      contents.add(c.buffer.asUint8List());
    }
  }
  if (recs.isEmpty) {
    xmin = 0.0;
    ymin = 0.0;
    xmax = 0.0;
    ymax = 0.0;
  }

  Uint8List header(int lengthWords) {
    final h = ByteData(100);
    h.setInt32(0, 9994, Endian.big);
    h.setInt32(24, lengthWords, Endian.big);
    h.setInt32(28, 1000, Endian.little);
    h.setInt32(32, shapeType, Endian.little);
    h.setFloat64(36, xmin, Endian.little);
    h.setFloat64(44, ymin, Endian.little);
    h.setFloat64(52, xmax, Endian.little);
    h.setFloat64(60, ymax, Endian.little);
    return h.buffer.asUint8List();
  }

  final shpLen = 100 + contents.fold<int>(0, (a, c) => a + 8 + c.length);
  final shp = BytesBuilder()..add(header(shpLen ~/ 2));
  final shx = BytesBuilder()..add(header((100 + 8 * contents.length) ~/ 2));
  var offset = 100;
  for (var i = 0; i < contents.length; i++) {
    final rh = ByteData(8)
      ..setInt32(0, i + 1, Endian.big)
      ..setInt32(4, contents[i].length ~/ 2, Endian.big);
    shp
      ..add(rh.buffer.asUint8List())
      ..add(contents[i]);
    final ix = ByteData(8)
      ..setInt32(0, offset ~/ 2, Endian.big)
      ..setInt32(4, contents[i].length ~/ 2, Endian.big);
    shx.add(ix.buffer.asUint8List());
    offset += 8 + contents[i].length;
  }
  return _Shp(shp.toBytes(), shx.toBytes());
}

/// ZIP с отдельными наборами для полигонов, линий и точек (.shp .shx .dbf .prj .cpg).
List<int> shapefileZip(List<FieldRecord> recs) {
  final arch = Archive();
  void add(String name, List<int> data) => arch.addFile(ArchiveFile(name, data.length, data));
  for (final (type, code, base) in [
    (MeasureType.area, 5, 'fields_polygons'),
    (MeasureType.distance, 3, 'fields_lines'),
    (MeasureType.poi, 1, 'fields_points'),
  ]) {
    final rs = recs.where((r) => r.type == type && r.points.isNotEmpty).toList();
    if (rs.isEmpty) continue;
    final s = _shp(rs, code);
    add('$base.shp', s.shp);
    add('$base.shx', s.shx);
    add('$base.dbf', _dbf(rs));
    add('$base.prj', utf8.encode(_prjWgs84));
    add('$base.cpg', utf8.encode('UTF-8'));
  }
  final List<int>? z = ZipEncoder().encode(arch);
  return z ?? <int>[];
}

// ======================= DXF (AutoCAD R12, метры UTM) =======================

List<int> _cp1251(String s) {
  final out = <int>[];
  for (final c in s.runes) {
    if (c < 0x80) {
      out.add(c);
    } else if (c >= 0x410 && c <= 0x44F) {
      out.add(c - 0x410 + 0xC0);
    } else if (c == 0x401) {
      out.add(0xA8);
    } else if (c == 0x451) {
      out.add(0xB8);
    } else if (c == 0x406) {
      out.add(0xB2); // І
    } else if (c == 0x456) {
      out.add(0xB3); // і
    } else {
      out.add(0x3F);
    }
  }
  return out;
}

String _layerName(String g) {
  final t = g.trim().isEmpty ? 'FIELDS' : g.trim();
  final latin = t.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');
  return latin.replaceAll('_', '').isEmpty ? 'FIELDS_${g.hashCode.toUnsigned(16)}' : latin;
}

/// Возвращает (данные, UTM-зона). Тексты — в кодировке Windows-1251.
(List<int>, String) dxfBytes(List<FieldRecord> recs) {
  final all = recs.expand((r) => r.points).toList();
  final lon = all.isEmpty ? 0.0 : all.map((p) => p.longitude).reduce((a, b) => a + b) / all.length;
  final lat = all.isEmpty ? 0.0 : all.map((p) => p.latitude).reduce((a, b) => a + b) / all.length;
  final zone = Utm.zoneFor(lon);
  final south = lat < 0;
  final b = StringBuffer();
  void g(int code, Object v) => b.write('$code\r\n$v\r\n');
  String f(double v) => v.toStringAsFixed(3);

  g(0, 'SECTION');
  g(2, 'HEADER');
  g(9, r'$ACADVER');
  g(1, 'AC1009');
  g(9, r'$DWGCODEPAGE');
  g(3, 'ANSI_1251');
  g(9, r'$INSUNITS');
  g(70, 6);
  g(0, 'ENDSEC');
  g(0, 'SECTION');
  g(2, 'ENTITIES');
  for (final r in recs) {
    if (r.points.isEmpty) continue;
    final layer = _layerName(r.group);
    final xy = r.points.map((p) => Utm.fromLatLon(p.latitude, p.longitude, zone: zone)).toList();
    // дополнительные части и вырезы — отдельными замкнутыми полилиниями
    if (r.type == MeasureType.area) {
      for (final ringPts in [...r.holes, for (final part in r.parts) ...[part.outer, ...part.holes]]) {
        g(0, 'POLYLINE');
        g(8, layer);
        g(66, 1);
        g(10, '0.0');
        g(20, '0.0');
        g(30, '0.0');
        g(70, 1);
        for (final p in ringPts) {
          final u = Utm.fromLatLon(p.latitude, p.longitude, zone: zone);
          g(0, 'VERTEX');
          g(8, layer);
          g(10, f(u.easting));
          g(20, f(u.northing));
          g(30, '0.0');
        }
        g(0, 'SEQEND');
        g(8, layer);
      }
    }
    final color = 1 + (r.color.abs() % 7);
    if (r.type == MeasureType.poi) {
      g(0, 'POINT');
      g(8, layer);
      g(62, color);
      g(10, f(xy.first.easting));
      g(20, f(xy.first.northing));
      g(30, '0.0');
    } else {
      g(0, 'POLYLINE');
      g(8, layer);
      g(62, color);
      g(66, 1);
      g(10, '0.0');
      g(20, '0.0');
      g(30, '0.0');
      g(70, r.type == MeasureType.area ? 1 : 0);
      for (final u in xy) {
        g(0, 'VERTEX');
        g(8, layer);
        g(10, f(u.easting));
        g(20, f(u.northing));
        g(30, '0.0');
      }
      g(0, 'SEQEND');
      g(8, layer);
    }
    // подпись в центре
    var cx = 0.0, cy = 0.0;
    for (final u in xy) {
      cx += u.easting;
      cy += u.northing;
    }
    cx /= xy.length;
    cy /= xy.length;
    final label = r.type == MeasureType.area
        ? '${r.name} ${(r.area / 10000).toStringAsFixed(2)} ha'
        : r.name;
    g(0, 'TEXT');
    g(8, layer);
    g(10, f(cx));
    g(20, f(cy));
    g(30, '0.0');
    g(40, '5.0');
    g(1, label.replaceAll('\n', ' '));
  }
  g(0, 'ENDSEC');
  g(0, 'EOF');
  return (_cp1251(b.toString()), 'UTM$zone${south ? 'S' : 'N'}');
}
