import 'dart:math' as math;

import 'package:field_measure/geo/measure.dart';
import 'package:field_measure/geo/utm.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

/// Точная площадь «трапеции» между параллелями на эллипсоиде WGS84.
double exactRect(double lat1, double lat2, double dLon) {
  const a = 6378137.0, f = 1 / 298.257223563;
  final e2 = f * (2 - f), e = math.sqrt(e2);
  double q(double phi) {
    final s = math.sin(phi);
    return (1 - e2) * (s / (1 - e2 * s * s) - 1 / (2 * e) * math.log((1 - e * s) / (1 + e * s)));
  }

  return a * a / 2 * (q(lat2 * math.pi / 180) - q(lat1 * math.pi / 180)).abs() * dLon * math.pi / 180;
}

void main() {
  test('UTM: Эйфелева башня', () {
    final u = Utm.fromLatLon(48.85826, 2.294516);
    expect(u.zone, 31);
    expect(u.easting, closeTo(448253.0, 1));
    expect(u.northing, closeTo(5411939.3, 1));
  });

  test('Площадь совпадает с точной формулой эллипсоида', () {
    for (final c in [
      [51.1, 71.4, 0.02],
      [43.2, 77.9, 0.05],
      [55.7, 37.6, 0.01],
    ]) {
      final lat = c[0], lon = c[1], d = c[2];
      final pts = <LatLng>[
        for (var i = 0; i <= 20; i++) LatLng(lat, lon + d * i / 20),
        for (var i = 0; i <= 20; i++) LatLng(lat + d, lon + d - d * i / 20),
      ];
      final ex = exactRect(lat, lat + d, d);
      expect((Measure.area(pts) - ex).abs() / ex, lessThan(1e-5));
    }
  });

  test('Периметр квадрата ~1 км', () {
    const p = [LatLng(50, 70), LatLng(50, 70.01), LatLng(50.01, 70.01), LatLng(50.01, 70)];
    expect(Measure.length(p), greaterThan(3000));
  });
}
