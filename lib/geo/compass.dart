import 'dart:async';
import 'dart:math' as math;

import 'package:sensors_plus/sensors_plus.dart';

/// Компас из акселерометра и магнитометра (магнитный север, телефон держать горизонтально).
class CompassService {
  StreamSubscription<AccelerometerEvent>? _a;
  StreamSubscription<MagnetometerEvent>? _m;
  List<double>? _acc, _mag;
  double _sx = 0, _sy = 0;
  bool _hasValue = false;
  final _ctrl = StreamController<double>.broadcast();

  /// Направление в градусах 0..360 (0 — север).
  Stream<double> get stream => _ctrl.stream;

  void start() {
    try {
      _a = accelerometerEventStream(samplingPeriod: SensorInterval.uiInterval).listen((e) {
        _acc = [e.x, e.y, e.z];
        _calc();
      }, onError: (_) {}, cancelOnError: true);
      _m = magnetometerEventStream(samplingPeriod: SensorInterval.uiInterval).listen((e) {
        _mag = [e.x, e.y, e.z];
        _calc();
      }, onError: (_) {}, cancelOnError: true);
    } catch (_) {
      // датчиков нет (например, на ПК)
    }
  }

  void _calc() {
    final a = _acc, e = _mag;
    if (a == null || e == null) return;
    var ax = a[0], ay = a[1], az = a[2];
    final ex = e[0], ey = e[1], ez = e[2];
    var hx = ey * az - ez * ay, hy = ez * ax - ex * az, hz = ex * ay - ey * ax;
    final nh = math.sqrt(hx * hx + hy * hy + hz * hz);
    if (nh < 0.1) return;
    hx /= nh;
    hy /= nh;
    hz /= nh;
    final na = math.sqrt(ax * ax + ay * ay + az * az);
    if (na < 0.1) return;
    ax /= na;
    ay /= na;
    az /= na;
    final my = az * hx - ax * hz;
    final az0 = math.atan2(hy, my); // радианы, 0 — север
    // сглаживание по синусу/косинусу, чтобы не прыгало через 0/360
    const k = 0.15;
    if (!_hasValue) {
      _sx = math.cos(az0);
      _sy = math.sin(az0);
      _hasValue = true;
    } else {
      _sx = _sx * (1 - k) + math.cos(az0) * k;
      _sy = _sy * (1 - k) + math.sin(az0) * k;
    }
    final deg = (math.atan2(_sy, _sx) * 180 / math.pi + 360) % 360;
    if (!_ctrl.isClosed) _ctrl.add(deg);
  }

  void dispose() {
    _a?.cancel();
    _m?.cancel();
    _ctrl.close();
  }
}
