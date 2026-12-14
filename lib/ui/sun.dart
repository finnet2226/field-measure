import 'dart:math' as math;

/// Высота Солнца над горизонтом, градусы (точность ~0.5° — достаточно для смены темы).
double solarElevation(DateTime t, double lat, double lon) {
  final u = t.toUtc();
  final n = u.difference(DateTime.utc(u.year, 1, 1)).inDays + 1;
  final b = 2 * math.pi * (n - 81) / 364;
  final eot = 9.87 * math.sin(2 * b) - 7.53 * math.cos(b) - 1.5 * math.sin(b); // минуты
  final decl = 23.44 * math.sin(2 * math.pi * (284 + n) / 365) * math.pi / 180;
  final minutes = u.hour * 60 + u.minute + u.second / 60 + 4 * lon + eot;
  final ha = (minutes / 4 - 180) * math.pi / 180;
  final la = lat * math.pi / 180;
  final s = math.sin(la) * math.sin(decl) + math.cos(la) * math.cos(decl) * math.cos(ha);
  return math.asin(s.clamp(-1.0, 1.0)) * 180 / math.pi;
}

/// Светло ли сейчас: Солнце выше −3° (гражданские сумерки ещё светлые).
bool isDaylight(DateTime t, double lat, double lon) => solarElevation(t, lat, lon) > -3;
