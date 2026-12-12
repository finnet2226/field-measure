import 'dart:convert';

import 'package:latlong2/latlong.dart';

import '../map/tiles.dart' show sharedClient;

/// Погода по полю: прогноз Open-Meteo (бесплатно, без ключа) и сумма температур за сезон.

class WeatherHour {
  final DateTime t;
  final double temp, hum, precip, wind, gust;
  final int code;
  WeatherHour(this.t, this.temp, this.hum, this.precip, this.wind, this.gust, this.code);
}

class WeatherDay {
  final DateTime d;
  final double tmax, tmin, precip, wind;
  final int code;
  WeatherDay(this.d, this.tmax, this.tmin, this.precip, this.wind, this.code);
}

class Forecast {
  final List<WeatherHour> hours;
  final List<WeatherDay> days;
  Forecast(this.hours, this.days);
}

class SeasonClimate {
  final DateTime from, to;
  final double gdd10; // сумма активных температур (>10 °C)
  final double gdd5; // сумма эффективных температур (>5 °C), Σ(t−5)
  final double precip; // осадки, мм
  final int days;
  final List<(DateTime, double, double)> daily; // дата, ср. температура, осадки
  SeasonClimate(this.from, this.to, this.gdd10, this.gdd5, this.precip, this.days, this.daily);
}

double _d(dynamic v) => v is num ? v.toDouble() : 0;

Future<Map<String, dynamic>> _get(Uri u) async {
  final r = await sharedClient.get(u).timeout(const Duration(seconds: 30));
  if (r.statusCode != 200) throw Exception('Погода: сервер ответил ${r.statusCode}');
  return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
}

Future<Forecast> fetchForecast(LatLng p) async {
  final j = await _get(Uri.parse('https://api.open-meteo.com/v1/forecast').replace(queryParameters: {
    'latitude': p.latitude.toStringAsFixed(4),
    'longitude': p.longitude.toStringAsFixed(4),
    'hourly': 'temperature_2m,relative_humidity_2m,precipitation,wind_speed_10m,wind_gusts_10m,weather_code',
    'daily': 'weather_code,temperature_2m_max,temperature_2m_min,precipitation_sum,wind_speed_10m_max',
    'wind_speed_unit': 'ms',
    'timezone': 'auto',
    'forecast_days': '7',
  }));
  final h = j['hourly'] as Map<String, dynamic>;
  final ht = (h['time'] as List).cast<String>();
  final hours = <WeatherHour>[
    for (var i = 0; i < ht.length; i++)
      WeatherHour(
        DateTime.parse(ht[i]),
        _d((h['temperature_2m'] as List)[i]),
        _d((h['relative_humidity_2m'] as List)[i]),
        _d((h['precipitation'] as List)[i]),
        _d((h['wind_speed_10m'] as List)[i]),
        _d((h['wind_gusts_10m'] as List)[i]),
        _d((h['weather_code'] as List)[i]).round(),
      )
  ];
  final d = j['daily'] as Map<String, dynamic>;
  final dt = (d['time'] as List).cast<String>();
  final days = <WeatherDay>[
    for (var i = 0; i < dt.length; i++)
      WeatherDay(
        DateTime.parse(dt[i]),
        _d((d['temperature_2m_max'] as List)[i]),
        _d((d['temperature_2m_min'] as List)[i]),
        _d((d['precipitation_sum'] as List)[i]),
        _d((d['wind_speed_10m_max'] as List)[i]),
        _d((d['weather_code'] as List)[i]).round(),
      )
  ];
  return Forecast(hours, days);
}

String _ymd(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Сумма температур и осадки с даты [from] по сегодня (архив + последние дни из прогноза).
Future<SeasonClimate> fetchSeason(LatLng p, DateTime from) async {
  final today = DateTime.now();
  final to = DateTime(today.year, today.month, today.day).subtract(const Duration(days: 1));
  final byDay = <String, (double?, double?)>{};
  if (from.isBefore(to)) {
    try {
      final j = await _get(Uri.parse('https://archive-api.open-meteo.com/v1/archive').replace(queryParameters: {
        'latitude': p.latitude.toStringAsFixed(4),
        'longitude': p.longitude.toStringAsFixed(4),
        'start_date': _ymd(from),
        'end_date': _ymd(to),
        'daily': 'temperature_2m_mean,precipitation_sum',
        'timezone': 'auto',
      }));
      final d = j['daily'] as Map<String, dynamic>;
      final t = (d['time'] as List).cast<String>();
      for (var i = 0; i < t.length; i++) {
        final tm = (d['temperature_2m_mean'] as List)[i];
        final pc = (d['precipitation_sum'] as List)[i];
        byDay[t[i]] = (tm is num ? tm.toDouble() : null, pc is num ? pc.toDouble() : null);
      }
    } catch (_) {}
  }
  // последние дни (архив запаздывает на несколько суток)
  final past = today.difference(from).inDays.clamp(1, 92);
  try {
    final j = await _get(Uri.parse('https://api.open-meteo.com/v1/forecast').replace(queryParameters: {
      'latitude': p.latitude.toStringAsFixed(4),
      'longitude': p.longitude.toStringAsFixed(4),
      'daily': 'temperature_2m_mean,precipitation_sum',
      'timezone': 'auto',
      'past_days': '$past',
      'forecast_days': '1',
    }));
    final d = j['daily'] as Map<String, dynamic>;
    final t = (d['time'] as List).cast<String>();
    for (var i = 0; i < t.length; i++) {
      final cur = byDay[t[i]];
      if (cur != null && cur.$1 != null) continue;
      final tm = (d['temperature_2m_mean'] as List)[i];
      final pc = (d['precipitation_sum'] as List)[i];
      byDay[t[i]] = (tm is num ? tm.toDouble() : null, pc is num ? pc.toDouble() : null);
    }
  } catch (_) {}
  var g10 = 0.0, g5 = 0.0, pr = 0.0, n = 0;
  final daily = <(DateTime, double, double)>[];
  final keys = byDay.keys.toList()..sort();
  for (final k in keys) {
    final day = DateTime.parse(k);
    if (day.isBefore(from) || day.isAfter(to)) continue;
    final (t, p0) = byDay[k]!;
    if (t == null) continue;
    n++;
    if (t > 10) g10 += t;
    if (t > 5) g5 += t - 5;
    pr += p0 ?? 0.0;
    daily.add((day, t, p0 ?? 0.0));
  }
  if (n == 0) throw Exception('Нет данных погоды за период');
  return SeasonClimate(from, to, g10, g5, pr, n, daily);
}

/// Пригодность часа для опрыскивания: 0 — можно, 1 — с осторожностью, 2 — нельзя.
(int, List<String>) sprayRating(List<WeatherHour> hours, int i) {
  final h = hours[i];
  var r = 0;
  final why = <String>[];
  void lvl(int v, String t) {
    if (v > r) r = v;
    why.add(t);
  }

  var rainSoon = 0.0;
  for (var k = i; k < hours.length && k <= i + 3; k++) {
    rainSoon += hours[k].precip;
  }
  if (h.precip > 0.1) {
    lvl(2, 'дождь');
  } else if (rainSoon > 0.3) {
    lvl(2, 'дождь в ближайшие 3 ч — смоет препарат');
  }
  if (h.wind > 6 || h.gust > 9) {
    lvl(2, 'ветер ${h.wind.toStringAsFixed(1)} м/с, порывы ${h.gust.toStringAsFixed(0)} — снос');
  } else if (h.wind > 4) {
    lvl(1, 'ветер ${h.wind.toStringAsFixed(1)} м/с — крупная капля');
  } else if (h.wind < 1) {
    lvl(1, 'штиль — риск инверсии и дрейфа мелкой капли');
  }
  if (h.temp > 28) {
    lvl(2, 'жара ${h.temp.round()}° — испарение, ожоги');
  } else if (h.temp > 25) {
    lvl(1, 'тепло ${h.temp.round()}° — работать утром/вечером');
  } else if (h.temp < 5) {
    lvl(2, 'холодно ${h.temp.round()}° — гербициды не работают');
  } else if (h.temp < 10) {
    lvl(1, 'прохладно ${h.temp.round()}° — действие замедлено');
  }
  if (h.hum < 30) {
    lvl(2, 'сухо ${h.hum.round()}% — капли испаряются');
  } else if (h.hum < 45) {
    lvl(1, 'влажность ${h.hum.round()}%');
  }
  return (r, why);
}

/// Предупреждения по прогнозу на неделю.
List<String> forecastAlerts(Forecast f) {
  final out = <String>[];
  for (final d in f.days) {
    final ds = '${d.d.day.toString().padLeft(2, '0')}.${d.d.month.toString().padLeft(2, '0')}';
    if (d.tmin <= 0 && d.d.month >= 4 && d.d.month <= 9) out.add('$ds: заморозок до ${d.tmin.toStringAsFixed(0)}°');
    if (d.tmax >= 35) out.add('$ds: жара до ${d.tmax.toStringAsFixed(0)}° — стресс растений');
    if (d.precip >= 15) out.add('$ds: сильный дождь ${d.precip.toStringAsFixed(0)} мм');
    if (d.wind >= 12) out.add('$ds: сильный ветер до ${d.wind.toStringAsFixed(0)} м/с');
  }
  return out;
}

String weatherIcon(int code) {
  if (code == 0) return '☀️';
  if (code <= 2) return '🌤';
  if (code == 3) return '☁️';
  if (code == 45 || code == 48) return '🌫';
  if (code >= 51 && code <= 67) return '🌧';
  if (code >= 71 && code <= 77) return '🌨';
  if (code >= 80 && code <= 82) return '🌦';
  if (code >= 85 && code <= 86) return '🌨';
  if (code >= 95) return '⛈';
  return '🌥';
}
