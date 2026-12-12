import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';

/// Слой карты, сдвинутый на [east]/[north] метров (калибровка снимка или кадастра).
class ShiftedLayer extends StatelessWidget {
  final Widget child;
  final double east, north;
  const ShiftedLayer({super.key, required this.child, required this.east, required this.north});

  @override
  Widget build(BuildContext context) {
    if (east == 0 && north == 0) return child;
    final cam = MapCamera.of(context);
    final mpp = 156543.03392 * math.cos(cam.center.latitude * math.pi / 180) / math.pow(2, cam.zoom);
    final dx = east / mpp, dy = -north / mpp;
    final r = cam.rotationRad;
    final ox = dx * math.cos(r) - dy * math.sin(r);
    final oy = dx * math.sin(r) + dy * math.cos(r);
    return Transform.translate(offset: Offset(ox, oy), child: child);
  }
}
