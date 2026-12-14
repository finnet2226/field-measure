import 'package:flutter/material.dart';

import '../../agro/agro_store.dart';
import '../../data/storage.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'agro_common.dart';

/// Урожайность полей: по зачётному весу рейсов или введённая вручную.
class YieldScreen extends StatefulWidget {
  final AppSettings settings;
  const YieldScreen({super.key, required this.settings});

  @override
  State<YieldScreen> createState() => _YieldScreenState();
}

class _YieldScreenState extends State<YieldScreen> with SafeSetState {
  late String _season = widget.settings.currentSeason;
  List<FieldRecord> _fields = [];
  List<FieldRecord> _all = [];
  AgroData? _d;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final d = await AgroStore.load();
    final f = await seasonFields(_season, includeArchived: true);
    final all = (await FieldStore.load()).where((x) => x.type == MeasureType.area).toList();
    if (mounted) {
      setState(() {
        _d = d;
        _fields = f;
        _all = all;
      });
    }
  }

  /// Урожайность этого же поля в прошлом сезоне (по связке сезонов).
  double? _prevYield(FieldRecord f) {
    final y = int.tryParse(f.season);
    if (y == null || _d == null) return null;
    final prev = _all.where((r) => r.lineage == f.lineage && r.season == '${y - 1}').firstOrNull;
    if (prev == null) return null;
    return _d!.harvests[prev.id]?.yieldCha(haOf(prev));
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    final a = Agro.of(context);
    // итоги по культурам
    final byCrop = <String, (double, double)>{}; // культура → (площадь, валовой сбор т)
    if (d != null) {
      for (final f in _fields) {
        final h = d.harvests[f.id];
        if (h == null) continue;
        final y = h.yieldCha(haOf(f));
        if (y == null) continue;
        final area = h.harvestedHa(haOf(f)) ?? haOf(f);
        final c = (f.crop.isEmpty ? 'без культуры' : f.crop);
        final cur = byCrop[c] ?? (0.0, 0.0);
        byCrop[c] = (cur.$1 + area, cur.$2 + h.grossT(haOf(f)));
      }
    }
    return Scaffold(
      appBar: AppBar(
        title: Text('Урожайность · $_season'),
        actions: [
          IconButton(
            icon: const Icon(Icons.event),
            tooltip: 'Сезон',
            onPressed: () async {
              final seasons = await allSeasons();
              if (!context.mounted) return;
              final s = await showDialog<String>(
                context: context,
                builder: (ctx) => SimpleDialog(title: const Text('Сезон'), children: [
                  for (final x in seasons.reversed) SimpleDialogOption(onPressed: () => Navigator.pop(ctx, x), child: Text(x)),
                ]),
              );
              if (s != null) {
                _season = s;
                _load();
              }
            },
          ),
        ],
      ),
      body: AgroBackground(
        child: d == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(padding: const EdgeInsets.all(12), children: [
                if (byCrop.isNotEmpty)
                  AgroBox(
                    title: 'Итоги сезона',
                    icon: Icons.summarize,
                    child: Column(children: [
                      for (final e in byCrop.entries)
                        InfoRow(e.key,
                            '${(e.value.$2 * 10 / e.value.$1).toStringAsFixed(1)} ц/га · ${e.value.$2.toStringAsFixed(1)} т · ${fmtHa(e.value.$1)}'),
                    ]),
                  ),
                if (_fields.isEmpty) const AgroBox(child: Text('В этом сезоне нет полей')),
                for (final f in _fields)
                  Builder(builder: (_) {
                    final h = d.harvests[f.id];
                    final y = h?.yieldCha(haOf(f));
                    final prev = _prevYield(f);
                    return AgroBox(
                      margin: const EdgeInsets.only(bottom: 8),
                      onTap: () async {
                        await Navigator.push(context,
                            MaterialPageRoute(builder: (_) => HarvestEditor(settings: widget.settings, field: f)));
                        _load();
                      },
                      child: Row(children: [
                        Container(width: 6, height: 48, color: cropColor(f.crop)),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(f.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                            Text('${f.crop.isEmpty ? 'культура не указана' : f.crop} · ${fmtHa(haOf(f))}',
                                style: TextStyle(color: a.muted, fontSize: 13)),
                            if (h != null && !h.isEmpty)
                              Text(
                                  [
                                    if (h.harvestedHa(haOf(f)) != null && h.mode != HarvestMode.manual)
                                      'убрано ${fmtHa(h.harvestedHa(haOf(f))!)}',
                                    if (h.grossT(haOf(f)) > 0) 'валовой ${h.grossT(haOf(f)).toStringAsFixed(2)} т',
                                    if (h.mode == HarvestMode.loads) 'рейсов ${h.loads.length}',
                                  ].join(' · '),
                                  style: TextStyle(color: a.muted, fontSize: 13)),
                          ]),
                        ),
                        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                          Text(y == null ? '—' : '${y.toStringAsFixed(1)} ц/га',
                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
                          if (y != null && prev != null)
                            Text('${y >= prev ? '▲' : '▼'} ${(y - prev).abs().toStringAsFixed(1)} к прошлому году',
                                style: TextStyle(fontSize: 12, color: y >= prev ? a.good : a.bad)),
                          if (h != null && !h.isEmpty)
                            Text(h.mode.title.toLowerCase(), style: TextStyle(fontSize: 11, color: a.muted)),
                        ]),
                      ]),
                    );
                  }),
              ]),
      ),
    );
  }
}

/// Урожай одного поля: рейсы с зачётным весом или ручной ввод.
class HarvestEditor extends StatefulWidget {
  final AppSettings settings;
  final FieldRecord field;
  const HarvestEditor({super.key, required this.settings, required this.field});

  @override
  State<HarvestEditor> createState() => _HarvestEditorState();
}

class _HarvestEditorState extends State<HarvestEditor> with SafeSetState {
  Harvest? _h;
  HarvestMode _mode = HarvestMode.fact;
  final _manualC = TextEditingController();
  final _areaC = TextEditingController();
  final _grossC = TextEditingController();

  FieldRecord get f => widget.field;

  @override
  void initState() {
    super.initState();
    AgroStore.load().then((d) {
      final h = d.harvests[f.id] ?? Harvest(fieldId: f.id, lineage: f.lineage, season: f.season, crop: f.crop);
      if (!mounted) return;
      setState(() {
        _h = h;
        _mode = h.mode;
        _manualC.text = h.manualYield?.toStringAsFixed(1) ?? '';
        _areaC.text = h.areaHa == null ? '' : _num(h.areaHa!, 2);
        _grossC.text = h.grossKg == null ? '' : h.grossKg!.toStringAsFixed(0);
      });
    });
  }

  @override
  void dispose() {
    _manualC.dispose();
    _areaC.dispose();
    _grossC.dispose();
    super.dispose();
  }

  static String _num(double v, int d) {
    final t = v.toStringAsFixed(d);
    return t.contains('.') ? t.replaceFirst(RegExp(r'\.?0+$'), '') : t;
  }

  /// Состояние из полей ввода (для живого пересчёта и сохранения).
  Harvest _draft() {
    final h = _h!;
    final ar = parseNum(_areaC.text);
    final gk = parseNum(_grossC.text);
    return Harvest(
      fieldId: f.id,
      lineage: f.lineage,
      season: f.season,
      crop: f.crop,
      loads: h.loads,
      mode: _mode,
      manualYield: _mode == HarvestMode.manual ? parseNum(_manualC.text) : null,
      areaHa: (ar != null && ar > 0) ? ar : null,
      grossKg: (_mode == HarvestMode.fact && gk != null && gk > 0) ? gk : null,
    );
  }

  Future<void> _save() async {
    final area = haOf(f);
    final h = _draft();
    if ((h.areaHa ?? 0) > area * 1.05 && area > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Убрано больше площади поля'),
          content: Text('Указано ${fmtHa(h.areaHa!)}, а поле ${fmtHa(area)}. Сохранить всё равно?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Исправить')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Сохранить')),
          ],
        ),
      );
      if (ok != true) return;
    }
    final d = await AgroStore.load();
    if (h.isEmpty) {
      d.harvests.remove(f.id);
    } else {
      d.harvests[f.id] = h;
    }
    await AgroStore.save(d);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _editLoad([int? i]) async {
    final l = i == null ? HarvestLoad(date: DateTime.now()) : _h!.loads[i];
    final net = TextEditingController(text: l.netKg > 0 ? l.netKg.toStringAsFixed(0) : '');
    final cr = TextEditingController(text: l.creditKg > 0 ? l.creditKg.toStringAsFixed(0) : '');
    final ha = TextEditingController(text: l.areaHa > 0 ? _num(l.areaHa, 2) : '');
    final note = TextEditingController(text: l.note);
    var date = l.date;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(i == null ? 'Рейс' : 'Рейс ${i + 1}'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.event),
                title: Text(dmy(date)),
                onTap: () async {
                  final d = await showDatePicker(context: ctx, initialDate: date, firstDate: DateTime(2000), lastDate: DateTime.now());
                  if (d != null) setS(() => date = d);
                },
              ),
              TextField(
                controller: cr,
                keyboardType: TextInputType.number,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Зачётный вес, кг',
                  helperText: 'После скидок на влажность и сорность. Если пусто — берётся нетто',
                  helperMaxLines: 2,
                ),
              ),
              TextField(
                controller: net,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Вес нетто (физический), кг'),
              ),
              TextField(
                controller: ha,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Убрано под этот рейс, га',
                  helperText: 'Необязательно. Если указать — урожайность считается по убранной площади',
                  helperMaxLines: 2,
                ),
              ),
              TextField(controller: note, decoration: const InputDecoration(labelText: 'ТТН / машина / заметка')),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('OK')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    l
      ..date = date
      ..netKg = parseNum(net.text) ?? 0
      ..creditKg = parseNum(cr.text) ?? 0
      ..areaHa = parseNum(ha.text) ?? 0
      ..note = note.text.trim();
    setState(() {
      if (i == null) _h!.loads.add(l);
    });
  }

  Widget _numField(TextEditingController c, String label, {String? hint, String? helper, bool decimal = true}) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: TextField(
          controller: c,
          keyboardType: TextInputType.numberWithOptions(decimal: decimal),
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(labelText: label, hintText: hint, helperText: helper, helperMaxLines: 2),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final h0 = _h;
    final a = Agro.of(context);
    final area = haOf(f);
    final h = h0 == null ? null : _draft();
    final y = h?.yieldCha(area);
    final done = h?.harvestedHa(area);
    final left = h?.leftHa(area) ?? area;
    final fc = h?.forecastFieldT(area);
    return Scaffold(
      appBar: AppBar(title: Text('Урожай: ${f.name}'), actions: [IconButton(onPressed: h == null ? null : _save, icon: const Icon(Icons.check))]),
      floatingActionButton: _mode != HarvestMode.loads || h == null
          ? null
          : FloatingActionButton.extended(onPressed: () => _editLoad(), icon: const Icon(Icons.add), label: const Text('Рейс')),
      body: h == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.fromLTRB(14, 10, 14, 90), children: [
              AgroBox(
                child: Column(children: [
                  Text(y == null ? '— ц/га' : '${y.toStringAsFixed(1)} ц/га',
                      style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
                  Text('${f.crop.isEmpty ? 'культура не указана' : f.crop} · поле ${fmtHa(area)}', style: TextStyle(color: a.muted)),
                  if (_mode != HarvestMode.manual && h.collectedKg > 0)
                    Text('Собрано ${(h.collectedKg / 1000).toStringAsFixed(3)} т'
                        '${done != null ? ' с ${fmtHa(done)}' : ''}', style: TextStyle(color: a.muted)),
                  if (_mode != HarvestMode.manual && done != null && area > 0) ...[
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(value: (done / area).clamp(0.0, 1.0).toDouble(), minHeight: 8),
                    ),
                    const SizedBox(height: 4),
                    Text(left > 0.01
                        ? 'Убрано ${(done / area * 100).clamp(0, 100).toStringAsFixed(0)} % · осталось ${fmtHa(left)}'
                            '${fc != null ? '\nОжидается со всего поля ≈ ${fc.toStringAsFixed(1)} т' : ''}'
                        : 'Поле убрано полностью', textAlign: TextAlign.center, style: TextStyle(color: a.muted, fontSize: 13)),
                  ],
                ]),
              ),
              SegmentedButton<HarvestMode>(
                segments: const [
                  ButtonSegment(value: HarvestMode.fact, icon: Icon(Icons.agriculture), label: Text('По факту')),
                  ButtonSegment(value: HarvestMode.loads, icon: Icon(Icons.scale), label: Text('Рейсы')),
                  ButtonSegment(value: HarvestMode.manual, icon: Icon(Icons.edit_outlined), label: Text('Вручную')),
                ],
                selected: {_mode},
                onSelectionChanged: (v) => setState(() => _mode = v.first),
              ),
              const SizedBox(height: 6),
              switch (_mode) {
                HarvestMode.fact => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text('Урожайность = валовой сбор, кг ÷ 100 ÷ убранная площадь, га',
                        style: TextStyle(color: a.muted, fontSize: 12)),
                    _numField(_areaC, 'Фактически убрано, га',
                        hint: area.toStringAsFixed(2), helper: 'Сколько гектаров уже обмолочено'),
                    _numField(_grossC, 'Валовой сбор с этой площади, кг',
                        decimal: false, helper: 'Сумма по весовой (зачётный вес) за убранную площадь'),
                    if (_areaC.text.trim().isEmpty && _grossC.text.trim().isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text('Укажите убранную площадь — без неё урожайность не считается',
                            style: TextStyle(color: a.bad, fontSize: 12)),
                      ),
                  ]),
                HarvestMode.manual => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    _numField(_manualC, 'Урожайность, ц/га'),
                    _numField(_areaC, 'Убранная площадь, га', hint: area.toStringAsFixed(2), helper: 'Пусто — вся площадь поля'),
                  ]),
                HarvestMode.loads => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    _numField(_areaC, 'Фактически убрано, га',
                        hint: h.loadsHa > 0 ? _num(h.loadsHa, 2) : area.toStringAsFixed(2),
                        helper: h.loadsHa > 0 ? 'Пусто — сумма площадей рейсов' : 'Пусто — вся площадь поля'),
                    const SizedBox(height: 10),
                    if (h.loads.isEmpty)
                      Text('Добавьте рейсы с поля: дата и зачётный вес из весовой (Автовесы).', style: TextStyle(color: a.muted)),
                    for (var i = 0; i < h.loads.length; i++)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: CircleAvatar(child: Text('${i + 1}')),
                        title: Text('${h.loads[i].kg.toStringAsFixed(0)} кг'),
                        subtitle: Text([
                          dmy(h.loads[i].date),
                          if (h.loads[i].areaHa > 0) fmtHa(h.loads[i].areaHa),
                          if (h.loads[i].netKg > 0) 'нетто ${h.loads[i].netKg.toStringAsFixed(0)}',
                          if (h.loads[i].note.isNotEmpty) h.loads[i].note,
                        ].join(' · ')),
                        onTap: () => _editLoad(i),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => setState(() => _h!.loads.removeAt(i)),
                        ),
                      ),
                  ]),
              },
              const SizedBox(height: 16),
              FilledButton.icon(onPressed: _save, icon: const Icon(Icons.save_outlined), label: const Text('Сохранить')),
            ]),
    );
  }
}
