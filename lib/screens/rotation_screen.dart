import 'package:flutter/material.dart';

import '../agro/agro_store.dart';
import '../agro/rotation_engine.dart';
import '../app_bus.dart';
import '../data/crops.dart';
import '../data/storage.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'agro/agro_common.dart';

/// Севооборот: история культур по каждому полю, план на следующий сезон
/// с оценкой и рекомендациями, проверка структуры посевов хозяйства.
class RotationScreen extends StatefulWidget {
  final AppSettings settings;
  const RotationScreen({super.key, required this.settings});

  @override
  State<RotationScreen> createState() => _RotationScreenState();
}

class _RotationScreenState extends State<RotationScreen> with SafeSetState {
  List<FieldRecord> _all = [];
  List<FieldRecord> _rows = []; // по одному полю на «линию» — самый свежий сезон
  AgroData? _d;
  late int _planYear = (int.tryParse(widget.settings.currentSeason) ?? DateTime.now().year) + 1;
  bool _loading = true;
  final _histCache = <String, FieldHistory>{};

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final all = (await FieldStore.load()).where((e) => e.type == MeasureType.area && !e.isStrip).toList();
    final d = await AgroStore.load();
    final byLine = <String, FieldRecord>{};
    for (final f in all.where((x) => !x.archived)) {
      final cur = byLine[f.lineage];
      if (cur == null || f.season.compareTo(cur.season) > 0) byLine[f.lineage] = f;
    }
    final rows = byLine.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (mounted) {
      setState(() {
        _all = all;
        _rows = rows;
        _d = d;
        _histCache.clear();
        _loading = false;
      });
    }
  }

  FieldHistory _hist(FieldRecord f) => _histCache.putIfAbsent(f.id, () => historyOf(f, _all, _d!));

  /// Культура поля в плановом году: из записи поля этого сезона или из плана.
  String? _planned(FieldRecord f) {
    final rec = _all.where((r) => r.lineage == f.lineage && r.season == '$_planYear').firstOrNull;
    if (rec != null && rec.crop.isNotEmpty) return rec.crop;
    final p = _d!.plans[f.lineage]?['$_planYear'];
    return (p == null || p.isEmpty) ? null : p;
  }

  Future<void> _choosePlan(FieldRecord f) async {
    final h = _hist(f);
    // в оценку не берём сам плановый год
    final hh = FieldHistory(Map.of(h.byYear)..remove(_planYear), h.source);
    final works = _d!.worksOfLineage(f.lineage);
    final ranked = rankCrops(_planYear, hh, works);
    final pick = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * .8,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('${f.name}: что сеять в $_planYear', style: Theme.of(ctx).textTheme.titleMedium),
          ),
          Expanded(
            child: ListView(children: [
              ListTile(
                leading: const Icon(Icons.clear),
                title: const Text('Убрать из плана'),
                onTap: () => Navigator.pop(ctx, ''),
              ),
              for (final r in ranked)
                ListTile(
                  leading: _scoreBadge(r.score),
                  title: Text(r.crop),
                  subtitle: Text(
                    r.findings.where((x) => x.sev != Severity.info).take(2).map((x) => x.text).join('\n'),
                    maxLines: 3,
                    style: const TextStyle(fontSize: 12),
                  ),
                  trailing: Text(r.verdict, style: TextStyle(color: _scoreColor(r.score), fontWeight: FontWeight.w600)),
                  onTap: () => Navigator.pop(ctx, r.crop),
                ),
            ]),
          ),
        ]),
      ),
    );
    if (pick == null) return;
    final d = await AgroStore.load();
    final m = d.plans.putIfAbsent(f.lineage, () => {});
    if (pick.isEmpty) {
      m.remove('$_planYear');
    } else {
      m['$_planYear'] = pick;
    }
    await AgroStore.save(d);
    // если поле этого сезона уже создано — ставим культуру и в него
    final rec = _all.where((r) => r.lineage == f.lineage && r.season == '$_planYear').firstOrNull;
    if (rec != null && pick.isNotEmpty) {
      rec.crop = pick;
      final c = cropByName(pick);
      if (c != null) rec.color = c.color;
      rec.updated = DateTime.now();
      await FieldStore.upsert(rec);
      AppBus.changed();
    }
    _reload();
  }

  Future<void> _setCrop(FieldRecord r) async {
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('${r.name} · ${r.season}'),
        children: [
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, ''), child: const Text('— не указана —')),
          for (final c in crops)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, c.name),
              child: Row(children: [
                Container(width: 14, height: 14, color: Color(c.color)),
                const SizedBox(width: 10),
                Text(c.name),
              ]),
            ),
        ],
      ),
    );
    if (v == null) return;
    r.crop = v;
    final c = cropByName(v);
    if (c != null) r.color = c.color;
    r.updated = DateTime.now();
    await FieldStore.upsert(r);
    AppBus.changed();
    _reload();
  }

  /// Создать поля планового сезона (копии контуров) с запланированными культурами.
  Future<void> _applyPlan() async {
    final todo = _rows.where((f) {
      final exists = _all.any((r) => r.lineage == f.lineage && r.season == '$_planYear');
      return !exists && (_d!.plans[f.lineage]?['$_planYear'] ?? '').isNotEmpty;
    }).toList();
    if (todo.isEmpty) {
      toast(context, 'Нет полей с планом, которых ещё нет в сезоне $_planYear');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Создать сезон $_planYear?'),
        content: Text('Будут созданы ${todo.length} полей сезона $_planYear (копии контуров) с запланированными культурами.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Создать')),
        ],
      ),
    );
    if (ok != true) return;
    final out = <FieldRecord>[];
    for (final f in todo) {
      final crop = _d!.plans[f.lineage]!['$_planYear']!;
      final c = f.copy();
      final n = FieldRecord.fromJson({
        ...c.toJson(),
        'id': FieldStore.newId() + out.length.toString(),
        'season': '$_planYear',
        'crop': crop,
        'color': cropByName(crop)?.color ?? c.color,
        'photos': <String>[],
        'created': DateTime.now().toIso8601String(),
        'updated': DateTime.now().toIso8601String(),
        'lineage': f.lineage,
      });
      out.add(n);
    }
    await FieldStore.upsertAll(out);
    AppBus.changed();
    if (mounted) toast(context, 'Создано полей: ${out.length}');
    _reload();
  }

  Color _scoreColor(int s) => s >= 75
      ? Colors.green
      : s >= 55
          ? Colors.lightGreen
          : s >= 35
              ? SemColors.warn
              : Colors.red;

  Widget _scoreBadge(int s) => Container(
        width: 40,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: _scoreColor(s).withValues(alpha: .25), shape: BoxShape.circle, border: Border.all(color: _scoreColor(s), width: 2)),
        child: Text('$s', style: const TextStyle(fontWeight: FontWeight.w800)),
      );

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final a = Agro.of(context);
    if (_loading || _d == null) {
      return Scaffold(appBar: AppBar(title: const Text('Севооборот')), body: const Center(child: CircularProgressIndicator()));
    }
    // структура плана
    final byCrop = <String, double>{};
    var planned = 0;
    for (final f in _rows) {
      final c = _planned(f);
      if (c == null) continue;
      planned++;
      byCrop[c] = (byCrop[c] ?? 0.0) + haOf(f);
    }
    final struct = structureCheck(byCrop);
    final totalHa = _rows.fold<double>(0, (x, f) => x + haOf(f));

    return Scaffold(
      appBar: AppBar(
        title: const Text('Севооборот'),
        actions: [
          IconButton(
            tooltip: 'Создать поля сезона по плану',
            onPressed: _applyPlan,
            icon: const Icon(Icons.playlist_add_check),
          ),
        ],
      ),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(12), children: [
          Row(children: [
            const Text('План на сезон: '),
            IconButton(onPressed: () => setState(() => _planYear--), icon: const Icon(Icons.chevron_left)),
            Text('$_planYear', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
            IconButton(onPressed: () => setState(() => _planYear++), icon: const Icon(Icons.chevron_right)),
          ]),
          AgroBox(
            title: 'Структура посевов $_planYear',
            icon: Icons.pie_chart,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('Запланировано полей: $planned из ${_rows.length}', style: TextStyle(color: a.muted)),
              const SizedBox(height: 4),
              if (byCrop.isNotEmpty)
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Row(children: [
                    for (final e in byCrop.entries)
                      Expanded(
                        flex: (e.value * 100).round().clamp(1, 1 << 30).toInt(),
                        child: Container(height: 14, color: cropColor(e.key)),
                      ),
                  ]),
                ),
              for (final e in byCrop.entries.toList()..sort((x, y) => y.value.compareTo(x.value)))
                InfoRow(e.key, '${fmtHa(e.value)} · ${(e.value / (totalHa == 0 ? 1 : totalHa) * 100).toStringAsFixed(0)}%'),
              for (final x in struct) _finding(x),
            ]),
          ),
          if (_rows.isEmpty) const AgroBox(child: Text('Нет полей')),
          for (final f in _rows) _row(f, s),
          const SizedBox(height: 8),
          Text(
            'История берётся из полей прошлых сезонов (связанных копированием в новый сезон), '
            'а если поле рисовали заново — по культуре, которая росла в центре этого поля. '
            'Последействие гербицидов проверяется по записям «Защита растений» в журнале работ.',
            style: TextStyle(color: a.muted, fontSize: 12),
          ),
        ]),
      ),
    );
  }

  Widget _finding(Finding x) {
    final (IconData ic, Color col) = switch (x.sev) {
      Severity.critical => (Icons.dangerous, Colors.red),
      Severity.warning => (Icons.warning_amber, SemColors.warn),
      Severity.info => (Icons.info_outline, Colors.blueGrey),
      Severity.good => (Icons.check_circle_outline, Colors.green),
    };
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(ic, color: col, size: 18),
        const SizedBox(width: 6),
        Expanded(child: Text(x.text, style: const TextStyle(fontSize: 13))),
      ]),
    );
  }

  Widget _row(FieldRecord f, AppSettings s) {
    final h = _hist(f);
    final years = [for (var y = _planYear - 5; y < _planYear; y++) y];
    final plan = _planned(f);
    final hh = FieldHistory(Map.of(h.byYear)..remove(_planYear), h.source);
    final score = plan == null ? null : evaluate(plan, _planYear, hh, _d!.worksOfLineage(f.lineage));
    final best = plan != null ? null : rankCrops(_planYear, hh, _d!.worksOfLineage(f.lineage)).take(3).toList();
    final a = Agro.of(context);
    return AgroBox(
      title: f.name,
      icon: Icons.grass,
      trailing: Text(fmtHa(haOf(f)), style: const TextStyle(fontWeight: FontWeight.w600)),
      topColor: score == null ? null : _scoreColor(score.score),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (final y in years)
              Builder(builder: (_) {
                final c = h.at(y);
                final rec = _all.where((r) => r.lineage == f.lineage && r.season == '$y').firstOrNull;
                return _cell('$y', c, h.source[y], rec == null ? null : () => _setCrop(rec));
              }),
            const SizedBox(width: 4),
            _cell('$_planYear план', plan, null, () => _choosePlan(f), highlight: true),
          ]),
        ),
        if (score != null) ...[
          const SizedBox(height: 6),
          Row(children: [
            _scoreBadge(score.score),
            const SizedBox(width: 8),
            Expanded(child: Text('«${score.crop}» — ${score.verdict}', style: const TextStyle(fontWeight: FontWeight.w700))),
          ]),
          for (final x in score.findings) _finding(x),
        ],
        if (best != null) ...[
          const SizedBox(height: 6),
          Text('Рекомендуется:', style: TextStyle(color: a.muted, fontSize: 13)),
          Wrap(spacing: 6, children: [
            for (final b in best)
              ActionChip(
                avatar: CircleAvatar(backgroundColor: _scoreColor(b.score), radius: 6),
                label: Text('${b.crop} ${b.score}'),
                onPressed: () async {
                  final d = await AgroStore.load();
                  d.plans.putIfAbsent(f.lineage, () => {})['$_planYear'] = b.crop;
                  await AgroStore.save(d);
                  _reload();
                },
              ),
          ]),
        ],
      ]),
    );
  }

  Widget _cell(String title, String? crop, String? src, VoidCallback? onTap, {bool highlight = false}) {
    final c = crop == null ? null : cropByName(crop);
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 92,
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: c == null ? Colors.grey.withValues(alpha: .12) : Color(c.color).withValues(alpha: .35),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: highlight ? Agro.of(context).gold : (c == null ? Colors.grey : Color(c.color)), width: highlight ? 2 : 1),
          ),
          child: Column(children: [
            Text(title, style: const TextStyle(fontSize: 11)),
            Text(crop ?? (highlight ? 'выбрать' : '—'),
                textAlign: TextAlign.center, maxLines: 2, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
            if (src != null && src != 'поле') Text(src, style: const TextStyle(fontSize: 9)),
          ]),
        ),
      ),
    );
  }
}
