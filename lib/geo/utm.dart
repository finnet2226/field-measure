import 'dart:math' as math;

/// Прямое преобразование WGS84 -> UTM (ряды Крюгера, точность ~мм).
class Utm {
  final double easting;
  final double northing;
  final int zone;
  final bool south;

  /// Масштабный коэффициент в точке (для поправки площади).
  final double scale;

  const Utm(this.easting, this.northing, this.zone, this.south, this.scale);

  /// EPSG-код зоны (326xx — север, 327xx — юг).
  int get epsg => (south ? 32700 : 32600) + zone;

  static const double _a = 6378137.0;
  static const double _f = 1 / 298.257223563;
  static const double _k0 = 0.9996;
  static final double _n = _f / (2 - _f);
  static final double _bigA =
      _a / (1 + _n) * (1 + _n * _n / 4 + _n * _n * _n * _n / 64);
  static final List<double> _alpha = [
    _n / 2 - 2 * _n * _n / 3 + 5 * _n * _n * _n / 16,
    13 * _n * _n / 48 - 3 * _n * _n * _n / 5,
    61 * _n * _n * _n / 240,
  ];
  static final double _c = 2 * math.sqrt(_n) / (1 + _n);

  static int zoneFor(double lon) {
    final z = ((lon + 180) / 6).floor() + 1;
    return z.clamp(1, 60);
  }

  static double _atanh(double x) => 0.5 * math.log((1 + x) / (1 - x));
  static double _sinh(double x) => (math.exp(x) - math.exp(-x)) / 2;
  static double _cosh(double x) => (math.exp(x) + math.exp(-x)) / 2;

  static final List<double> _beta = [
    _n / 2 - 2 * _n * _n / 3 + 37 * _n * _n * _n / 96,
    _n * _n / 48 + _n * _n * _n / 15,
    17 * _n * _n * _n / 480,
  ];
  static final List<double> _delta = [
    2 * _n - 2 * _n * _n / 3 - 2 * _n * _n * _n,
    7 * _n * _n / 3 - 8 * _n * _n * _n / 5,
    56 * _n * _n * _n / 15,
  ];

  /// Обратное преобразование UTM → [широта, долгота] (точность < 1 мм).
  static List<double> toLatLon(double easting, double northing, int zone, {bool south = false}) {
    final n = south ? northing - 10000000 : northing;
    final xi = n / (_k0 * _bigA);
    final eta = (easting - 500000) / (_k0 * _bigA);
    var xp = xi, ep = eta;
    for (var j = 1; j <= 3; j++) {
      final b = _beta[j - 1];
      xp -= b * math.sin(2 * j * xi) * _cosh(2 * j * eta);
      ep -= b * math.cos(2 * j * xi) * _sinh(2 * j * eta);
    }
    final chi = math.asin(math.sin(xp) / _cosh(ep));
    var phi = chi;
    for (var j = 1; j <= 3; j++) {
      phi += _delta[j - 1] * math.sin(2 * j * chi);
    }
    final lam = math.atan2(_sinh(ep), math.cos(xp));
    return [phi * 180 / math.pi, zone * 6 - 183 + lam * 180 / math.pi];
  }

  static Utm fromLatLon(double lat, double lon, {int? zone}) {
    final z = zone ?? zoneFor(lon);
    final lam = (lon - (z * 6 - 183)) * math.pi / 180;
    final phi = lat * math.pi / 180;
    final t = _sinh(_atanh(math.sin(phi)) - _c * _atanh(_c * math.sin(phi)));
    final xi0 = math.atan2(t, math.cos(lam));
    final eta0 = _atanh(math.sin(lam) / math.sqrt(1 + t * t));
    var xi = xi0, eta = eta0, sigma = 1.0, tau = 0.0;
    for (var j = 1; j <= 3; j++) {
      final aj = _alpha[j - 1];
      xi += aj * math.sin(2 * j * xi0) * _cosh(2 * j * eta0);
      eta += aj * math.cos(2 * j * xi0) * _sinh(2 * j * eta0);
      sigma += 2 * j * aj * math.cos(2 * j * xi0) * _cosh(2 * j * eta0);
      tau += 2 * j * aj * math.sin(2 * j * xi0) * _sinh(2 * j * eta0);
    }
    final e = 500000 + _k0 * _bigA * eta;
    var n = _k0 * _bigA * xi;
    final south = lat < 0;
    if (south) n += 10000000;
    final tp = (1 - _n) / (1 + _n) * math.tan(phi);
    final k = _k0 *
        _bigA /
        _a *
        math.sqrt((1 + tp * tp) *
            (sigma * sigma + tau * tau) /
            (t * t + math.cos(lam) * math.cos(lam)));
    return Utm(e, n, z, south, k);
  }
}
