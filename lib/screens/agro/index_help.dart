import 'package:flutter/material.dart';

import '../../agro/ndvi.dart';
import '../../ui/theme.dart';

/// Шкала индекса: диапазон, цвет и что это значит в поле.
class _Band {
  final String range;
  final Color color;
  final String meaning;
  const _Band(this.range, this.color, this.meaning);
}

class _IndexDoc {
  final String name, full, formula, what, when;
  final List<_Band> bands;
  final List<String> tips;
  const _IndexDoc(this.name, this.full, this.formula, this.what, this.when, this.bands, this.tips);
}

const _red = Color(0xFFD73027), _orange = Color(0xFFFC8D59), _yellow = Color(0xFFFEE08B);
const _lgreen = Color(0xFF91CF60), _green = Color(0xFF1A9850), _dgreen = Color(0xFF006837), _blue = Color(0xFF4575B4);

const _docs = {
  IndexKind.ndvi: _IndexDoc(
    'NDVI',
    'Нормализованный вегетационный индекс',
    '(NIR − Red) / (NIR + Red) · каналы Sentinel-2 B08 и B04',
    'Показывает, сколько на поле живой зелёной массы. Здоровые листья сильно отражают ближний инфракрасный свет '
        'и поглощают красный — чем гуще и зеленее посев, тем выше значение.',
    'Весь сезон: всходы, кущение, оценка перезимовки, сравнение полей и участков внутри поля, прогноз урожая.',
    [
      _Band('< 0,15', _red, 'Голая почва, пар, стерня, вода, дороги'),
      _Band('0,15–0,30', _orange, 'Всходы или очень редкий посев; на сформированном посеве — сильное угнетение'),
      _Band('0,30–0,50', _yellow, 'Умеренная вегетация: кущение, изреженность, начало стресса'),
      _Band('0,50–0,70', _lgreen, 'Хороший посев'),
      _Band('0,70–0,85', _green, 'Густой, хорошо развитый посев (пик: колошение / цветение)'),
      _Band('> 0,85', _dgreen, 'Максимальная биомасса; индекс «насыщается» — различия видны хуже, смотрите NDRE'),
    ],
    [
      'Важны не абсолютные числа, а сравнение: с прошлым снимком, с соседними полями и с прошлыми годами.',
      'Снижение NDVI перед уборкой — нормальное созревание, а не проблема.',
      'Резкое падение в середине сезона — повод проверить поле: засуха, вредители, град, полегание.',
      'Пятна низкого NDVI на однородном поле — кандидаты на зоны дифференцированного внесения.',
    ],
  ),
  IndexKind.ndre: _IndexDoc(
    'NDRE',
    'Индекс красного края',
    '(NIR − RedEdge) / (NIR + RedEdge) · каналы B08 и B05',
    'Чувствителен к содержанию хлорофилла, а значит — к обеспеченности растений азотом. '
        'В отличие от NDVI, не «насыщается» на густых посевах.',
    'Середина и вторая половина сезона (выход в трубку — колошение), когда NDVI уже высокий и одинаковый по полю. '
        'Основа для подкормок азотом.',
    [
      _Band('< 0,15', _red, 'Почва или очень слабые растения'),
      _Band('0,15–0,25', _orange, 'Мало хлорофилла: вероятен недостаток азота или стресс'),
      _Band('0,25–0,35', _yellow, 'Средняя обеспеченность'),
      _Band('0,35–0,45', _lgreen, 'Хорошая обеспеченность азотом'),
      _Band('> 0,45', _green, 'Высокое содержание хлорофилла'),
    ],
    [
      'Сравнивайте зоны внутри одного поля и одной культуры — абсолютные значения зависят от сорта и фазы.',
      'Участки с NDRE заметно ниже среднего по полю при нормальном NDVI — первые кандидаты на подкормку.',
      'На ранних всходах NDRE малоинформативен — используйте NDVI.',
    ],
  ),
  IndexKind.ndmi: _IndexDoc(
    'NDMI',
    'Индекс влажности растительности',
    '(NIR − SWIR) / (NIR + SWIR) · каналы B08 и B11',
    'Показывает содержание воды в листьях. Коротковолновый инфракрасный свет поглощается водой: '
        'чем суше растения, тем ниже индекс.',
    'Засушливые периоды, контроль водного стресса, выбор полей для первоочередного полива или уборки, '
        'поиск переувлажнённых низин весной.',
    [
      _Band('< −0,2', _red, 'Сильный водный стресс или голая сухая почва'),
      _Band('−0,2…0', _orange, 'Растениям не хватает влаги'),
      _Band('0…0,2', _yellow, 'Умеренная влагообеспеченность'),
      _Band('0,2…0,4', _lgreen, 'Хорошая влагообеспеченность'),
      _Band('> 0,4', _blue, 'Высокое содержание воды; весной — возможное переувлажнение'),
    ],
    [
      'Падение NDMI раньше, чем NDVI, — ранний признак засухи: растения ещё зелёные, но уже испытывают стресс.',
      'Сравнивайте с данными о погоде (осадки, жара) на вкладке «Погода».',
    ],
  ),
};

/// Справка по вегетационным индексам. [focus] — какой индекс открыть первым.
Future<void> showIndexHelp(BuildContext context, [IndexKind? focus]) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => DefaultTabController(
      length: IndexKind.values.length + 1,
      initialIndex: focus == null ? 0 : IndexKind.values.indexOf(focus),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: .85,
        maxChildSize: .95,
        builder: (ctx, sc) => Column(children: [
          TabBar(tabs: [
            for (final k in IndexKind.values) Tab(text: k.title),
            const Tab(text: 'Советы'),
          ]),
          Expanded(
            child: TabBarView(children: [
              for (final k in IndexKind.values) _DocView(_docs[k]!),
              const _GeneralView(),
            ]),
          ),
        ]),
      ),
    ),
  );
}

class _DocView extends StatelessWidget {
  final _IndexDoc d;
  const _DocView(this.d);

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    final t = Theme.of(context).textTheme;
    return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
      Text('${d.name} — ${d.full}', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
      const SizedBox(height: 2),
      Text(d.formula, style: TextStyle(color: a.muted, fontSize: 12)),
      const SizedBox(height: 10),
      Text(d.what),
      const SizedBox(height: 10),
      Text('Когда смотреть', style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
      Text(d.when),
      const SizedBox(height: 12),
      Text('Как читать значения', style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      for (final b in d.bands)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 16,
              height: 16,
              margin: const EdgeInsets.only(top: 2, right: 8),
              decoration: BoxDecoration(color: b.color, borderRadius: BorderRadius.circular(4)),
            ),
            SizedBox(width: 78, child: Text(b.range, style: const TextStyle(fontWeight: FontWeight.w700))),
            Expanded(child: Text(b.meaning)),
          ]),
        ),
      const SizedBox(height: 8),
      Text('На практике', style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
      for (final tip in d.tips)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('•  ', style: TextStyle(color: a.gold, fontWeight: FontWeight.w900)),
            Expanded(child: Text(tip)),
          ]),
        ),
    ]);
  }
}

class _GeneralView extends StatelessWidget {
  const _GeneralView();

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    Widget sec(String h, String body) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(h, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(body),
          ]),
        );
    return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
      sec('Цвета на карте', 'Красный — низкие значения, жёлтый — средние, зелёный — высокие. '
          'Шкала у каждого индекса своя, поэтому сравнивайте NDVI с NDVI, NDRE с NDRE.'),
      sec('Облака', 'Снимки с облачностью над полем выше 30–40 % искажают значения (облака и тени дают ложные «провалы»). '
          'В списке снимков указан процент облаков — для выводов берите ясные даты.'),
      sec('Как часто', 'Sentinel-2 снимает одно место примерно раз в 5 дней; с учётом облаков реально получается 2–6 ясных снимков в месяц.'),
      sec('Мин / среднее / макс', 'Среднее — общее состояние поля. Большой разброс между минимумом и максимумом — '
          'поле неоднородное: стоит посмотреть зоны.'),
      sec('Зоны продуктивности', 'Делят поле на 3–5 участков по уровню индекса. По ним строится карта-задание '
          '(ISOXML / SHP) для дифференцированного посева или внесения удобрений.'),
      sec('Многолетний NDVI', 'Средний пиковый NDVI за несколько лет показывает устойчиво сильные и слабые места поля — '
          'это надёжнее, чем один снимок.'),
      sec('Радар, тепло, снег', 'Радар Sentinel-1 видит поле сквозь облака (полезно в пасмурную погоду и для контроля уборки). '
          'Температура поверхности Landsat помогает найти перегрев и засуху. Снежный покров MODIS — оценка перезимовки и схода снега.'),
    ]);
  }
}
