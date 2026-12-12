import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

/// Результат усреднения: точка и оценка точности (м).
class AveragedFix {
  final LatLng point;
  final double accuracy;
  final int samples;
  AveragedFix(this.point, this.accuracy, this.samples);
}

/// Диалог: собирает GPS-замеры [seconds] секунд и возвращает взвешенное среднее
/// (вес = 1/погрешность²). Можно закончить раньше или отменить.
class GpsAverageDialog extends StatefulWidget {
  final int seconds;
  final double maxAccuracy;
  const GpsAverageDialog({super.key, required this.seconds, required this.maxAccuracy});

  static Future<AveragedFix?> show(BuildContext context, int seconds, double maxAccuracy) =>
      showDialog<AveragedFix>(
        context: context,
        barrierDismissible: false,
        builder: (_) => GpsAverageDialog(seconds: seconds, maxAccuracy: maxAccuracy),
      );

  @override
  State<GpsAverageDialog> createState() => _GpsAverageDialogState();
}

class _GpsAverageDialogState extends State<GpsAverageDialog> {
  final _samples = <Position>[];
  StreamSubscription<Position>? _sub;
  Timer? _timer;
  final _start = DateTime.now();
  double? _lastAcc;

  @override
  void initState() {
    super.initState();
    _sub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: 0),
    ).listen((p) {
      setState(() {
        _lastAcc = p.accuracy;
        if (p.accuracy <= widget.maxAccuracy * 1.5) _samples.add(p);
      });
    });
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (_elapsed >= widget.seconds && _samples.isNotEmpty) {
        _finish();
      } else {
        setState(() {});
      }
    });
  }

  double get _elapsed => DateTime.now().difference(_start).inMilliseconds / 1000;

  AveragedFix? _result() {
    if (_samples.isEmpty) return null;
    var w = 0.0, la = 0.0, lo = 0.0;
    for (final p in _samples) {
      final acc = math.max(p.accuracy, 0.5);
      final k = 1 / (acc * acc);
      w += k;
      la += p.latitude * k;
      lo += p.longitude * k;
    }
    return AveragedFix(LatLng(la / w, lo / w), math.sqrt(1 / w), _samples.length);
  }

  void _finish() {
    _timer?.cancel();
    _sub?.cancel();
    if (mounted) Navigator.pop(context, _result());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = _result();
    return AlertDialog(
      title: const Text('Усреднение GPS'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        LinearProgressIndicator(value: (_elapsed / widget.seconds).clamp(0.0, 1.0)),
        const SizedBox(height: 12),
        Text('Стойте на месте. Замеров: ${_samples.length}'),
        if (_lastAcc != null) Text('Текущая точность: ±${_lastAcc!.toStringAsFixed(1)} м'),
        if (r != null) Text('Оценка после усреднения: ±${r.accuracy.toStringAsFixed(1)} м'),
        if (_samples.isEmpty && _elapsed > widget.seconds)
          const Text('Ждём сигнал нужной точности…'),
      ]),
      actions: [
        TextButton(
          onPressed: () {
            _timer?.cancel();
            _sub?.cancel();
            Navigator.pop(context);
          },
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _samples.isEmpty ? null : _finish,
          child: const Text('Готово'),
        ),
      ],
    );
  }
}
