import 'package:flutter/material.dart';

import '../../agro/agro_store.dart';
import '../../data/storage.dart';
import '../../ui/widgets.dart';
import '../rotation_screen.dart';
import 'agro_common.dart';
import 'agro_dashboard.dart';
import 'alerts_screen.dart';
import 'calc_screen.dart';
import 'crop_screen.dart';
import 'economics_screen.dart';
import 'journal_screen.dart';
import 'ndvi_screen.dart';
import 'weather_screen.dart';
import 'yield_screen.dart';

/// Вкладка «Агро»: агрономия отдельно от картографических функций.
/// Каждый раздел можно скрыть в Настройках → Агро.
class AgroScreen extends StatefulWidget {
  final AppSettings settings;
  const AgroScreen({super.key, required this.settings});

  @override
  State<AgroScreen> createState() => _AgroScreenState();
}

class _AgroScreenState extends State<AgroScreen> with SafeSetState {
  int _fields = 0;
  List<FieldRecord> _seasonFields = [];
  AgroData? _data;
  double _ha = 0;
  int _works = 0;
  double? _avgYield;

  @override
  void initState() {
    super.initState();
    AgroStore.changed.addListener(_summary);
    _summary();
  }

  @override
  void dispose() {
    AgroStore.changed.removeListener(_summary);
    super.dispose();
  }

  Future<void> _summary() async {
    final s = widget.settings;
    final f = await seasonFields(s.currentSeason);
    final d = await AgroStore.load();
    var w = 0.0, g = 0.0;
    for (final x in f) {
      final h = d.harvests[x.id];
      final y = h?.yieldCha(haOf(x));
      if (y == null) continue;
      final a = h!.harvestedHa(haOf(x)) ?? haOf(x);
      w += a;
      g += y * a;
    }
    if (!mounted) return;
    setState(() {
      _fields = f.length;
      _ha = f.fold<double>(0, (a, x) => a + haOf(x));
      _seasonFields = f;
      _data = d;
      _works = d.works.where((x) => x.season == s.currentSeason).length;
      _avgYield = w > 0 ? g / w : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    void open(Widget w) async {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => w));
      _summary();
    }

    final width = MediaQuery.of(context).size.width;
    final cols = width > 900 ? 4 : (width > 560 ? 3 : 2);
    final tiles = <Widget>[
      if (s.agroJournal)
        ToolTile(
          icon: Icons.menu_book,
          title: 'Журнал работ',
          subtitle: 'Посев, обработки, удобрения, СЗР, уборка',
          onTap: () => open(JournalScreen(settings: s)),
        ),
      if (s.agroYield)
        ToolTile(
          icon: Icons.scale,
          title: 'Урожайность',
          subtitle: 'По зачётному весу рейсов или вручную',
          onTap: () => open(YieldScreen(settings: s)),
        ),
      if (s.agroCrop)
        ToolTile(
          icon: Icons.spa,
          title: 'Состояние посевов',
          subtitle: 'Фаза развития, влага в почве, прогноз урожая',
          onTap: () => open(CropOverviewScreen(settings: s)),
        ),
      if (s.agroNdvi)
        ToolTile(
          icon: Icons.satellite_alt,
          title: 'Спутник NDVI',
          subtitle: 'Состояние посевов, зоны, карты-задания',
          onTap: () => open(NdviFieldsScreen(settings: s)),
        ),
      if (s.agroRotation)
        ToolTile(
          icon: Icons.autorenew,
          title: 'Севооборот',
          subtitle: 'План, оценка предшественников, рекомендации',
          onTap: () => open(RotationScreen(settings: s)),
        ),
      if (s.agroWeather)
        ToolTile(
          icon: Icons.cloud,
          title: 'Погода',
          subtitle: 'Прогноз, окна опрыскивания, сумма температур',
          onTap: () => open(WeatherScreen(settings: s)),
        ),
      if (s.agroWeather)
        ToolTile(
          icon: Icons.thunderstorm,
          title: 'Опасная погода',
          subtitle: 'Заморозки, град, шквал, ливень, жара по полям',
          onTap: () => open(WeatherAlertsScreen(settings: s)),
        ),
      if (s.agroFires)
        ToolTile(
          icon: Icons.local_fire_department,
          title: 'Пожары',
          subtitle: 'Очаги рядом с полями (NASA FIRMS)',
          onTap: () => open(FiresScreen(settings: s)),
        ),
      if (s.agroEcon)
        ToolTile(
          icon: Icons.account_balance_wallet,
          title: 'Экономика',
          subtitle: 'Себестоимость, выручка, маржа на гектар',
          onTap: () => open(EconomicsScreen(settings: s)),
        ),
      if (s.agroCalc)
        ToolTile(
          icon: Icons.calculate,
          title: 'Калькулятор',
          subtitle: 'Семена, удобрения, баковая смесь',
          onTap: () => open(CalcScreen(settings: s)),
        ),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Агро')),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(14), children: [
          AgroBox(
            title: 'Сезон ${s.currentSeason}',
            icon: Icons.eco,
            child: Column(children: [
              InfoRow('Полей', '$_fields · ${fmtHa(_ha)}'),
              InfoRow('Записей в журнале', '$_works'),
              InfoRow('Средняя урожайность', _avgYield == null ? '—' : '${_avgYield!.toStringAsFixed(1)} ц/га'),
            ]),
          ),
          if (_data != null) AgroDashboard(settings: s, fields: _seasonFields, data: _data!),
          if (tiles.isEmpty)
            const AgroBox(child: Text('Все разделы скрыты. Включите нужные в Настройки → Агро.'))
          else
            GridView.count(
              crossAxisCount: cols,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: s.largeUi || s.cabMode ? .9 : 1.05,
              children: tiles,
            ),
        ]),
      ),
    );
  }
}
