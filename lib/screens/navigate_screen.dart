import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../data/storage.dart';
import '../data/units.dart';
import '../geo/compass.dart';
import '../geo/coords.dart';

/// Компас и навигация к точке (метке, углу или центру поля).
class NavigateScreen extends StatefulWidget {
  final LatLng? target;
  final String targetName;
  final AppSettings settings;

  const NavigateScreen({super.key, this.target, this.targetName = '', required this.settings});

  @override
  State<NavigateScreen> createState() => _NavigateScreenState();
}

class _NavigateScreenState extends State<NavigateScreen> {
  final _compass = CompassService();
  StreamSubscription<double>? _cSub;
  StreamSubscription<Position>? _gSub;
  double? _heading; // компас
  Position? _pos;
  String? _error;

  static const _dist = Distance();

  @override
  void initState() {
    super.initState();
    _compass.start();
    _cSub = _compass.stream.listen((h) => setState(() => _heading = h));
    _startGps();
  }

  Future<void> _startGps() async {
    try {
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
      if (p == LocationPermission.denied || p == LocationPermission.deniedForever) {
        setState(() => _error = 'Нет доступа к геолокации');
        return;
      }
      _gSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: 0),
      ).listen((pos) => setState(() => _pos = pos), onError: (e) => setState(() => _error = '$e'));
    } catch (e) {
      setState(() => _error = '$e');
    }
  }

  @override
  void dispose() {
    _cSub?.cancel();
    _gSub?.cancel();
    _compass.dispose();
    super.dispose();
  }

  String _cardinal(double d) {
    const n = ['С', 'СВ', 'В', 'ЮВ', 'Ю', 'ЮЗ', 'З', 'СЗ'];
    return n[((d + 22.5) % 360 ~/ 45)];
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final pos = _pos;
    final me = pos == null ? null : LatLng(pos.latitude, pos.longitude);
    // если компаса нет — используем направление движения по GPS
    double? heading = _heading;
    var headingSrc = 'компас';
    if (heading == null && pos != null && pos.speed > 0.7 && pos.heading >= 0) {
      heading = pos.heading;
      headingSrc = 'направление движения';
    }
    final t = widget.target;
    double? bearing, distance;
    if (t != null && me != null) {
      bearing = (_dist.bearing(me, t) + 360) % 360;
      distance = _dist(me, t);
    }
    final arrowAngle = bearing != null && heading != null
        ? (bearing - heading) * math.pi / 180
        : (heading != null ? -heading * math.pi / 180 : 0.0);

    return Scaffold(
      appBar: AppBar(title: Text(t == null ? 'Компас' : 'К: ${widget.targetName}')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        if (t != null) ...[
          Center(
            child: Text(distance == null ? 'Ожидание GPS…' : fmtLength(distance, s.lengthUnit),
                style: Theme.of(context).textTheme.displaySmall),
          ),
          if (bearing != null)
            Center(child: Text('Азимут на цель: ${bearing.toStringAsFixed(0)}° (${_cardinal(bearing)})')),
          const SizedBox(height: 12),
        ],
        Center(
          child: SizedBox(
            width: 260,
            height: 260,
            child: Stack(alignment: Alignment.center, children: [
              // шкала компаса, повёрнута так, чтобы «С» смотрела на север
              Transform.rotate(
                angle: heading == null ? 0 : -heading * math.pi / 180,
                child: CustomPaint(size: const Size(260, 260), painter: _DialPainter(Theme.of(context).colorScheme.onSurface)),
              ),
              Transform.rotate(
                angle: arrowAngle,
                child: Icon(t == null ? Icons.arrow_upward : Icons.navigation,
                    size: 120, color: t == null ? Colors.red : Theme.of(context).colorScheme.primary),
              ),
            ]),
          ),
        ),
        const SizedBox(height: 12),
        Center(
          child: Text(
            heading == null
                ? 'Нет данных компаса. Начните движение — стрелка будет по направлению движения.'
                : 'Курс: ${heading.toStringAsFixed(0)}° (${_cardinal(heading)}) · $headingSrc',
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 16),
        if (pos != null) ...[
          Text('Я: ${fmtCoord(me!, s.coordFormat)}'),
          Text('Точность ±${pos.accuracy.toStringAsFixed(1)} м · высота ${pos.altitude.toStringAsFixed(0)} м · '
              'скорость ${(pos.speed * 3.6).toStringAsFixed(1)} км/ч'),
        ],
        if (t != null) Text('Цель: ${fmtCoord(t, s.coordFormat)}'),
        const SizedBox(height: 16),
        const Text(
          'Держите телефон горизонтально. Компас показывает магнитный север; '
          'вдали от железа и машин точнее. Для калибровки покрутите телефон «восьмёркой».',
          style: TextStyle(fontSize: 12),
        ),
      ]),
    );
  }
}

class _DialPainter extends CustomPainter {
  final Color color;
  _DialPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2 - 4;
    final p = Paint()
      ..color = color.withValues(alpha: 0.5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawCircle(c, r, p);
    for (var d = 0; d < 360; d += 15) {
      final a = d * math.pi / 180;
      final len = d % 90 == 0 ? 16.0 : (d % 45 == 0 ? 10.0 : 6.0);
      final o = Offset(math.sin(a), -math.cos(a));
      canvas.drawLine(c + o * r, c + o * (r - len), p);
    }
    const labels = {0: 'С', 90: 'В', 180: 'Ю', 270: 'З'};
    labels.forEach((d, t) {
      final a = d * math.pi / 180;
      final tp = TextPainter(
        text: TextSpan(
            text: t,
            style: TextStyle(
                color: d == 0 ? Colors.red : color, fontSize: 20, fontWeight: FontWeight.bold)),
        textDirection: TextDirection.ltr,
      )..layout();
      final pos = c + Offset(math.sin(a), -math.cos(a)) * (r - 32);
      tp.paint(canvas, pos - Offset(tp.width / 2, tp.height / 2));
    });
  }

  @override
  bool shouldRepaint(covariant _DialPainter old) => old.color != color;
}
