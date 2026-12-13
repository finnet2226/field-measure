import 'package:flutter/material.dart';

import '../../agro/agro_store.dart';
import '../../agro/crop_model.dart';
import '../../data/storage.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'agro_common.dart';
import 'ndvi_screen.dart';

/// Почвы: доступная влага метрового слоя при полной влагоёмкости, мм.
const soilTypes = <(String, double)>[
  ('Чернозём обыкновенный', 170.0),
  ('Чернозём южный', 150.0),
  ('Тёмно-каштановая', 130.0),
  ('Каштановая', 110.0),
  ('Светло-каштановая / супесь', 85.0),
];

/// Параметры поля для модели: дата посева, почва, весенний запас влаги.
class FieldParams {
  DateTime sowing;
  bool sowingFromJournal;
  double taw;
  double? startMm; // null — рассчитать по зимним осадкам
  FieldParams(this.sowing, this.sowingFromJournal, this.taw, this.startMm);
}

FieldParams paramsOf(FieldRecord f, AgroData d) {
  final p = d.params[f.id] ?? {};
  final y = int.tryParse(f.season) ?? DateTime.now().year;
  DateTime? sow = DateTime.tryParse('${p['sowing'] ?? ''}');
  var fromJ = false;
  if (sow == null) {
    final s = d.worksFor(f).where((w) => w.kind == WorkKind.sowing).map((w) => w.date).toList()..sort();
    if (s.isNotEmpty) {
      sow = s.first;
      fromJ = true;
    }
  }
  return FieldParams(
    sow ?? DateTime(y, 5, 15),
    fromJ,
    ((p['taw'] ?? 150) as num).toDouble(),
    (p['startMm'] as num?)?.toDouble(),
  );
}

/// Пары (пик NDVI, урожай) по полям прошлых сезонов.
List<(String, double, double?)> farmHistory(List<FieldRecord> all, AgroData d, String currentSeason) => [
      for (final f in all)
        if (f.season != currentSeason && f.crop.isNotEmpty && d.harvests[f.id] != null)
          (f.crop, peakNdvi(d.ndvi[f.id] ?? []), d.harvests[f.id]!.yieldCha(haOf(f))),
    ];

class _Row {
  final FieldRecord f;
  CropStatus? st;
  YieldForecast? yf;
  String? err;
  _Row(this.f);
}

/// Обзор: фаза, влага и прогноз урожая по всем полям сезона.
class CropOverviewScreen extends StatefulWidget {
  final AppSettings settings;
  const CropOverviewScreen({super.key, required this.settings});

  @override
  State<CropOverviewScreen> createState() => _CropOverviewScreenState();
}

class _CropOverviewScreenState extends State<CropOverviewScreen> with SafeSetState {
  final _rows = <_Row>[];
  bool _busy = false;
  int _done = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = widget.settings;
    final fields = (await seasonFields(s.currentSeason)).where((f) => f.crop.isNotEmpty && f.crop != 'Пар').toList();
    final all = (await FieldStore.load()).where((f) => f.type == MeasureType.area).toList();
    final d = await AgroStore.load();
    final hist = farmHistory(all, d, s.currentSeason);
    setState(() {
      _rows
        ..clear()
        ..addAll(fields.map(_Row.new));
      _busy = true;
      _done = 0;
    });
    // погода общая для полей в радиусе ~10 км
    final cacheW = <String, List<DayWx>>{};
    final cacheWinter = <String, double?>{};
    for (final r in _rows) {
      if (!mounted) return;
      try {
        final pr = paramsOf(r.f, d);
        final c = r.f.center;
        final key = '${(c.latitude * 10).round()}_${(c.longitude * 10).round()}_${pr.sowing.year}';
        final from = DateTime(pr.sowing.year, pr.sowing.month, pr.sowing.day);
        final cacheKey = '${key}_${from.month}_${from.day}';
        cacheW[cacheKey] ??= await dailyWeather(c, from);
        if (!cacheWinter.containsKey(key)) cacheWinter[key] = await winterPrecip(c, pr.sowing.year);
        final start = pr.startMm ?? springReserve(cacheWinter[key], pr.taw);
        r.st = cropStatus(crop: r.f.crop, sowing: pr.sowing, days: cacheW[cacheKey]!, tawMm: pr.taw, startMm: start);
        final pk = peakNdvi(d.ndvi[r.f.id] ?? []);
        r.yf = forecastYield(r.f.crop, pk, trainingPairs(r.f.crop, hist),
            stressDays: r.st!.stressDays, progress: r.st!.phase?.progress ?? 0.5);
      } catch (e) {
        r.err = '$e';
      }
      if (mounted) setState(() => _done++);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text('Состояние посевов · ${widget.settings.currentSeason}'),
        actions: [IconButton(onPressed: _busy ? null : _load, icon: const Icon(Icons.refresh))],
      ),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(12), children: [
          if (_busy) ...[
            LinearProgressIndicator(value: _rows.isEmpty ? null : _done / _rows.length),
            Text('Расчёт: $_done из ${_rows.length}', style: TextStyle(color: a.muted)),
          ],
          if (!_busy && _rows.isEmpty)
            const AgroBox(child: Text('Нет полей текущего сезона с указанной культурой.')),
          for (final r in _rows)
            AgroBox(
              margin: const EdgeInsets.only(bottom: 8),
              onTap: () async {
                await Navigator.push(
                    context, MaterialPageRoute(builder: (_) => CropScreen(settings: widget.settings, field: r.f)));
                _load();
              },
              child: Row(children: [
                Container(width: 6, height: 56, color: cropColor(r.f.crop)),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${r.f.name} · ${r.f.crop}', style: const TextStyle(fontWeight: FontWeight.w700)),
                    if (r.err != null) Text(r.err!, style: TextStyle(color: a.bad, fontSize: 12)),
                    if (r.st?.phase != null)
                      Text('Фаза: ${r.st!.pheno!.phases[r.st!.phase!.index].name}', style: const TextStyle(fontSize: 13)),
                    if (r.st != null)
                      Text('Влага: ${r.st!.nowMm.round()} мм (${r.st!.nowPct.round()}%) · дней засухи ${r.st!.stressDays}',
                          style: TextStyle(fontSize: 13, color: _waterColor(r.st!.nowPct, a))),
                  ]),
                ),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text(r.yf == null ? '—' : '${r.yf!.value.toStringAsFixed(1)}',
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
                  Text(r.yf == null ? 'нет NDVI' : 'ц/га прогноз', style: TextStyle(fontSize: 11, color: a.muted)),
                ]),
              ]),
            ),
        ]),
      ),
    );
  }
}

Color _waterColor(double pct, Agro a) => pct < 30 ? a.bad : (pct < 50 ? Colors.orange : a.good);

/// Одно поле: фазы, советы, влага, прогноз урожая.
class CropScreen extends StatefulWidget {
  final AppSettings settings;
  final FieldRecord field;
  const CropScreen({super.key, required this.settings, required this.field});

  @override
  State<CropScreen> createState() => _CropScreenState();
}

class _CropScreenState extends State<CropScreen> with SafeSetState {
  FieldParams? _p;
  CropStatus? _st;
  YieldForecast? _yf;
  double _peak = double.nan;
  double? _winter;
  bool _busy = false;
  String? _err;
  List<DayWx> _days = [];

  FieldRecord get f => widget.field;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool refetch = true}) async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final d = await AgroStore.load();
      final p = paramsOf(f, d);
      if (refetch || _days.isEmpty) {
        _days = await dailyWeather(f.center, DateTime(p.sowing.year, p.sowing.month, p.sowing.day));
        _winter = await winterPrecip(f.center, p.sowing.year);
      }
      final start = p.startMm ?? springReserve(_winter, p.taw);
      final st = cropStatus(crop: f.crop, sowing: p.sowing, days: _days, tawMm: p.taw, startMm: start);
      final all = (await FieldStore.load()).where((x) => x.type == MeasureType.area).toList();
      final hist = farmHistory(all, d, f.season);
      final pk = peakNdvi(d.ndvi[f.id] ?? []);
      setState(() {
        _p = p;
        _st = st;
        _peak = pk;
        _yf = forecastYield(f.crop, pk, trainingPairs(f.crop, hist),
            stressDays: st.stressDays, progress: st.phase?.progress ?? 0.5);
      });
    } catch (e) {
      setState(() => _err = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveParam(String k, Object? v) async {
    final d = await AgroStore.load();
    final m = d.params.putIfAbsent(f.id, () => {});
    if (v == null) {
      m.remove(k);
    } else {
      m[k] = v;
    }
    await AgroStore.save(d);
  }

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    final st = _st;
    final p = _p;
    final ph = st?.phase;
    final pheno = st?.pheno;
    return Scaffold(
      appBar: AppBar(
        title: Text('${f.name} · ${f.crop}'),
        actions: [IconButton(onPressed: _busy ? null : _load, icon: const Icon(Icons.refresh))],
      ),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(12), children: [
          if (_busy) const LinearProgressIndicator(),
          if (_err != null) AgroBox(child: Text(_err!, style: TextStyle(color: a.bad))),
          if (p != null)
            AgroBox(
              title: 'Посев',
              icon: Icons.grass,
              child: Column(children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('Дата посева: ${dmy(p.sowing)}'),
                  subtitle: Text(p.sowingFromJournal
                      ? 'из журнала работ'
                      : (widget.field.crop.isEmpty ? '' : 'укажите точную дату — от неё считаются фазы')),
                  trailing: const Icon(Icons.edit_calendar),
                  onTap: () async {
                    final d = await showDatePicker(
                      context: context,
                      initialDate: p.sowing.isAfter(DateTime.now()) ? DateTime.now() : p.sowing,
                      firstDate: DateTime(p.sowing.year - 1, 8),
                      lastDate: DateTime.now(),
                    );
                    if (d == null) return;
                    await _saveParam('sowing', d.toIso8601String());
                    _load();
                  },
                ),
                if (st != null && pheno != null)
                  InfoRow('Сумма эффективных температур', '${st.phase!.gdd.round()} °C (выше ${pheno.base.round()}°)'),
              ]),
            ),
          if (pheno == null && st != null)
            const AgroBox(child: Text('Для этой культуры фазы развития не заданы — доступен только расчёт влаги.')),
          if (ph != null && pheno != null)
            AgroBox(
              title: 'Фаза развития',
              icon: Icons.timeline,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(pheno.phases[ph.index].name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                LinearProgressIndicator(value: ph.progress, minHeight: 8),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: a.gold.withValues(alpha: .15), borderRadius: BorderRadius.circular(10)),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(Icons.lightbulb, color: a.gold),
                    const SizedBox(width: 8),
                    Expanded(child: Text(pheno.phases[ph.index].tip)),
                  ]),
                ),
                const SizedBox(height: 8),
                for (var k = 0; k < pheno.phases.length; k++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Icon(
                        k < ph.index
                            ? Icons.check_circle
                            : (k == ph.index ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                        size: 18,
                        color: k <= ph.index ? a.good : a.muted,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(pheno.phases[k].name,
                              style: TextStyle(fontWeight: k == ph.index ? FontWeight.w800 : FontWeight.w500)),
                          if (k == ph.index + 1)
                            Text(pheno.phases[k].tip, style: TextStyle(color: a.muted, fontSize: 12)),
                        ]),
                      ),
                      Text(
                        k <= ph.index
                            ? '${pheno.phases[k].gdd.round()}°'
                            : (ph.eta[k] == null ? '${pheno.phases[k].gdd.round()}°' : '≈ ${dm(ph.eta[k]!)}'),
                        style: TextStyle(color: a.muted, fontSize: 12),
                      ),
                    ]),
                  ),
                Text('Даты следующих фаз — по прогнозу на неделю и средней температуре последних дней.',
                    style: TextStyle(color: a.muted, fontSize: 11)),
              ]),
            ),
          if (st != null && p != null) _water(st, p, a),
          AgroBox(
            title: 'Прогноз урожайности',
            icon: Icons.insights,
            child: _yf == null
                ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text(_peak.isNaN
                        ? 'Нужны снимки NDVI этого поля за сезон.'
                        : 'Для культуры «${f.crop}» нет зависимости — внесите урожай прошлых лет и NDVI тех полей.'),
                    const SizedBox(height: 6),
                    OutlinedButton.icon(
                      onPressed: () async {
                        await Navigator.push(
                            context, MaterialPageRoute(builder: (_) => NdviScreen(settings: widget.settings, field: f)));
                        _load(refetch: false);
                      },
                      icon: const Icon(Icons.satellite_alt),
                      label: const Text('Загрузить NDVI'),
                    ),
                  ])
                : Column(children: [
                    Text('${_yf!.value.toStringAsFixed(1)} ц/га',
                        style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
                    Text('вероятно ${_yf!.lo.toStringAsFixed(0)}–${_yf!.hi.toStringAsFixed(0)} ц/га', style: TextStyle(color: a.muted)),
                    InfoRow('Пик NDVI', _yf!.peakNdvi.toStringAsFixed(2)),
                    InfoRow('Валовой сбор', '${(_yf!.value * haOf(f) / 10).toStringAsFixed(1)} т'),
                    InfoRow('Метод', _yf!.method),
                    if (st != null && st.stressDays > 0) InfoRow('Учтены дни засухи', '${st.stressDays}'),
                    Text(
                      'Точность растёт, когда в «Урожайности» заполнены прошлые сезоны, а у тех полей загружен NDVI: '
                      'с 3 и более парами строится своя зависимость хозяйства.',
                      style: TextStyle(color: a.muted, fontSize: 12),
                    ),
                  ]),
          ),
        ]),
      ),
    );
  }

  Widget _water(CropStatus st, FieldParams p, Agro a) {
    final pct = st.nowPct;
    final fc = st.water.where((w) => w.forecast).toList();
    final trend = fc.isEmpty ? null : fc.last.mm - st.nowMm;
    final soil = soilTypes.where((x) => x.$2 == p.taw).firstOrNull;
    return AgroBox(
      title: 'Продуктивная влага (метровый слой)',
      icon: Icons.water,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Text('${st.nowMm.round()} мм', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
          const SizedBox(width: 8),
          Text('${pct.round()}% от наибольшей', style: TextStyle(color: _waterColor(pct, a), fontWeight: FontWeight.w700)),
        ]),
        Text(
          pct < 30
              ? 'Сильная засуха: растения угнетены, ожидается потеря урожая'
              : pct < 50
                  ? 'Умеренный дефицит влаги — следите за прогнозом осадков'
                  : pct < 80
                      ? 'Влаги достаточно'
                      : 'Почва хорошо увлажнена',
          style: TextStyle(color: _waterColor(pct, a)),
        ),
        if (trend != null)
          Text(
            'Через неделю ≈ ${fc.last.mm.round()} мм (${trend >= 0 ? '+' : ''}${trend.round()} мм по прогнозу)',
            style: TextStyle(color: a.muted, fontSize: 13),
          ),
        const SizedBox(height: 6),
        LineChart(
          points: [for (final w in st.water) (w.d, w.mm)],
          minY: 0,
          maxY: st.taw,
          color: Colors.lightBlue,
          height: 150,
          fmtY: (v) => '${v.round()}',
        ),
        InfoRow('Осадки с посева', '${st.seasonPrecip.round()} мм'),
        InfoRow('Дней с влагой < 40%', '${st.stressDays}'),
        InfoRow('Весенний запас', '${st.startMm.round()} мм${p.startMm == null ? ' (по зимним осадкам${_winter == null ? '' : ' ${_winter!.round()} мм'})' : ''}'),
        const SizedBox(height: 6),
        DropdownButtonFormField<double>(
          // ignore: deprecated_member_use
          value: soil?.$2,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Почва'),
          items: [for (final s in soilTypes) DropdownMenuItem(value: s.$2, child: Text('${s.$1} · ${s.$2.round()} мм'))],
          onChanged: (v) async {
            if (v == null) return;
            await _saveParam('taw', v);
            _load(refetch: false);
          },
        ),
        TextButton(
          onPressed: () async {
            final c = TextEditingController(text: st.startMm.round().toString());
            final v = await showDialog<String>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Весенний запас влаги, мм'),
                content: TextField(
                  controller: c,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(helperText: 'По данным замера влажности; пусто — рассчитать', helperMaxLines: 2),
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
                  FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
                ],
              ),
            );
            if (v == null) return;
            await _saveParam('startMm', parseNum(v));
            _load(refetch: false);
          },
          child: const Text('Задать весенний запас вручную'),
        ),
        Text(
          'Расчёт: осадки минус испаряемость (ET₀) с учётом фазы культуры; дожди меньше 5 мм почти не пополняют запас. '
          'Это модель — для точной оценки сверяйте с замерами влажности почвы.',
          style: TextStyle(color: a.muted, fontSize: 11),
        ),
      ]),
    );
  }
}

