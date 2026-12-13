import 'dart:convert';

import '../data/storage.dart';
import '../gps/position.dart';
import '../map/tiles.dart' show sharedClient;
import 'agro_store.dart';

/// Опасная погода по полям на 7 дней (Open-Meteo): заморозки, град, шквал, ливень, жара.
class WxAlert {
  final DateTime day;
  final String type; // frost, hail, storm, wind, rain, heat
  final int level; // 1 — внимание, 2 — опасно
  final String text;
  final List<String> fields;
  WxAlert(this.day, this.type, this.level, this.text, this.fields);

  String get key => 'wx:${day.toIso8601String().substring(0, 10)}:$type:$level';
  String get icon => switch (type) {
        'frost' => '❄️',
        'hail' => '🧊',
        'storm' => '⛈',
        'wind' => '💨',
        'rain' => '🌧',
        'heat' => '🔥',
        _ => '⚠️',
      };
}

/// Правила по суточному прогнозу одной точки.
List<(String, int, String)> _rules(DateTime d, double tmin, double tmax, double rain, double gust, int code) {
  final out = <(String, int, String)>[];
  final warm = d.month >= 4 && d.month <= 9;
  if (warm && tmin <= 0) {
    out.add(('frost', tmin <= -2 ? 2 : 1, 'заморозок до ${tmin.toStringAsFixed(0)}°'));
  }
  if (code == 96 || code == 99) {
    out.add(('hail', 2, 'гроза с градом'));
  } else if (code == 95) {
    out.add(('storm', 1, 'гроза'));
  }
  if (gust >= 20) {
    out.add(('wind', 2, 'шквал, порывы до ${gust.toStringAsFixed(0)} м/с'));
  } else if (gust >= 15) {
    out.add(('wind', 1, 'сильный ветер, порывы до ${gust.toStringAsFixed(0)} м/с'));
  }
  if (rain >= 30) {
    out.add(('rain', 2, 'ливень ${rain.toStringAsFixed(0)} мм'));
  } else if (rain >= 20) {
    out.add(('rain', 1, 'сильный дождь ${rain.toStringAsFixed(0)} мм'));
  }
  if (d.month >= 5 && d.month <= 8) {
    if (tmax >= 38) {
      out.add(('heat', 2, 'сильная жара до ${tmax.toStringAsFixed(0)}°'));
    } else if (tmax >= 35) {
      out.add(('heat', 1, 'жара до ${tmax.toStringAsFixed(0)}°'));
    }
  }
  return out;
}

double _n(dynamic v) => v is num ? v.toDouble() : double.nan;

/// Предупреждения для полей (поля в одной ячейке ~10 км получают общий прогноз).
Future<List<WxAlert>> weatherAlerts(List<FieldRecord> fields) async {
  final cells = <String, List<FieldRecord>>{};
  for (final f in fields) {
    final c = f.center;
    cells.putIfAbsent('${(c.latitude * 10).round()}_${(c.longitude * 10).round()}', () => []).add(f);
  }
  final merged = <String, WxAlert>{};
  for (final group in cells.values) {
    final c = group.first.center;
    try {
      final r = await sharedClient
          .get(Uri.parse('https://api.open-meteo.com/v1/forecast').replace(queryParameters: {
            'latitude': c.latitude.toStringAsFixed(3),
            'longitude': c.longitude.toStringAsFixed(3),
            'daily': 'temperature_2m_min,temperature_2m_max,precipitation_sum,wind_gusts_10m_max,weather_code',
            'wind_speed_unit': 'ms',
            'timezone': 'auto',
            'forecast_days': '7',
          }))
          .timeout(const Duration(seconds: 30));
      if (r.statusCode != 200) continue;
      final d = (jsonDecode(r.body) as Map<String, dynamic>)['daily'] as Map<String, dynamic>;
      final t = (d['time'] as List).cast<String>();
      for (var i = 0; i < t.length; i++) {
        final day = DateTime.parse(t[i]);
        final rules = _rules(
          day,
          _n((d['temperature_2m_min'] as List)[i]),
          _n((d['temperature_2m_max'] as List)[i]),
          _n((d['precipitation_sum'] as List)[i]),
          _n((d['wind_gusts_10m_max'] as List)[i]),
          _n((d['weather_code'] as List)[i]).isNaN ? 0 : _n((d['weather_code'] as List)[i]).round(),
        );
        for (final (type, level, text) in rules) {
          final k = '${t[i]}:$type';
          final cur = merged[k];
          final names = group.map((f) => f.name).toList();
          if (cur == null) {
            merged[k] = WxAlert(day, type, level, text, names);
          } else {
            merged[k] = WxAlert(day, type, level > cur.level ? level : cur.level, level > cur.level ? text : cur.text,
                [...cur.fields, ...names]);
          }
        }
      }
    } catch (_) {}
  }
  final list = merged.values.toList()..sort((a, b) => a.day.compareTo(b.day));
  return list;
}

/// Фоновая проверка с уведомлением о новых предупреждениях.
Future<int> checkWeatherAlerts(AppSettings s, List<FieldRecord> fields) async {
  if (!s.weatherAlerts || fields.isEmpty) return 0;
  final list = await weatherAlerts(fields);
  final d = await AgroStore.load();
  var n = 0;
  for (final a in list) {
    if (d.seenAlerts.contains(a.key)) continue;
    d.seenAlerts.add(a.key);
    n++;
    final dd = '${a.day.day.toString().padLeft(2, '0')}.${a.day.month.toString().padLeft(2, '0')}';
    NativeBridge.notify(
      '${a.icon} $dd: ${a.text}',
      'Поля: ${a.fields.take(6).join(', ')}${a.fields.length > 6 ? ' и ещё ${a.fields.length - 6}' : ''}',
      id: a.key.hashCode & 0x7fffffff,
    );
  }
  if (d.seenAlerts.length > 500) d.seenAlerts = d.seenAlerts.sublist(d.seenAlerts.length - 500);
  if (n > 0) await AgroStore.save(d);
  return n;
}
