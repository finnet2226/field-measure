import 'package:flutter/material.dart';

import '../app_bus.dart';
import '../data/crops.dart';
import '../data/storage.dart';
import '../data/units.dart';
import '../ui/widgets.dart';

/// Севооборот: культура каждого поля по сезонам и предупреждения.
class RotationScreen extends StatefulWidget {
  final AppSettings settings;
  const RotationScreen({super.key, required this.settings});

  @override
  State<RotationScreen> createState() => _RotationScreenState();
}

class _RotationScreenState extends State<RotationScreen> {
  List<FieldRecord> _all = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final all = (await FieldStore.load()).where((e) => e.type == MeasureType.area).toList();
    if (mounted) {
      setState(() {
        _all = all;
        _loading = false;
      });
    }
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

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    // поля, связанные между сезонами (lineage)
    final byLine = <String, List<FieldRecord>>{};
    for (final f in _all) {
      byLine.putIfAbsent(f.lineage, () => []).add(f);
    }
    final seasons = _all.map((e) => e.season).where((x) => x.isNotEmpty).toSet().toList()..sort();
    final rows = byLine.values.toList()
      ..sort((a, b) => a.first.name.toLowerCase().compareTo(b.first.name.toLowerCase()));

    return Scaffold(
      appBar: AppBar(title: const Text('Севооборот')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : AgroBackground(
              child: ListView(padding: const EdgeInsets.all(12), children: [
                const AgroBox(
                  title: 'Как пользоваться',
                  icon: Icons.info_outline,
                  child: Text(
                    'Каждая строка — одно поле. Чтобы поле появилось в новом сезоне, выделите его в «Замерах» '
                    'и выберите «Копировать в новый сезон». Нажмите на ячейку, чтобы указать культуру.',
                    style: TextStyle(fontSize: 13),
                  ),
                ),
                if (rows.isEmpty) const AgroBox(child: Text('Нет полей')),
                for (final r in rows) _row(r, seasons, s),
              ]),
            ),
    );
  }

  Widget _row(List<FieldRecord> recs, List<String> seasons, AppSettings s) {
    recs.sort((a, b) => a.season.compareTo(b.season));
    final hist = [for (final r in recs) if (r.season.isNotEmpty) MapEntry(r.season, r.crop)];
    final warn = rotationWarnings(hist);
    final last = recs.last;
    return AgroBox(
      title: last.name,
      icon: Icons.grass,
      trailing: Text(fmtArea(last.area, s.areaUnit), style: const TextStyle(fontWeight: FontWeight.w600)),
      topColor: warn.isEmpty ? null : Colors.orange,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (final season in seasons)
              Builder(builder: (_) {
                final r = recs.where((e) => e.season == season).firstOrNull;
                final c = r == null ? null : cropByName(r.crop);
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: InkWell(
                    onTap: r == null ? null : () => _setCrop(r),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      width: 96,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: c == null ? Colors.grey.withValues(alpha: .15) : Color(c.color).withValues(alpha: .35),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: c == null ? Colors.grey : Color(c.color)),
                      ),
                      child: Column(children: [
                        Text(season, style: const TextStyle(fontSize: 11)),
                        const SizedBox(height: 2),
                        Text(
                          r == null ? '—' : (r.crop.isEmpty ? 'нажмите' : r.crop),
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                        ),
                      ]),
                    ),
                  ),
                );
              }),
          ]),
        ),
        for (final w in warn)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(children: [
              const Icon(Icons.warning_amber, color: Colors.orange, size: 18),
              const SizedBox(width: 6),
              Expanded(child: Text(w, style: const TextStyle(fontSize: 13))),
            ]),
          ),
      ]),
    );
  }
}
