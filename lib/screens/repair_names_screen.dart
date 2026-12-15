import 'package:flutter/material.dart';

import '../app_bus.dart';
import '../data/importers.dart';
import '../data/storage.dart';
import '../data/text_fix.dart';
import '../geo/poly.dart';
import '../ui/widgets.dart';

/// «Починить названия»: поля с «???» или «кракозябрами» в названии.
/// Кракозябры чинятся автоматически; «?» восстановить нельзя — названия берутся из исходного файла
/// (по совпадению места) или задаются вручную.
class RepairNamesScreen extends StatefulWidget {
  const RepairNamesScreen({super.key});

  @override
  State<RepairNamesScreen> createState() => _RepairNamesScreenState();
}

class _Row {
  final FieldRecord f;
  final TextEditingController name;
  String how;
  bool on;
  _Row(this.f, String proposal, this.how, this.on) : name = TextEditingController(text: proposal);
}

class _RepairNamesScreenState extends State<RepairNamesScreen> with SafeSetState {
  List<_Row> _rows = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final all = await FieldStore.load();
    final rows = <_Row>[];
    for (final f in all) {
      if (!looksBroken(f.name)) continue;
      final fixed = fixMojibake(f.name);
      rows.add(fixed != null ? _Row(f, fixed, 'исправлена кодировка', true) : _Row(f, f.name, 'нужно взять из файла или ввести', false));
    }
    if (mounted) {
      setState(() {
        _rows = rows;
        _loading = false;
      });
    }
  }

  /// Названия из исходного файла: поле файла, внутри которого лежит центр нашего поля.
  Future<void> _fromFile() async {
    try {
      final list = await pickAndImportAny(context);
      if (list == null || !mounted) return;
      var n = 0;
      for (final r in _rows) {
        final c = r.f.center;
        for (final src in list) {
          if (src.type != MeasureType.area || src.points.length < 3) continue;
          if (!pointInField(c, src.points, src.holes)) continue;
          final name = fixMojibake(src.name) ?? src.name;
          if (name.trim().isEmpty || looksBroken(name)) continue;
          r.name.text = name.trim();
          r.how = 'из файла';
          r.on = true;
          n++;
          break;
        }
      }
      setState(() {});
      toast(context, n == 0 ? 'В файле не нашлось подходящих названий' : 'Найдено названий: $n');
    } catch (e) {
      if (mounted) toast(context, 'Не удалось прочитать файл: $e');
    }
  }

  void _autoNames() {
    var i = 1;
    for (final r in _rows) {
      if (r.on) continue;
      r.name.text = 'Поле $i (${(r.f.area / 10000).toStringAsFixed(1)} га)';
      r.how = 'по номеру и площади';
      r.on = true;
      i++;
    }
    setState(() {});
  }

  Future<void> _save() async {
    final changed = <FieldRecord>[];
    for (final r in _rows) {
      final v = r.name.text.trim();
      if (!r.on || v.isEmpty || v == r.f.name) continue;
      r.f.name = v;
      r.f.updated = DateTime.now();
      changed.add(r.f);
    }
    if (changed.isEmpty) {
      toast(context, 'Нечего сохранять');
      return;
    }
    await FieldStore.upsertAll(changed);
    AppBus.changed();
    if (mounted) {
      toast(context, 'Исправлено названий: ${changed.length}');
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Починить названия'),
        actions: [IconButton(tooltip: 'Сохранить', onPressed: _rows.isEmpty ? null : _save, icon: const Icon(Icons.check))],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _rows.isEmpty
              ? const Center(
                  child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('Испорченных названий не найдено.', textAlign: TextAlign.center),
                ))
              : ListView(padding: const EdgeInsets.all(12), children: [
                  const Text(
                    'Знаки «?» вместо букв появляются, когда файл сохранён в другой кодировке. '
                    'Неверную кодировку программа исправляет сама. Если буквы уже заменены знаками «?», '
                    'выберите исходный файл (KML, KMZ, Shapefile) — названия возьмутся из него по месту поля — '
                    'или введите вручную.',
                  ),
                  const SizedBox(height: 10),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    FilledButton.tonalIcon(onPressed: _fromFile, icon: const Icon(Icons.file_open), label: const Text('Взять из файла')),
                    OutlinedButton.icon(
                        onPressed: _autoNames, icon: const Icon(Icons.format_list_numbered), label: const Text('Остальным — «Поле N (га)»')),
                  ]),
                  const SizedBox(height: 10),
                  for (final r in _rows)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(4, 6, 12, 10),
                        child: Row(children: [
                          Checkbox(value: r.on, onChanged: (v) => setState(() => r.on = v ?? false)),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('Было: ${r.f.name} · ${(r.f.area / 10000).toStringAsFixed(1)} га · ${r.f.season}',
                                  style: const TextStyle(fontSize: 12)),
                              TextField(
                                controller: r.name,
                                decoration: InputDecoration(isDense: true, helperText: r.how),
                                onChanged: (_) => setState(() => r.on = true),
                              ),
                            ]),
                          ),
                        ]),
                      ),
                    ),
                  const SizedBox(height: 10),
                  FilledButton.icon(onPressed: _save, icon: const Icon(Icons.save_outlined), label: const Text('Сохранить исправления')),
                ]),
    );
  }
}
