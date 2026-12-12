import 'dart:convert';
import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../map/tiles.dart' show sharedClient;
import 'agro_store.dart';

/// Модель посева: фазы развития по сумме эффективных температур, водный баланс почвы
/// и прогноз урожайности. Нормативы — средние для степи и лесостепи (Казахстан, Сибирь, Поволжье).

// ---------------- фазы ----------------

class Phase {
  final String name;
  final double gdd; // сумма эффективных температур от посева, °C
  final String tip; // что делать в эту фазу
  final double kc; // коэффициент водопотребления культуры
  const Phase(this.name, this.gdd, this.tip, this.kc);
}

class CropPheno {
  final double base; // биологический минимум, °C
  final List<Phase> phases;
  const CropPheno(this.base, this.phases);
}

const _cereal = CropPheno(5, [
  Phase('Посев — всходы', 0, 'Прикатывание при пересохшем верхнем слое; контроль всходов и густоты', .35),
  Phase('Всходы', 110, 'Подсчёт густоты стояния; против блошек и шведской мухи — инсектицид по порогу', .4),
  Phase('Кущение', 280, 'Гербицид против двудольных и злаковых сорняков; азотная подкормка', .7),
  Phase('Выход в трубку', 480, 'Фунгицид Т1 при признаках болезней; ретардант на интенсивных посевах', 1.05),
  Phase('Колошение', 760, 'Фунгицид по колосу; инсектицид против клопа-черепашки и трипса по порогу', 1.15),
  Phase('Цветение', 860, 'Защита от фузариоза колоса во влажную погоду', 1.15),
  Phase('Молочная спелость', 1050, 'Оценка урожая (пробные снопы); подготовка техники к уборке', 1.0),
  Phase('Восковая спелость', 1250, 'Десикация на засорённых полях; раздельная уборка — свал в валки', .6),
  Phase('Полная спелость', 1400, 'Прямое комбайнирование, влажность зерна 14–17%', .3),
]);

const _barley = CropPheno(5, [
  Phase('Посев — всходы', 0, 'Контроль всходов', .35),
  Phase('Всходы', 100, 'Подсчёт густоты; защита от шведской мухи и блошек', .4),
  Phase('Кущение', 260, 'Гербицид; азотная подкормка', .7),
  Phase('Выход в трубку', 430, 'Фунгицид против сетчатой пятнистости при признаках', 1.05),
  Phase('Колошение', 680, 'Фунгицид; против пьявицы и трипса — инсектицид по порогу', 1.15),
  Phase('Молочная спелость', 930, 'Оценка урожая', 1.0),
  Phase('Восковая спелость', 1130, 'Свал в валки, десикация засорённых полей', .6),
  Phase('Полная спелость', 1280, 'Уборка — ячмень быстро осыпается и ломается', .3),
]);

const _sunflower = CropPheno(6, [
  Phase('Посев — всходы', 0, 'Довсходовое боронование; почвенный гербицид', .35),
  Phase('Всходы', 130, 'Междурядная культивация; страховой гербицид', .4),
  Phase('2–4 пары листьев', 380, 'Гербицид (для Clearfield / Express); подкормка бором', .7),
  Phase('Бутонизация («звёздочка»)', 700, 'Фунгицид против фомопсиса и белой гнили; бор по листу', 1.05),
  Phase('Цветение', 1080, 'Пчёлы — опыление; ограничить обработки инсектицидами', 1.15),
  Phase('Налив семян', 1350, 'Контроль белой и серой гнили корзинок', 1.0),
  Phase('Физиологическая спелость', 1600, 'Десикация при неравномерном созревании', .5),
  Phase('Уборочная спелость', 1750, 'Уборка при влажности семян 7–9%', .3),
]);

const _corn = CropPheno(10, [
  Phase('Посев — всходы', 0, 'Почвенный гербицид; прикатывание', .35),
  Phase('Всходы', 80, 'Подсчёт густоты', .4),
  Phase('3–5 листьев', 200, 'Страховой гербицид — лучший срок; азотная подкормка', .55),
  Phase('7–9 листьев', 360, 'Междурядная обработка; защита от кукурузного мотылька по порогу', .85),
  Phase('Выметывание', 620, 'Пик водопотребления — следить за влагой', 1.2),
  Phase('Цветение', 680, 'Критический период по влаге и жаре', 1.2),
  Phase('Молочная спелость', 900, 'Уборка на силос — в конце фазы', 1.05),
  Phase('Восковая спелость', 1120, 'Силос; оценка урожая зерна', .7),
  Phase('Полная спелость', 1350, 'Уборка на зерно при влажности 20–25% с досушкой', .4),
]);

const _rape = CropPheno(5, [
  Phase('Посев — всходы', 0, 'Протравленные семена — защита от блошек', .35),
  Phase('Всходы', 100, 'Крестоцветные блошки — инсектицид при первых повреждениях!', .4),
  Phase('Розетка', 300, 'Гербицид; азотная подкормка; бор и сера по листу', .7),
  Phase('Бутонизация', 520, 'Рапсовый цветоед — инсектицид по порогу', 1.05),
  Phase('Цветение', 680, 'Фунгицид против склеротиниоза в начале цветения', 1.15),
  Phase('Образование стручков', 880, 'Капустная моль, тля — по порогу', 1.05),
  Phase('Созревание', 1150, 'Десикация или свал при побурении 60–70% стручков', .5),
  Phase('Уборка', 1300, 'Уборка при влажности семян 8–10%', .3),
]);

const _pea = CropPheno(5, [
  Phase('Посев — всходы', 0, 'Прикатывание; почвенный гербицид', .35),
  Phase('Всходы', 100, 'Клубеньковые долгоносики — инсектицид по порогу', .4),
  Phase('5–6 листьев', 300, 'Гербицид по вегетации; молибден по листу', .7),
  Phase('Бутонизация', 440, 'Гороховая тля и зерновка — инсектицид по порогу', 1.05),
  Phase('Цветение', 540, 'Критический период по влаге', 1.15),
  Phase('Образование бобов', 680, 'Гороховая плодожорка; аскохитоз — фунгицид', 1.1),
  Phase('Созревание', 900, 'Десикация при неравномерном созревании', .5),
  Phase('Уборка', 1000, 'Уборка при побурении нижних бобов', .3),
]);

const _flax = CropPheno(5, [
  Phase('Посев — всходы', 0, 'Прикатывание', .35),
  Phase('Всходы', 90, 'Льняные блошки — инсектицид при первых повреждениях', .4),
  Phase('«Ёлочка»', 240, 'Гербициды против двудольных и злаковых', .7),
  Phase('Бутонизация', 480, 'Контроль трипса', 1.0),
  Phase('Цветение', 600, 'Критический период по влаге', 1.1),
  Phase('Созревание', 900, 'Десикация', .5),
  Phase('Уборка', 1050, 'Уборка при побурении 75% коробочек', .3),
]);

const _buckwheat = CropPheno(7, [
  Phase('Посев — всходы', 0, 'Прикатывание', .35),
  Phase('Всходы', 90, 'Опасны заморозки ниже −2°', .4),
  Phase('Бутонизация', 330, 'Междурядная обработка', .8),
  Phase('Цветение', 450, 'Пчёлы для опыления — 2–3 улья на га', 1.05),
  Phase('Созревание', 900, 'Свал в валки при побурении 70% плодов', .6),
  Phase('Уборка', 1000, 'Подбор валков', .3),
]);

const _soy = CropPheno(8, [
  Phase('Посев — всходы', 0, 'Почвенный гербицид', .35),
  Phase('Всходы', 110, 'Подсчёт густоты', .4),
  Phase('Тройчатые листья', 320, 'Гербицид по вегетации', .7),
  Phase('Цветение', 620, 'Критический период по влаге', 1.15),
  Phase('Образование бобов', 850, 'Паутинный клещ в жару — по порогу', 1.15),
  Phase('Налив', 1050, 'Контроль влаги', 1.05),
  Phase('Созревание', 1300, 'Десикация', .5),
  Phase('Уборка', 1400, 'Уборка при влажности 12–14%', .3),
]);

const _millet = CropPheno(8, [
  Phase('Посев — всходы', 0, 'Прикатывание', .35),
  Phase('Всходы', 90, 'Шведская муха', .4),
  Phase('Кущение', 260, 'Гербицид', .7),
  Phase('Выметывание', 520, 'Просяной комарик — инсектицид', 1.1),
  Phase('Созревание', 900, 'Свал в валки при созревании 80% зёрен в метёлке', .5),
  Phase('Уборка', 1000, 'Подбор валков', .3),
]);

CropPheno? phenoOf(String crop) => switch (crop) {
      'Пшеница яровая' || 'Пшеница озимая' || 'Рожь' || 'Овёс' => _cereal,
      'Ячмень' => _barley,
      'Подсолнечник' || 'Сафлор' => _sunflower,
      'Кукуруза' => _corn,
      'Рапс' || 'Горчица' => _rape,
      'Горох' || 'Нут' || 'Чечевица' => _pea,
      'Лён' => _flax,
      'Гречиха' => _buckwheat,
      'Соя' => _soy,
      'Просо' => _millet,
      _ => null,
    };

/// Потенциальная урожайность в регионе при NDVI ≈ 0.85, ц/га.
const ymaxByCrop = {
  'Пшеница яровая': 40.0, 'Пшеница озимая': 50.0, 'Рожь': 40.0, 'Овёс': 38.0, 'Ячмень': 42.0,
  'Подсолнечник': 26.0, 'Сафлор': 15.0, 'Кукуруза': 70.0, 'Рапс': 25.0, 'Горчица': 18.0,
  'Горох': 30.0, 'Нут': 20.0, 'Чечевица': 18.0, 'Лён': 18.0, 'Гречиха': 15.0, 'Соя': 25.0, 'Просо': 25.0,
};

// ---------------- погода по дням ----------------

class DayWx {
  final DateTime d;
  final double tmean, precip, et0;
  final bool forecast;
  DayWx(this.d, this.tmean, this.precip, this.et0, this.forecast);
}

String _ymd(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

Future<Map<String, dynamic>> _get(Uri u) async {
  final r = await sharedClient.get(u).timeout(const Duration(seconds: 40));
  if (r.statusCode != 200) throw Exception('Погода: сервер ответил ${r.statusCode}');
  return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
}

/// Ежедневные температура, осадки и испаряемость (ET₀) с [from] по сегодня + 7 дней прогноза.
Future<List<DayWx>> dailyWeather(LatLng p, DateTime from) async {
  final today = DateTime.now();
  final t0 = DateTime(today.year, today.month, today.day);
  final by = <String, DayWx>{};
  void put(Map<String, dynamic> j, bool fc) {
    final d = j['daily'] as Map<String, dynamic>;
    final t = (d['time'] as List).cast<String>();
    for (var i = 0; i < t.length; i++) {
      final tm = (d['temperature_2m_mean'] as List)[i];
      final pr = (d['precipitation_sum'] as List)[i];
      final et = (d['et0_fao_evapotranspiration'] as List)[i];
      if (tm is! num) continue;
      final day = DateTime.parse(t[i]);
      final old = by[t[i]];
      if (old != null && !old.forecast) continue;
      by[t[i]] = DayWx(day, tm.toDouble(), pr is num ? pr.toDouble() : 0.0, et is num ? et.toDouble() : 0.0,
          fc && !day.isBefore(t0));
    }
  }

  final end = t0.subtract(const Duration(days: 1));
  if (from.isBefore(end)) {
    try {
      put(
          await _get(Uri.parse('https://archive-api.open-meteo.com/v1/archive').replace(queryParameters: {
            'latitude': p.latitude.toStringAsFixed(4),
            'longitude': p.longitude.toStringAsFixed(4),
            'start_date': _ymd(from),
            'end_date': _ymd(end),
            'daily': 'temperature_2m_mean,precipitation_sum,et0_fao_evapotranspiration',
            'timezone': 'auto',
          })),
          false);
    } catch (_) {}
  }
  final past = t0.difference(from).inDays.clamp(0, 92);
  put(
      await _get(Uri.parse('https://api.open-meteo.com/v1/forecast').replace(queryParameters: {
        'latitude': p.latitude.toStringAsFixed(4),
        'longitude': p.longitude.toStringAsFixed(4),
        'daily': 'temperature_2m_mean,precipitation_sum,et0_fao_evapotranspiration',
        'timezone': 'auto',
        'past_days': '$past',
        'forecast_days': '8',
      })),
      true);
  final list = by.values.where((x) => !x.d.isBefore(from)).toList()..sort((a, b) => a.d.compareTo(b.d));
  return list;
}

/// Осадки за холодный период (1 ноября — 31 марта) перед сезоном, мм.
Future<double?> winterPrecip(LatLng p, int seasonYear) async {
  try {
    final j = await _get(Uri.parse('https://archive-api.open-meteo.com/v1/archive').replace(queryParameters: {
      'latitude': p.latitude.toStringAsFixed(4),
      'longitude': p.longitude.toStringAsFixed(4),
      'start_date': '${seasonYear - 1}-11-01',
      'end_date': '$seasonYear-03-31',
      'daily': 'precipitation_sum',
      'timezone': 'auto',
    }));
    final l = ((j['daily'] as Map)['precipitation_sum'] as List).whereType<num>();
    if (l.isEmpty) return null;
    return l.fold<double>(0, (a, b) => a + b);
  } catch (_) {
    return null;
  }
}

// ---------------- расчёт ----------------

class PhaseState {
  final int index; // текущая фаза
  final double gdd; // набрано
  final double progress; // 0..1 до следующей фазы
  final Map<int, DateTime> eta; // ожидаемые даты следующих фаз
  PhaseState(this.index, this.gdd, this.progress, this.eta);
}

class WaterPoint {
  final DateTime d;
  final double mm; // продуктивная влага в метровом слое
  final bool forecast;
  WaterPoint(this.d, this.mm, this.forecast);
}

class CropStatus {
  final String crop;
  final DateTime sowing;
  final CropPheno? pheno;
  final PhaseState? phase;
  final double taw; // наибольшая доступная влага, мм
  final double startMm; // весенний запас
  final List<WaterPoint> water;
  final int stressDays; // дней с влагой < 40% от НВ
  final double seasonPrecip;
  CropStatus(this.crop, this.sowing, this.pheno, this.phase, this.taw, this.startMm, this.water, this.stressDays,
      this.seasonPrecip);

  double get nowMm {
    final fact = water.where((w) => !w.forecast);
    return fact.isEmpty ? startMm : fact.last.mm;
  }
  double get nowPct => taw <= 0 ? 0 : nowMm / taw * 100;
}

/// Фенология и водный баланс поля.
/// [tawMm] — доступная влага метрового слоя при полной влагоёмкости (чернозём ~150–180, каштановые ~110–130).
CropStatus cropStatus({
  required String crop,
  required DateTime sowing,
  required List<DayWx> days,
  required double tawMm,
  required double startMm,
}) {
  final pheno = phenoOf(crop);
  final base = pheno?.base ?? 5;
  var gdd = 0.0;
  var w = startMm.clamp(0, tawMm).toDouble();
  final water = <WaterPoint>[];
  var stress = 0;
  var precip = 0.0;
  final eta = <int, DateTime>{};
  var gddNow = 0.0;
  // средняя эффективная температура последних 10 фактических дней — для продления прогноза
  final fact = days.where((d) => !d.forecast).toList();
  final tail = fact.length > 10 ? fact.sublist(fact.length - 10) : fact;
  final avgEff = tail.isEmpty ? 8.0 : tail.fold<double>(0, (a, d) => a + math.max(0, d.tmean - base)) / tail.length;

  int phaseAt(double g) {
    if (pheno == null) return -1;
    var i = 0;
    for (var k = 0; k < pheno.phases.length; k++) {
      if (g >= pheno.phases[k].gdd) i = k;
    }
    return i;
  }

  for (final d in days) {
    if (d.d.isBefore(sowing)) continue;
    gdd += math.max(0, d.tmean - base);
    if (!d.forecast) {
      gddNow = gdd;
      precip += d.precip;
    }
    // водный баланс: мелкие дожди (< 5 мм) почти полностью испаряются
    final pEff = d.precip >= 5 ? d.precip * .8 : d.precip * .2;
    final ph = phaseAt(gdd);
    final kc = ph < 0 ? .8 : pheno!.phases[ph].kc;
    // при иссушении растения снижают испарение (коэффициент водного стресса)
    final ks = w > tawMm * .5 ? 1.0 : (w / (tawMm * .5)).clamp(.1, 1.0);
    w = (w + pEff - d.et0 * kc * ks).clamp(0, tawMm).toDouble();
    water.add(WaterPoint(d.d, w, d.forecast));
    if (!d.forecast && w < tawMm * .4) stress++;
    if (pheno != null) {
      for (var k = 0; k < pheno.phases.length; k++) {
        if (!eta.containsKey(k) && gdd >= pheno.phases[k].gdd && d.forecast) eta[k] = d.d;
      }
    }
  }
  PhaseState? ps;
  if (pheno != null) {
    final i = phaseAt(gddNow);
    // фазы дальше прогноза погоды — по средней температуре последних дней
    if (avgEff > 0.5) {
      final lastDay = days.isEmpty ? DateTime.now() : days.last.d;
      for (var k = i + 1; k < pheno.phases.length; k++) {
        if (eta.containsKey(k)) continue;
        final need = pheno.phases[k].gdd - gdd;
        if (need <= 0) continue;
        eta[k] = lastDay.add(Duration(days: (need / avgEff).ceil()));
      }
    }
    final next = i + 1 < pheno.phases.length ? pheno.phases[i + 1].gdd : pheno.phases[i].gdd;
    final cur = pheno.phases[i].gdd;
    final prog = next > cur ? ((gddNow - cur) / (next - cur)).clamp(0.0, 1.0) : 1.0;
    eta.removeWhere((k, _) => k <= i);
    ps = PhaseState(i, gddNow, prog, eta);
  }
  return CropStatus(crop, sowing, pheno, ps, tawMm, startMm, water, stress, precip);
}

/// Весенний запас продуктивной влаги по осадкам зимы: ~45% зимних осадков + остаток с осени.
double springReserve(double? winterMm, double taw) {
  if (winterMm == null) return taw * .7;
  return (35 + winterMm * .45).clamp(taw * .3, taw).toDouble();
}

// ---------------- прогноз урожайности ----------------

class YieldForecast {
  final double value; // ц/га
  final double lo, hi;
  final String method;
  final double peakNdvi;
  YieldForecast(this.value, this.lo, this.hi, this.method, this.peakNdvi);
}

/// Пары (пик NDVI, урожай) из прошлых сезонов хозяйства по культуре.
List<(double, double)> trainingPairs(String crop, List<(String, double, double?)> fields) =>
    [for (final f in fields) if (f.$1 == crop && f.$3 != null && f.$2 > 0) (f.$2, f.$3!)];

/// Прогноз по пику NDVI: регрессия по своим данным (≥3 пары) или региональная зависимость,
/// с поправкой на водный стресс.
YieldForecast? forecastYield(String crop, double peakNdvi, List<(double, double)> own, {int stressDays = 0, double progress = 1}) {
  if (peakNdvi.isNaN || peakNdvi <= 0) return null;
  if (own.length >= 3) {
    final n = own.length;
    final mx = own.fold<double>(0, (a, p) => a + p.$1) / n, my = own.fold<double>(0, (a, p) => a + p.$2) / n;
    var sxy = 0.0, sxx = 0.0;
    for (final p in own) {
      sxy += (p.$1 - mx) * (p.$2 - my);
      sxx += (p.$1 - mx) * (p.$1 - mx);
    }
    if (sxx > 1e-6) {
      final b = sxy / sxx, a = my - b * mx;
      var se = 0.0;
      for (final p in own) {
        final e = p.$2 - (a + b * p.$1);
        se += e * e;
      }
      se = math.sqrt(se / math.max(1, n - 2));
      final v = math.max(0.0, a + b * peakNdvi);
      return YieldForecast(v, math.max(0.0, v - 1.3 * se), v + 1.3 * se, 'по вашим данным ($n полей-сезонов)', peakNdvi);
    }
  }
  final ymax = ymaxByCrop[crop];
  if (ymax == null) return null;
  final f = ((peakNdvi - 0.2) / (0.85 - 0.2)).clamp(0.0, 1.05);
  var v = ymax * math.pow(f, 1.15).toDouble();
  // засуха после пика NDVI снижает налив
  v *= (1 - math.min(0.35, stressDays * 0.006));
  // чем раньше в сезоне, тем шире разброс
  final spread = 0.18 + 0.2 * (1 - progress.clamp(0.0, 1.0));
  return YieldForecast(v, v * (1 - spread), v * (1 + spread), 'по региональной зависимости от NDVI', peakNdvi);
}

/// Пик NDVI сезона по ряду (без облачных снимков).
double peakNdvi(List<NdviPoint> s) {
  final ok = s.where((p) => p.cloud < 20 && !p.mean.isNaN).toList();
  if (ok.isEmpty) return double.nan;
  return ok.map((p) => p.mean).reduce(math.max);
}
