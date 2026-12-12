import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
// ignore: implementation_imports
import 'package:flutter_map/src/map/inherited_model.dart';
import 'package:latlong2/latlong.dart';

/// Слой карты, сдвинутый на [east]/[north] метров (калибровка снимка или кадастра).
///
/// Сдвигается не картинка, а «камера» слоя: слой рисуется так, будто центр карты
/// смещён в обратную сторону. Поэтому тайлы подгружаются под новую область
/// и по краям экрана не остаётся пустых полос.
class ShiftedLayer extends StatelessWidget {
  final Widget child;
  final double east, north;
  const ShiftedLayer({super.key, required this.child, required this.east, required this.north});

  static LatLng shift(LatLng p, double east, double north) {
    final lat = p.latitude + north / 111320.0;
    final lon = p.longitude + east / (111320.0 * math.cos(p.latitude * math.pi / 180));
    return LatLng(lat.clamp(-85.0, 85.0), lon);
  }

  @override
  Widget build(BuildContext context) {
    if (east == 0 && north == 0) return child;
    final cam = MapCamera.of(context);
    final shifted = cam.withPosition(center: shift(cam.center, -east, -north));
    return MapInheritedModel(
      camera: shifted,
      controller: MapController.of(context),
      options: MapOptions.of(context),
      child: child,
    );
  }
}
