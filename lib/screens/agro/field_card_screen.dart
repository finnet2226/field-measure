import 'package:flutter/material.dart';

import '../../agro/agro_store.dart';
import '../../agro/economics.dart';
import '../../app_bus.dart';
import '../../data/farm_bridge.dart';
import '../../data/storage.dart';
import '../../data/units.dart';
import '../../ui/field_thumb.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../passport_action.dart';
import 'agro_common.dart';
import 'crop_screen.dart';
import 'journal_screen.dart';
import 'ndvi_screen.dart';
import 'yield_screen.dart';

/// Единая карточка поля: всё по одному полю на вкладках.
/// Общие разделы «Агро» (журнал, NDVI, урожай, экономика по всем полям) остаются как были.
class FieldCardScreen extends StatefulWidget {
  final AppSettings settings;
  final FieldRecord field;
  final int initialTab;
  const FieldCardScreen({super.key, required this.settings, required this.field, this.initialTab = 0});

  @override
  State<FieldCardScreen> createState() => _FieldCardScreenState();
}

class _FieldCardScreenState extends State<FieldCardScreen> with SafeSetState {
  AgroData? _d;
  FieldRecord get f => widget.field;
  AppSettings get s => widget.settings;

  @override
  void initState() {
    super.initState();
    _load();
    AgroStore.changed.addListener(_load);
  }

  @override
  void dispose() {
    AgroStore.changed.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final d = await AgroStore.load();
    if (mounted) setState(() => _d = d);
  }

  Future<void> _open(Widget w) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => w));
    _load();
  }

  /// Запись журнала: редактор возвращает запись — сохраняем её здесь.
  Future<void> _editWork([WorkEntry? w]) async {
    final res = await Navigator.push<WorkEntry>(
      context,
      MaterialPageRoute(builder: (_) => WorkEditor(settings: s, entry: w, field: f, fields: [f])),
    );
    if (res == null) return;
    final d = await AgroStore.load();
    d.works.removeWhere((e) => e.id == res.id);
    d.works.add(res);
    await AgroStore.save(d);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    return DefaultTabController(
      length: 5,
      initialIndex: widget.initialTab.clamp(0, 4).toInt(),
      child: Scaffold(
        appBar: AppBar(
          title: Text(f.name),
          actions: [
            if (FarmBridge.supported)
              FutureBuilder<int?>(
                future: FarmBridge.farmPort(),
                builder: (context, snap) => snap.data == null
                    ? const SizedBox.shrink()
                    : IconButton(
                        tooltip: 'Открыть в «Учёте хозяйства»',
                        icon: const Icon(Icons.open_in_new),
                        onPressed: () async {
                          final ok = await FarmBridge.openInFarm(f.lineage);
                          if (!ok && context.mounted) toast(context, '«Учёт хозяйства» не запущен на этом компьютере');
                        },
                      ),
              ),
          ],
          bottom: const TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [
            Tab(text: 'Обзор'),
            Tab(text: 'Журнал'),
            Tab(text: 'NDVI'),
            Tab(text: 'Урожай'),
            Tab(text: 'Экономика'),
          ]),
        ),
        body: AgroBackground(
          child: d == null
              ? const Center(child: CircularProgressIndicator())
              : TabBarView(children: [_overview(d), _journal(d), _ndvi(d), _harvest(d), _econ(d)]),
        ),
      ),
    );
  }

  Widget _overview(AgroData d) {
    final a = Agro.of(context);
    final h = d.harvests[f.id];
    final nd = d.ndvi[f.id] ?? const <NdviPoint>[];
    final last = nd.isEmpty ? null : nd.reduce((x, y) => x.date.isAfter(y.date) ? x : y);
    final works = d.works.where((w) => w.fieldId == f.id).length;
    return ListView(padding: const EdgeInsets.all(12), children: [
      AgroBox(
        child: Row(children: [
          FieldThumb(f, size: 96),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(fmtArea(f.area, s.areaUnit), style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
              if (f.crop.isNotEmpty)
                Row(children: [
                  Container(width: 10, height: 10, margin: const EdgeInsets.only(right: 6), color: cropColor(f.crop)),
                  Flexible(child: Text(f.crop, style: const TextStyle(fontWeight: FontWeight.w600))),
                ]),
              Text([
                if (f.season.isNotEmpty) 'сезон ${f.season}',
                if (f.group.isNotEmpty) f.group,
                'периметр ${fmtLength(f.perimeter, s.lengthUnit)}',
              ].join(' · '), style: TextStyle(color: a.muted)),
            ]),
          ),
        ]),
      ),
      AgroBox(
        title: 'Кратко',
        icon: Icons.dashboard_outlined,
        child: Column(children: [
          InfoRow('NDVI', last == null ? 'нет снимков' : '${last.mean.toStringAsFixed(2)} · ${dmy(last.date)}'),
          InfoRow('Урожайность', h?.yieldCha(haOf(f)) == null ? '—' : '${h!.yieldCha(haOf(f))!.toStringAsFixed(1)} ц/га'),
          InfoRow('Работ в журнале', '$works'),
        ]),
      ),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.tonalIcon(
          onPressed: () {
            Navigator.popUntil(context, (r) => r.isFirst);
            AppBus.showOnMap(FieldAction([f]));
          },
          icon: const Icon(Icons.map_outlined),
          label: const Text('На карте'),
        ),
        FilledButton.tonalIcon(
          onPressed: () {
            Navigator.popUntil(context, (r) => r.isFirst);
            AppBus.showOnMap(FieldAction([f], edit: true));
          },
          icon: const Icon(Icons.edit_outlined),
          label: const Text('Контур'),
        ),
        FilledButton.tonalIcon(
          onPressed: () => passportAction(context, f, s),
          icon: const Icon(Icons.picture_as_pdf),
          label: const Text('Паспорт PDF'),
        ),
        FilledButton.tonalIcon(
          onPressed: () => _open(CropScreen(settings: s, field: f)),
          icon: const Icon(Icons.spa),
          label: const Text('Состояние посевов'),
        ),
      ]),
    ]);
  }

  Widget _journal(AgroData d) {
    final a = Agro.of(context);
    final list = d.works.where((w) => w.fieldId == f.id).toList()..sort((x, y) => y.date.compareTo(x.date));
    return ListView(padding: const EdgeInsets.all(12), children: [
      Row(children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: () => _editWork(),
            icon: const Icon(Icons.add),
            label: const Text('Запись'),
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: () => _open(JournalScreen(settings: s, field: f)),
          icon: const Icon(Icons.menu_book),
          label: const Text('Весь журнал поля'),
        ),
      ]),
      const SizedBox(height: 10),
      if (list.isEmpty)
        const EmptyState(icon: Icons.menu_book, title: 'Записей нет', text: 'Добавьте посев, обработку или внесение.'),
      for (final w in list)
        AgroBox(
          margin: const EdgeInsets.only(bottom: 8),
          onTap: () => _editWork(w),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${dmy(w.date)} · ${w.operation.isEmpty ? workKindNames[w.kind] : w.operation}',
                style: const TextStyle(fontWeight: FontWeight.w700)),
            if (w.product.isNotEmpty)
              Text('${w.product}${w.rate == null ? '' : ' · ${w.rate} ${w.rateUnit}'}'),
            Text(fmtHa(w.areaHa), style: TextStyle(color: a.muted, fontSize: 13)),
          ]),
        ),
    ]);
  }

  Widget _ndvi(AgroData d) {
    final a = Agro.of(context);
    final nd = [...(d.ndvi[f.id] ?? const <NdviPoint>[])]..sort((x, y) => x.date.compareTo(y.date));
    return ListView(padding: const EdgeInsets.all(12), children: [
      if (nd.isEmpty)
        const EmptyState(icon: Icons.satellite_alt, title: 'Снимков ещё нет', text: 'Откройте NDVI поля — снимки загрузятся за сезон.')
      else
        AgroBox(
          title: 'NDVI за сезон',
          icon: Icons.show_chart,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            LineChart(points: [for (final p in nd) (p.date, p.mean)], minY: 0, maxY: 1, height: 170),
            const SizedBox(height: 6),
            Text('Последний: ${nd.last.mean.toStringAsFixed(2)} (${dmy(nd.last.date)}), снимков: ${nd.length}',
                style: TextStyle(color: a.muted)),
          ]),
        ),
      FilledButton.icon(
        onPressed: () => _open(NdviScreen(settings: s, field: f)),
        icon: const Icon(Icons.satellite_alt),
        label: const Text('Открыть NDVI, зоны, карты-задания'),
      ),
    ]);
  }

  Widget _harvest(AgroData d) {
    final h = d.harvests[f.id];
    final ha = haOf(f);
    return ListView(padding: const EdgeInsets.all(12), children: [
      if (h == null || h.isEmpty)
        const EmptyState(icon: Icons.scale, title: 'Урожай не внесён', text: 'Укажите убранную площадь и валовой сбор.')
      else
        AgroBox(
          title: 'Урожай ${f.season}',
          icon: Icons.scale,
          child: Column(children: [
            InfoRow('Урожайность', h.yieldCha(ha) == null ? '—' : '${h.yieldCha(ha)!.toStringAsFixed(1)} ц/га'),
            InfoRow('Валовой сбор', '${h.grossT(ha).toStringAsFixed(2)} т'),
            if (h.harvestedHa(ha) != null) InfoRow('Убрано', '${fmtHa(h.harvestedHa(ha)!)} из ${fmtHa(ha)}'),
            InfoRow('Способ', h.mode.title),
          ]),
        ),
      FilledButton.icon(
        onPressed: () => _open(HarvestEditor(settings: s, field: f)),
        icon: const Icon(Icons.edit_outlined),
        label: Text(h == null || h.isEmpty ? 'Внести урожай' : 'Изменить урожай'),
      ),
    ]);
  }

  Widget _econ(AgroData d) {
    final e = fieldEconomics(f, d);
    final cur = s.currency;
    return ListView(padding: const EdgeInsets.all(12), children: [
      AgroBox(
        title: 'Экономика поля',
        icon: Icons.account_balance_wallet,
        child: Column(children: [
          for (final c in e.byCat.entries) InfoRow(c.key, money(c.value, cur)),
          const Divider(),
          InfoRow('Затраты', '${money(e.cost, cur)} · ${money(e.costHa, cur)}/га'),
          if (e.revenue > 0) InfoRow('Выручка', money(e.revenue, cur)),
          if (e.revenue > 0) InfoRow('Маржа', '${money(e.margin, cur)} · ${money(e.marginHa, cur)}/га'),
          if (e.costPerT != null) InfoRow('Себестоимость тонны', money(e.costPerT!, cur)),
          if (e.missing.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Нет цен: ${e.missing.join(', ')}', style: TextStyle(color: Agro.of(context).warn)),
            ),
        ]),
      ),
    ]);
  }
}
