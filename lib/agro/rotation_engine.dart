import '../data/crops.dart';
import '../data/storage.dart';
import '../geo/poly.dart';
import 'agro_store.dart';

/// Анализ севооборота: история поля, оценка культуры-кандидата, рекомендации.
///
/// Правила составлены для степной и лесостепной зоны (Казахстан, Сибирь, Поволжье):
/// сроки возврата культур, общие болезни и вредители, влагообеспеченность,
/// ценность предшественника и последействие гербицидов из журнала работ.

enum Severity { critical, warning, info, good }

class Finding {
  final Severity sev;
  final String text;
  final int score; // вклад в оценку
  const Finding(this.sev, this.text, this.score);
}

class CropScore {
  final String crop;
  final int score; // 0..100
  final List<Finding> findings;
  CropScore(this.crop, this.score, this.findings);

  String get verdict => score >= 75
      ? 'отлично'
      : score >= 55
          ? 'хорошо'
          : score >= 35
              ? 'с рисками'
              : 'нежелательно';
}

/// Сезон → культура (в т. ч. найденная по месту, если поле было нарисовано заново).
class FieldHistory {
  final Map<int, String> byYear;
  final Map<int, String> source; // откуда взято: 'поле', 'по месту', 'план'
  FieldHistory(this.byYear, this.source);
  String? at(int y) {
    final c = byYear[y];
    return (c == null || c.isEmpty) ? null : c;
  }
}

// ---------------- справочник ----------------

/// Срок возврата на поле, лет (рекомендованный, строже базового справочника).
const _returnYears = {
  'Подсолнечник': 7,
  'Рапс': 4,
  'Горчица': 4,
  'Лён': 6,
  'Горох': 4,
  'Нут': 4,
  'Чечевица': 4,
  'Соя': 3,
  'Гречиха': 3,
  'Сафлор': 5,
  'Сахарная свёкла': 4,
  'Картофель': 3,
  'Просо': 2,
};

/// Болезни/вредители, общие для нескольких культур: группа → (культуры, сколько лет держится риск).
const _shared = <String, (Set<String>, int, String)>{
  'sclerotinia': (
    {'Подсолнечник', 'Рапс', 'Горчица', 'Соя', 'Горох', 'Нут', 'Чечевица', 'Сафлор', 'Картофель'},
    4,
    'белая гниль (склеротиниоз): склероции сохраняются в почве 4–5 лет'
  ),
  'rootrot': (
    {'Пшеница яровая', 'Пшеница озимая', 'Ячмень', 'Рожь'},
    1,
    'корневые гнили и офиоболёз зерновых, накопление злаковых сорняков'
  ),
  'fusarium': (
    {'Кукуруза', 'Пшеница яровая', 'Пшеница озимая', 'Ячмень'},
    1,
    'фузариоз: после кукурузы на зерно растёт риск фузариоза колоса и микотоксинов'
  ),
  'nematode': (
    {'Сахарная свёкла', 'Рапс', 'Горчица'},
    3,
    'свекловичная нематода поражает и свёклу, и крестоцветные'
  ),
  'verticillium': (
    {'Подсолнечник', 'Картофель', 'Сафлор'},
    3,
    'вертициллёзное увядание'
  ),
  'wilt_flax': ({'Лён'}, 6, 'фузариозное увядание льна'),
};

/// Культуры, сильно иссушающие почву (глубокая корневая система, поздняя уборка).
const _drying = {'Подсолнечник', 'Сафлор', 'Кукуруза', 'Сахарная свёкла', 'Многолетние травы'};

/// Требовательные к влаге/запасам почвы на старте.
const _needWater = {'Пшеница яровая', 'Пшеница озимая', 'Кукуруза', 'Сахарная свёкла', 'Рапс', 'Соя', 'Картофель'};

const _legumes = {'Горох', 'Нут', 'Чечевица', 'Соя'};
const _cereals = {'Пшеница яровая', 'Пшеница озимая', 'Ячмень', 'Овёс', 'Рожь', 'Просо'};

/// Ценность предшественника: культура → (лучшие, хорошие, плохие).
const _predecessors = <String, (Set<String>, Set<String>, Set<String>)>{
  'Пшеница яровая': (
    {'Пар', 'Горох', 'Чечевица', 'Нут', 'Многолетние травы', 'Соя'},
    {'Рапс', 'Горчица', 'Лён', 'Гречиха', 'Кукуруза', 'Картофель', 'Кормовые'},
    {'Подсолнечник', 'Сафлор', 'Сахарная свёкла', 'Ячмень', 'Пшеница яровая', 'Пшеница озимая'}
  ),
  'Пшеница озимая': (
    {'Пар', 'Горох', 'Рапс', 'Многолетние травы', 'Чечевица'},
    {'Горчица', 'Нут', 'Лён', 'Кормовые', 'Гречиха'},
    {'Подсолнечник', 'Кукуруза', 'Сафлор', 'Сахарная свёкла', 'Пшеница озимая', 'Пшеница яровая'}
  ),
  'Ячмень': (
    {'Горох', 'Пар', 'Картофель', 'Кукуруза', 'Сахарная свёкла'},
    {'Пшеница яровая', 'Пшеница озимая', 'Рапс', 'Лён', 'Гречиха', 'Нут', 'Чечевица'},
    {'Ячмень', 'Подсолнечник', 'Сафлор'}
  ),
  'Овёс': (
    {'Горох', 'Картофель', 'Пар'},
    {'Пшеница яровая', 'Пшеница озимая', 'Ячмень', 'Кукуруза', 'Лён'},
    {'Овёс'}
  ),
  'Рожь': ({'Пар', 'Горох', 'Многолетние травы'}, {'Рапс', 'Кормовые'}, {'Рожь', 'Подсолнечник'}),
  'Просо': (
    {'Пар', 'Горох', 'Многолетние травы', 'Нут'},
    {'Пшеница яровая', 'Пшеница озимая', 'Картофель'},
    {'Просо', 'Кукуруза', 'Подсолнечник'}
  ),
  'Кукуруза': (
    {'Пшеница озимая', 'Горох', 'Соя', 'Нут'},
    {'Пшеница яровая', 'Ячмень', 'Картофель', 'Гречиха'},
    {'Подсолнечник', 'Сахарная свёкла', 'Просо'}
  ),
  'Подсолнечник': (
    {'Пшеница озимая', 'Пшеница яровая'},
    {'Ячмень', 'Кукуруза', 'Овёс', 'Пар'},
    {'Подсолнечник', 'Рапс', 'Горчица', 'Соя', 'Горох', 'Нут', 'Сафлор', 'Сахарная свёкла', 'Многолетние травы'}
  ),
  'Рапс': (
    {'Пар', 'Пшеница яровая', 'Пшеница озимая', 'Ячмень'},
    {'Горох', 'Овёс', 'Многолетние травы'},
    {'Рапс', 'Горчица', 'Подсолнечник', 'Сахарная свёкла', 'Соя', 'Сафлор'}
  ),
  'Горчица': (
    {'Пар', 'Пшеница яровая', 'Пшеница озимая', 'Ячмень'},
    {'Горох', 'Овёс'},
    {'Рапс', 'Горчица', 'Подсолнечник', 'Сахарная свёкла'}
  ),
  'Лён': (
    {'Пшеница яровая', 'Пшеница озимая', 'Многолетние травы'},
    {'Ячмень', 'Кукуруза', 'Горох', 'Овёс'},
    {'Лён', 'Подсолнечник', 'Сафлор'}
  ),
  'Горох': (
    {'Пшеница яровая', 'Пшеница озимая', 'Ячмень'},
    {'Кукуруза', 'Картофель', 'Овёс'},
    {'Горох', 'Нут', 'Чечевица', 'Соя', 'Подсолнечник', 'Рапс', 'Многолетние травы'}
  ),
  'Нут': (
    {'Пшеница яровая', 'Пшеница озимая', 'Ячмень'},
    {'Кукуруза', 'Овёс', 'Пар'},
    {'Горох', 'Нут', 'Чечевица', 'Соя', 'Подсолнечник', 'Рапс'}
  ),
  'Чечевица': (
    {'Пшеница яровая', 'Пшеница озимая', 'Ячмень'},
    {'Овёс', 'Кукуруза', 'Пар'},
    {'Горох', 'Нут', 'Чечевица', 'Соя', 'Подсолнечник', 'Рапс'}
  ),
  'Соя': (
    {'Пшеница озимая', 'Пшеница яровая', 'Кукуруза'},
    {'Ячмень', 'Овёс'},
    {'Соя', 'Горох', 'Нут', 'Чечевица', 'Подсолнечник', 'Рапс'}
  ),
  'Гречиха': (
    {'Пар', 'Горох', 'Картофель', 'Многолетние травы'},
    {'Пшеница яровая', 'Пшеница озимая', 'Кукуруза'},
    {'Гречиха'}
  ),
  'Сафлор': (
    {'Пшеница яровая', 'Пшеница озимая', 'Ячмень'},
    {'Пар', 'Овёс'},
    {'Сафлор', 'Подсолнечник', 'Рапс', 'Сахарная свёкла'}
  ),
  'Сахарная свёкла': (
    {'Пшеница озимая', 'Горох'},
    {'Ячмень', 'Пшеница яровая', 'Кукуруза'},
    {'Сахарная свёкла', 'Рапс', 'Горчица', 'Подсолнечник'}
  ),
  'Картофель': (
    {'Пшеница озимая', 'Горох', 'Пшеница яровая'},
    {'Ячмень', 'Кукуруза', 'Пар'},
    {'Картофель', 'Многолетние травы', 'Подсолнечник'}
  ),
};

/// Последействие гербицидов: д.в./препараты → чувствительные культуры и срок (мес.).
class _Residue {
  final String name;
  final List<String> keys;
  final Set<String> sensitive;
  final int months;
  const _Residue(this.name, this.keys, this.sensitive, this.months);
}

const _dicots = {
  'Подсолнечник', 'Рапс', 'Горчица', 'Лён', 'Горох', 'Нут', 'Чечевица', 'Соя', 'Гречиха', 'Сафлор',
  'Сахарная свёкла', 'Картофель'
};

const _residues = <_Residue>[
  _Residue('имидазолиноны (имазамокс, имазетапир)',
      ['имазамокс', 'имазетапир', 'имазапир', 'имазахин', 'пульсар', 'пивот', 'евро-лайтнинг', 'евролайтнинг', 'каптора', 'гермес', 'парадокс'],
      {'Рапс', 'Горчица', 'Сахарная свёкла', 'Лён', 'Гречиха', 'Подсолнечник', 'Картофель', 'Кукуруза', 'Сафлор'}, 22),
  _Residue('хлорсульфурон', ['хлорсульфурон', 'кортес', 'глин', 'финесс', 'ленок'],
      {..._dicots, 'Кукуруза'}, 24),
  _Residue('метсульфурон-метил', ['метсульфурон', 'ларен', 'магнум', 'метурон', 'зингер', 'плуггер'],
      {'Подсолнечник', 'Рапс', 'Горчица', 'Лён', 'Сахарная свёкла', 'Гречиха', 'Картофель', 'Сафлор', 'Нут', 'Чечевица'}, 14),
  _Residue('клопиралид', ['клопиралид', 'лонтрел', 'лорнет', 'агрон', 'хакер', 'гербитокс-л', 'репер'],
      {'Подсолнечник', 'Горох', 'Нут', 'Чечевица', 'Соя', 'Картофель', 'Сафлор'}, 12),
  _Residue('аминопиралид', ['аминопиралид', 'ланцелот', 'галера'],
      {'Подсолнечник', 'Горох', 'Нут', 'Чечевица', 'Соя', 'Картофель', 'Гречиха', 'Сафлор'}, 18),
  _Residue('пиклорам', ['пиклорам', 'горгон', 'трезор'], _dicots, 24),
  _Residue('атразин / тербутилазин', ['атразин', 'тербутилазин', 'симазин', 'примэкстра', 'гардо'],
      {..._dicots, ..._cereals}, 18),
];

// ---------------- история ----------------

int? _year(String season) => int.tryParse(season.trim().split(RegExp(r'[^0-9]')).first);

/// История культур поля [f]: по связке полей между сезонами (lineage) и по месту —
/// если в другом сезоне поле рисовали заново, берётся культура, росшая в центре этого поля.
FieldHistory historyOf(FieldRecord f, List<FieldRecord> all, AgroData agro) {
  final by = <int, String>{};
  final src = <int, String>{};
  for (final r in all) {
    if (r.type != MeasureType.area || r.deleted) continue;
    final y = _year(r.season);
    if (y == null || r.crop.isEmpty) continue;
    if (r.lineage == f.lineage) {
      by[y] = r.crop;
      src[y] = 'поле';
    }
  }
  final c = f.center;
  for (final r in all) {
    if (r.type != MeasureType.area || r.deleted || r.lineage == f.lineage || r.crop.isEmpty) continue;
    final y = _year(r.season);
    if (y == null || by.containsKey(y)) continue;
    if (r.allParts.any((p) => pointInField(c, p.outer, p.holes))) {
      by[y] = r.crop;
      src[y] = 'по месту';
    }
  }
  final plan = agro.plans[f.lineage];
  if (plan != null) {
    for (final e in plan.entries) {
      final y = _year(e.key);
      if (y != null && !by.containsKey(y) && e.value.isNotEmpty) {
        by[y] = e.value;
        src[y] = 'план';
      }
    }
  }
  return FieldHistory(by, src);
}

// ---------------- оценка ----------------

/// Оценка культуры [crop] на сезон [year] при истории [h].
CropScore evaluate(String crop, int year, FieldHistory h, List<WorkEntry> works) {
  final f = <Finding>[];
  final prev1 = h.at(year - 1);
  final prev2 = h.at(year - 2);
  final cInfo = cropByName(crop);

  if (crop == 'Пар') {
    var run = 0;
    for (var y = year - 1; y >= year - 6; y--) {
      final c = h.at(y);
      if (c == null || c == 'Пар' || _legumes.contains(c)) break;
      run++;
    }
    if (run >= 3) {
      f.add(Finding(Severity.good, 'Пар после $run лет без пара и бобовых — восстановит влагу и азот, очистит от сорняков', 25));
    } else {
      f.add(const Finding(Severity.info, 'Пар не даёт урожая в этом году — оправдан в засушливой зоне раз в 4–5 лет', 0));
    }
    if (prev1 == 'Пар') f.add(const Finding(Severity.warning, 'Пар два года подряд — эрозия и потеря органики', -30));
    return _result(crop, f);
  }

  // 1. повтор и срок возврата
  if (prev1 != null && prev1 == crop && crop != 'Многолетние травы' && crop != 'Кормовые') {
    if (_cereals.contains(crop)) {
      var run = 1;
      for (var y = year - 1; y >= year - 6; y--) {
        if (h.at(y) == crop) {
          run++;
        } else {
          break;
        }
      }
      f.add(Finding(run >= 3 ? Severity.critical : Severity.warning,
          '$crop $run-й год подряд: корневые гнили, злаковые сорняки, падение урожая на 15–30%', run >= 3 ? -55 : -30));
    } else if (crop == 'Кукуруза') {
      f.add(const Finding(Severity.warning, 'Кукуруза по кукурузе: допустимо 1–2 года, но растут кукурузный мотылёк и фузариоз', -20));
    } else {
      f.add(Finding(Severity.critical, '$crop второй год подряд — недопустимо (болезни, вредители, истощение)', -70));
    }
  }
  final ret = _returnYears[crop] ?? cInfo?.returnYears ?? 0;
  if (ret > 1 && !(prev1 == crop)) {
    for (var y = year - 1; y >= year - ret + 1; y--) {
      final c = h.at(y);
      if (c == null) continue;
      final sameFamily = cInfo != null && cropByName(c)?.family == cInfo.family && cInfo.family != 'Зерновые';
      if (c == crop || sameFamily) {
        f.add(Finding(Severity.critical,
            '$crop возвращается через ${year - y} г. (после «$c» в $y), нужно не раньше чем через $ret лет', -60));
        break;
      }
    }
  }
  // зерновые подряд (разные)
  if (_cereals.contains(crop) && crop != 'Овёс') {
    var run = 0;
    for (var y = year - 1; y >= year - 6; y--) {
      final c = h.at(y);
      if (c != null && _cereals.contains(c) && c != 'Просо') {
        run++;
      } else {
        break;
      }
    }
    if (run >= 2 && prev1 != crop) {
      f.add(Finding(Severity.warning, 'Зерновые ${run + 1}-й год подряд — нужен разрыв (пар, бобовые, масличные)', run >= 3 ? -35 : -15));
    }
  }

  // 2. общие болезни и вредители
  for (final g in _shared.entries) {
    final (hosts, years, why) = g.value;
    if (!hosts.contains(crop)) continue;
    for (var y = year - 1; y >= year - years; y--) {
      final c = h.at(y);
      if (c == null || c == crop) continue;
      if (hosts.contains(c)) {
        final crit = g.key == 'sclerotinia' && y == year - 1;
        f.add(Finding(crit ? Severity.critical : Severity.warning, 'После «$c» ($y): $why', crit ? -40 : -20));
        break;
      }
    }
  }

  // 3. влага
  if (prev1 != null && _drying.contains(prev1) && _needWater.contains(crop)) {
    f.add(Finding(Severity.warning,
        '«$prev1» сильно иссушает почву — ${crop.toLowerCase()} стартует на малых запасах влаги; в засушливый год потеря урожая до 30%',
        -15));
  }

  // 4. предшественник
  final pr = _predecessors[crop];
  if (pr != null && prev1 != null) {
    final (best, good, bad) = pr;
    if (best.contains(prev1)) {
      f.add(Finding(Severity.good, '«$prev1» — один из лучших предшественников для культуры «$crop»', 25));
    } else if (good.contains(prev1)) {
      f.add(Finding(Severity.good, '«$prev1» — хороший предшественник', 10));
    } else if (bad.contains(prev1) && prev1 != crop) {
      f.add(Finding(Severity.warning, '«$prev1» — плохой предшественник для культуры «$crop»', -20));
    }
  } else if (prev1 == null) {
    f.add(const Finding(Severity.info, 'Культура прошлого сезона не указана — оценка неполная', 0));
  }
  if (prev1 != null && _legumes.contains(prev1) && (_cereals.contains(crop) || crop == 'Кукуруза' || crop == 'Рапс')) {
    f.add(const Finding(Severity.good, 'Бобовые оставили 30–60 кг/га азота — можно снизить дозу азотных удобрений', 5));
  }
  if (prev1 == 'Многолетние травы' && crop == 'Картофель') {
    f.add(const Finding(Severity.warning, 'После многолетних трав много проволочника — для картофеля опасно', -25));
  }
  if (prev1 == 'Подсолнечник' && crop != 'Подсолнечник') {
    f.add(const Finding(Severity.info, 'Ожидается падалица подсолнечника — заложите гербицид против неё', 0));
  }
  if (prev2 == 'Подсолнечник' && prev1 != null && _drying.contains(prev1) && _needWater.contains(crop)) {
    f.add(const Finding(Severity.warning, 'Два иссушающих предшественника подряд — запасы влаги в метровом слое минимальны', -10));
  }

  // 5. последействие гербицидов из журнала
  final sowing = DateTime(year, crop == 'Пшеница озимая' || crop == 'Рожь' ? 8 : 5, crop == 'Пшеница озимая' || crop == 'Рожь' ? 25 : 10);
  for (final w in works) {
    if (w.kind != WorkKind.spraying && w.kind != WorkKind.other) continue;
    final text = '${w.product} ${w.operation} ${w.note}'.toLowerCase();
    for (final r in _residues) {
      if (!r.sensitive.contains(crop)) continue;
      if (!r.keys.any(text.contains)) continue;
      final months = (sowing.year - w.date.year) * 12 + sowing.month - w.date.month;
      if (months >= 0 && months < r.months) {
        f.add(Finding(Severity.critical,
            'Последействие гербицида: ${r.name} (${w.product}, ${_d(w.date)}) — для культуры «$crop» нужно ≥ ${r.months} мес., пройдёт ~$months',
            -70));
      }
    }
  }

  return _result(crop, f);
}

String _d(DateTime d) => '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';

CropScore _result(String crop, List<Finding> f) {
  var s = 70 + f.fold<int>(0, (a, x) => a + x.score);
  if (f.any((x) => x.sev == Severity.critical)) s = s.clamp(0, 34).toInt();
  f.sort((a, b) => a.sev.index.compareTo(b.sev.index));
  return CropScore(crop, s.clamp(0, 100).toInt(), f);
}

/// Все культуры справочника, отсортированные по оценке.
List<CropScore> rankCrops(int year, FieldHistory h, List<WorkEntry> works) {
  final out = [for (final c in crops) evaluate(c.name, year, h, works)];
  out.sort((a, b) => b.score.compareTo(a.score));
  return out;
}

/// Проверка структуры посевов хозяйства на сезон: культура → площадь, га.
List<Finding> structureCheck(Map<String, double> areaByCrop) {
  final total = areaByCrop.values.fold<double>(0, (a, b) => a + b);
  if (total <= 0) return [];
  double share(bool Function(String) f) =>
      areaByCrop.entries.where((e) => f(e.key)).fold<double>(0, (a, e) => a + e.value) / total * 100;
  final out = <Finding>[];
  final sun = share((c) => c == 'Подсолнечник');
  if (sun > 15) {
    out.add(Finding(Severity.warning,
        'Подсолнечник ${sun.toStringAsFixed(0)}% пашни — при возврате через 7 лет устойчиво не более 14–15%', -10));
  }
  final oil = share((c) => {'Подсолнечник', 'Рапс', 'Горчица', 'Сафлор', 'Лён', 'Соя'}.contains(c));
  if (oil > 35) out.add(Finding(Severity.warning, 'Масличные ${oil.toStringAsFixed(0)}% — высокий риск склеротиниоза в хозяйстве', -10));
  final cer = share(_cereals.contains);
  if (cer > 75) out.add(Finding(Severity.warning, 'Зерновые ${cer.toStringAsFixed(0)}% — севооборот перенасыщен злаками', -10));
  final fal = share((c) => c == 'Пар');
  final leg = share(_legumes.contains);
  if (fal + leg < 10) {
    out.add(Finding(Severity.info,
        'Пар и бобовые вместе ${(fal + leg).toStringAsFixed(0)}% — для степной зоны рекомендуют 15–25%', 0));
  }
  if (out.isEmpty) out.add(const Finding(Severity.good, 'Структура посевов сбалансирована', 0));
  return out;
}
