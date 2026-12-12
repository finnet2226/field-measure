import 'package:latlong2/latlong.dart';

import 'utm.dart';

class Measure {
  static const Distance _dist = Distance(); // Винсенти на WGS84

  /// Площадь полигона в м² (эллипсоид WGS84, через UTM + поправку масштаба).
  static double area(List<LatLng> pts) {
    if (pts.length < 3) return 0;
    var cLat = 0.0, cLon = 0.0;
    for (final p in pts) {
      cLat += p.latitude;
      cLon += p.longitude;
    }
    cLat /= pts.length;
    cLon /= pts.length;
    final zone = Utm.zoneFor(cLon);
    final xy = pts
        .map((p) => Utm.fromLatLon(p.latitude, p.longitude, zone: zone))
        .toList();
    var s = 0.0;
    for (var i = 0; i < xy.length; i++) {
      final a = xy[i], b = xy[(i + 1) % xy.length];
      s += a.easting * b.northing - b.easting * a.northing;
    }
    final k = Utm.fromLatLon(cLat, cLon, zone: zone).scale;
    return s.abs() / 2 / (k * k);
  }

  /// Длина ломаной в метрах; closed=true — замкнутый контур.
  static double length(List<LatLng> pts, {bool closed = true}) {
    if (pts.length < 2) return 0;
    var d = 0.0;
    for (var i = 0; i < pts.length - 1; i++) {
      d += _dist(pts[i], pts[i + 1]);
    }
    if (closed && pts.length > 2) d += _dist(pts.last, pts.first);
    return d;
  }

  static String formatArea(double m2) {
    final ha = m2 / 10000;
    final sotki = m2 / 100;
    if (m2 < 10000) {
      return '${m2.toStringAsFixed(0)} м² · ${sotki.toStringAsFixed(2)} сот.';
    }
    return '${ha.toStringAsFixed(3)} га · ${sotki.toStringAsFixed(1)} сот.';
  }

  static String formatLength(double m) =>
      m < 1000 ? '${m.toStringAsFixed(1)} м' : '${(m / 1000).toStringAsFixed(3)} км';
}
