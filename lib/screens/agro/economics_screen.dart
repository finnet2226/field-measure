import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../agro/agro_store.dart';
import '../../agro/economics.dart';
import '../../data/storage.dart';
import '../../data/xlsx.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'agro_common.dart';

/// Себестоимость и маржа полей и культур за сезон.
class EconomicsScreen extends StatefulWidget {
  final AppSettings settings;
  const EconomicsScreen({super.key, required this.settings});

  @override
  State<EconomicsScreen> createState() => _EconomicsScreenState();
}

class _EconomicsScreenState extends State<EconomicsScreen> with SafeSetState {
  late String _season = widget.settings.currentSeason;
  List<FieldEcon> _rows = [];
  bool _loading = true;

  String get cur => widget.settings.currency;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final fields = await seasonFields(_season, includeArchived: true);
    final d = await AgroStore.load();
    final rows = [for (final f in fields) fieldEconomics(f, d)]..sort((a, b) => b.marginHa.compareTo(a.marginHa));
    if (mounted) {
      setState(() {
        _rows = rows;
        _loading = false;
      });
    }
  }

  Future<void> _export() async {
    final rows = <List<Object?>>[
      for (final r in _rows)
        [
          r.f.name, r.f.crop, r.ha, r.yieldCha, r.grossT, r.byCat['Семена'] ?? 0.0, r.byCat['Удобрения'] ?? 0.0,
          r.byCat['СЗР'] ?? 0.0, r.byCat['Работы'] ?? 0.0, r.byCat['Аренда'] ?? 0.0,
          (r.byCat['Материалы'] ?? 0.0) + (r.byCat['Прочее'] ?? 0.0), r.cost, r.revenue, r.margin, r.costHa, r.marginHa,
          r.costPerT, r.missing.join('; '),
        ]
    ];
    final bytes = buildXlsx([
      (
        'Экономика $_season',
        ['Поле', 'Культура', 'Площадь, га', 'Урожайность, ц/га', 'Валовой сбор, т', 'Семена', 'Удобрения', 'СЗР',
          'Работы', 'Аренда', 'Прочее', 'Затраты всего', 'Выручка', 'Маржа', 'Затраты на га', 'Маржа на га',
          'Себестоимость тонны', 'Не хватает данных'],
        rows,
        [24, 16, 11, 12, 12, 12, 12, 12, 12, 12, 12, 14, 14, 14, 12, 12, 14, 30],
      ),
    ]);
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/Economics_$_season.xlsx');
    await f.writeAsBytes(bytes);
    await Share.shareXFiles([XFile(f.path, mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')]);
  }

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    final cost = _rows.fold<double>(0, (x, r) => x + r.cost);
    final rev = _rows.fold<double>(0, (x, r) => x + r.revenue);
    final ha = _rows.fold<double>(0, (x, r) => x + r.ha);
    // по культурам
    final byCrop = <String, (double, double, double, double)>{}; // га, затраты, выручка, тонн
    for (final r in _rows) {
      final c = r.f.crop.isEmpty ? 'без культуры' : r.f.crop;
      final v = byCrop[c] ?? (0.0, 0.0, 0.0, 0.0);
      byCrop[c] = (v.$1 + r.ha, v.$2 + r.cost, v.$3 + r.revenue, v.$4 + r.grossT);
    }
    final missing = {for (final r in _rows) ...r.missing}.where((m) => m != 'урожай').toSet();
    return Scaffold(
      appBar: AppBar(
        title: Text('Экономика · $_season'),
        actions: [
          IconButton(
            tooltip: 'Цены и ставки',
            icon: const Icon(Icons.price_change),
            onPressed: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => PricesScreen(settings: widget.settings, season: _season)));
              _load();
            },
          ),
          IconButton(tooltip: 'В Excel', icon: const Icon(Icons.table_view), onPressed: _rows.isEmpty ? null : _export),
          IconButton(
            tooltip: 'Сезон',
            icon: const Icon(Icons.event),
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
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(padding: const EdgeInsets.all(12), children: [
                AgroBox(
                  title: 'Итого по хозяйству',
                  icon: Icons.account_balance_wallet,
                  child: Column(children: [
                    InfoRow('Площадь', fmtHa(ha)),
                    InfoRow('Затраты', '${money(cost, cur)} (${money(ha > 0 ? cost / ha : 0, cur)}/га)'),
                    InfoRow('Выручка', money(rev, cur)),
                    InfoRow('Маржа', '${money(rev - cost, cur)} (${money(ha > 0 ? (rev - cost) / ha : 0, cur)}/га)'),
                    if (rev > 0) InfoRow('Рентабельность', '${((rev - cost) / (cost == 0 ? 1 : cost) * 100).toStringAsFixed(0)}%'),
                  ]),
                ),
                if (missing.isNotEmpty)
                  AgroBox(
                    topColor: Colors.orange,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('Для точного расчёта не хватает:', style: TextStyle(fontWeight: FontWeight.w700)),
                      Text(missing.take(8).join(', ') + (missing.length > 8 ? ' и ещё ${missing.length - 8}' : '')),
                      TextButton(
                        onPressed: () async {
                          await Navigator.push(
                              context, MaterialPageRoute(builder: (_) => PricesScreen(settings: widget.settings, season: _season)));
                          _load();
                        },
                        child: const Text('Указать цены'),
                      ),
                    ]),
                  ),
                if (byCrop.isNotEmpty)
                  AgroBox(
                    title: 'По культурам',
                    icon: Icons.grass,
                    child: Column(children: [
                      for (final e in byCrop.entries)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(children: [
                            Container(width: 10, height: 30, color: cropColor(e.key)),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text('${e.key} · ${fmtHa(e.value.$1)}', style: const TextStyle(fontWeight: FontWeight.w600)),
                                Text(
                                  'затраты ${money(e.value.$2 / (e.value.$1 == 0 ? 1 : e.value.$1), cur)}/га'
                                  '${e.value.$4 > 0 ? ' · себест. ${money(e.value.$2 / e.value.$4, cur)}/т' : ''}',
                                  style: TextStyle(color: a.muted, fontSize: 12),
                                ),
                              ]),
                            ),
                            Text('${money((e.value.$3 - e.value.$2) / (e.value.$1 == 0 ? 1 : e.value.$1), cur)}/га',
                                style: TextStyle(
                                    fontWeight: FontWeight.w800, color: e.value.$3 - e.value.$2 >= 0 ? a.good : a.bad)),
                          ]),
                        ),
                    ]),
                  ),
                const SectionHeader('Поля — от выгодных к убыточным', icon: Icons.leaderboard),
                for (final r in _rows)
                  AgroBox(
                    margin: const EdgeInsets.only(bottom: 8),
                    onTap: () async {
                      await showModalBottomSheet(
                        context: context,
                        isScrollControlled: true,
                        showDragHandle: true,
                        builder: (_) => _FieldEconSheet(econ: r, currency: cur),
                      );
                      _load();
                    },
                    child: Row(children: [
                      Container(width: 6, height: 46, color: cropColor(r.f.crop)),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${r.f.name}${r.f.crop.isEmpty ? '' : ' · ${r.f.crop}'}',
                              style: const TextStyle(fontWeight: FontWeight.w700)),
                          Text(
                            '${fmtHa(r.ha)} · затраты ${money(r.costHa, cur)}/га'
                            '${r.yieldCha == null ? '' : ' · ${r.yieldCha!.toStringAsFixed(1)} ц/га'}',
                            style: TextStyle(color: a.muted, fontSize: 12),
                          ),
                        ]),
                      ),
                      Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Text(r.revenue > 0 ? money(r.marginHa, cur) : '—',
                            style: TextStyle(fontWeight: FontWeight.w800, color: r.margin >= 0 ? a.good : a.bad)),
                        Text('маржа/га', style: TextStyle(fontSize: 11, color: a.muted)),
                      ]),
                    ]),
                  ),
                Text(
                  'Затраты: материалы из журнала работ (норма × площадь × цена), стоимость работ за га по видам, '
                  'аренда и прочие затраты поля. Выручка: валовой сбор × цена культуры.',
                  style: TextStyle(color: a.muted, fontSize: 12),
                ),
              ]),
      ),
    );
  }
}

class _FieldEconSheet extends StatefulWidget {
  final FieldEcon econ;
  final String currency;
  const _FieldEconSheet({required this.econ, required this.currency});

  @override
  State<_FieldEconSheet> createState() => _FieldEconSheetState();
}

class _FieldEconSheetState extends State<_FieldEconSheet> with SafeSetState {
  List<Map<String, dynamic>> _extra = [];

  @override
  void initState() {
    super.initState();
    AgroStore.load().then((d) {
      if (mounted) setState(() => _extra = [...?d.extraCosts[widget.econ.f.id]]);
    });
  }

  Future<void> _addExtra() async {
    final n = TextEditingController(), v = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Прочие затраты поля'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: n, decoration: const InputDecoration(labelText: 'Статья (налог, страховка, сушка…)')),
          TextField(
            controller: v,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Сумма, ${widget.currency}'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Добавить')),
        ],
      ),
    );
    final sum = parseNum(v.text);
    if (ok != true || sum == null) return;
    final d = await AgroStore.load();
    final list = d.extraCosts.putIfAbsent(widget.econ.f.id, () => []);
    list.add({'name': n.text.trim().isEmpty ? 'Прочее' : n.text.trim(), 'sum': sum});
    await AgroStore.save(d);
    setState(() => _extra = [...list]);
  }

  Future<void> _removeExtra(int i) async {
    final d = await AgroStore.load();
    final list = d.extraCosts[widget.econ.f.id];
    if (list == null || i >= list.length) return;
    list.removeAt(i);
    await AgroStore.save(d);
    setState(() => _extra = [...list]);
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.econ;
    final cur = widget.currency;
    final a = Agro.of(context);
    return SizedBox(
      height: MediaQuery.of(context).size.height * .8,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
        Text('${e.f.name} · ${fmtHa(e.ha)}', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        for (final c in e.byCat.entries) InfoRow(c.key, '${money(c.value, cur)} · ${money(c.value / (e.ha == 0 ? 1 : e.ha), cur)}/га'),
        const Divider(),
        InfoRow('Затраты всего', money(e.cost, cur)),
        InfoRow('Выручка', e.revenue > 0 ? money(e.revenue, cur) : '—'),
        InfoRow('Маржа', e.revenue > 0 ? money(e.margin, cur) : '—'),
        if (e.costPerT != null) InfoRow('Себестоимость тонны', money(e.costPerT!, cur)),
        if (e.missing.isNotEmpty) Text('Нет данных: ${e.missing.join(', ')}', style: TextStyle(color: Colors.orange.shade700)),
        const SizedBox(height: 10),
        Text('Строки затрат', style: TextStyle(color: a.muted, fontWeight: FontWeight.w600)),
        for (final c in e.costs) InfoRow('${c.cat}: ${c.name}', money(c.sum, cur)),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: Text('Прочие затраты поля', style: TextStyle(color: a.muted, fontWeight: FontWeight.w600))),
          TextButton.icon(onPressed: _addExtra, icon: const Icon(Icons.add), label: const Text('Добавить')),
        ]),
        for (var i = 0; i < _extra.length; i++)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('${_extra[i]['name']}'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(money(((_extra[i]['sum'] ?? 0) as num).toDouble(), cur)),
              IconButton(onPressed: () => _removeExtra(i), icon: const Icon(Icons.delete_outline)),
            ]),
          ),
      ]),
    );
  }
}

/// Цены материалов, культур и стоимость работ.
class PricesScreen extends StatefulWidget {
  final AppSettings settings;
  final String season;
  const PricesScreen({super.key, required this.settings, required this.season});

  @override
  State<PricesScreen> createState() => _PricesScreenState();
}

class _PricesScreenState extends State<PricesScreen> with SafeSetState {
  AgroData? _d;
  List<(String, String)> _products = []; // материал, единица
  List<String> _crops = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final d = await AgroStore.load();
    final fields = await seasonFields(widget.season, includeArchived: true);
    final prods = <String, String>{};
    for (final w in d.works.where((w) => w.season == widget.season || widget.season.isEmpty)) {
      final p = w.product.trim();
      if (p.isNotEmpty && (w.rate ?? 0) > 0) prods[p] = priceUnit(w.rateUnit);
    }
    for (final k in d.prices.keys) {
      prods.putIfAbsent(k, () => 'ед.');
    }
    final crops = {for (final f in fields) if (f.crop.isNotEmpty) f.crop, ...d.cropPrices.keys}.toList()..sort();
    if (mounted) {
      setState(() {
        _d = d;
        _products = prods.entries.map((e) => (e.key, e.value)).toList()..sort((a, b) => a.$1.compareTo(b.$1));
        _crops = crops;
      });
    }
  }

  Future<void> _edit(String title, double? cur, Future<void> Function(double?) save) async {
    final c = TextEditingController(text: cur == null ? '' : cur.toStringAsFixed(cur == cur.roundToDouble() ? 0 : 2));
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(suffixText: widget.settings.currency, helperText: 'Пусто — убрать цену'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
        ],
      ),
    );
    if (v == null) return;
    await save(parseNum(v));
    final d = _d!;
    await AgroStore.save(d);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    final cur = widget.settings.currency;
    final a = Agro.of(context);
    String p(double? v) => v == null ? 'не указана' : money(v, cur);
    return Scaffold(
      appBar: AppBar(title: const Text('Цены и ставки')),
      body: d == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(12), children: [
              SectionHeader('Цены продукции (за тонну)', icon: Icons.sell),
              if (_crops.isEmpty) Text('Укажите культуры у полей сезона', style: TextStyle(color: a.muted)),
              for (final c in _crops)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(backgroundColor: cropColor(c), radius: 8),
                  title: Text(c),
                  trailing: Text(p(d.cropPrices[c])),
                  onTap: () => _edit('$c, цена за тонну', d.cropPrices[c], (v) async {
                    if (v == null) {
                      d.cropPrices.remove(c);
                    } else {
                      d.cropPrices[c] = v;
                    }
                  }),
                ),
              SectionHeader('Материалы из журнала работ', icon: Icons.inventory),
              if (_products.isEmpty)
                Text('В журнале сезона нет записей с препаратом и нормой', style: TextStyle(color: a.muted)),
              for (final (name, unit) in _products)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(name),
                  subtitle: Text('за 1 $unit'),
                  trailing: Text(p(d.prices[name])),
                  onTap: () => _edit('$name, цена за 1 $unit', d.prices[name], (v) async {
                    if (v == null) {
                      d.prices.remove(name);
                    } else {
                      d.prices[name] = v;
                    }
                  }),
                ),
              SectionHeader('Стоимость работ за гектар', icon: Icons.agriculture),
              Text('Топливо, зарплата, амортизация техники на 1 га по виду работ', style: TextStyle(color: a.muted, fontSize: 12)),
              for (final k in WorkKind.values)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(workKindNames[k]!),
                  trailing: Text(p(d.opCosts[k.name])),
                  onTap: () => _edit('${workKindNames[k]}, за 1 га', d.opCosts[k.name], (v) async {
                    if (v == null) {
                      d.opCosts.remove(k.name);
                    } else {
                      d.opCosts[k.name] = v;
                    }
                  }),
                ),
              const SectionHeader('Аренда', icon: Icons.landscape),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Аренда за 1 га в год'),
                trailing: Text(d.leasePerHa > 0 ? money(d.leasePerHa, cur) : 'нет'),
                onTap: () => _edit('Аренда за 1 га', d.leasePerHa > 0 ? d.leasePerHa : null, (v) async {
                  d.leasePerHa = v ?? 0;
                }),
              ),
              const SectionHeader('Валюта', icon: Icons.currency_exchange),
              Wrap(spacing: 8, children: [
                for (final c in ['₽', '₸', '\$', '€'])
                  ChoiceChip(
                    label: Text(c),
                    selected: widget.settings.currency == c,
                    onSelected: (_) {
                      setState(() => widget.settings.currency = c);
                      widget.settings.save();
                    },
                  ),
              ]),
            ]),
    );
  }
}
