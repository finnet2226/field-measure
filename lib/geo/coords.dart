import 'package:latlong2/latlong.dart';

import 'utm.dart';

String _dms(double v, String pos, String neg) {
  final h = v >= 0 ? pos : neg;
  final a = v.abs();
  final d = a.floor();
  final mf = (a - d) * 60;
  final m = mf.floor();
  final s = (mf - m) * 60;
  return '$d°${m.toString().padLeft(2, '0')}′${s.toStringAsFixed(2).padLeft(5, '0')}″$h';
}

/// 0 — десятичные градусы, 1 — Г°М′С″, 2 — UTM.
String fmtCoord(LatLng p, int format) {
  switch (format) {
    case 1:
      return '${_dms(p.latitude, 'N', 'S')} ${_dms(p.longitude, 'E', 'W')}';
    case 2:
      final u = Utm.fromLatLon(p.latitude, p.longitude);
      return 'UTM ${u.zone}${u.south ? 'S' : 'N'} '
          '${u.easting.toStringAsFixed(1)} E  ${u.northing.toStringAsFixed(1)} N';
    default:
      return '${p.latitude.toStringAsFixed(6)}, ${p.longitude.toStringAsFixed(6)}';
  }
}

/// Пытается разобрать строку как координаты «51.12, 71.43» или «51.12 71.43».
LatLng? parseLatLng(String s) {
  final m = RegExp(r'^\s*(-?\d+(?:[.,]\d+)?)\s*[,; ]\s*(-?\d+(?:[.,]\d+)?)\s*$').firstMatch(s);
  if (m == null) return null;
  final lat = double.tryParse(m.group(1)!.replaceAll(',', '.'));
  final lon = double.tryParse(m.group(2)!.replaceAll(',', '.'));
  if (lat == null || lon == null || lat.abs() > 90 || lon.abs() > 180) return null;
  return LatLng(lat, lon);
}
