import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../data/export.dart';
import '../data/storage.dart';
import '../data/units.dart';
import '../geo/coords.dart';
import '../geo/measure.dart';
import '../geo/split.dart';
import 'elevation_screen.dart';
import 'navigate_screen.dart';

/// Карточка замера: название, группа, сезон, архив, цвет, заметка, фото,
/// экспорт, навигация, профиль высот, разбивка на загонки, удаление.
class RecordEditor extends StatefulWidget {
  final FieldRecord record;
  final AppSettings settings;
  final bool isNew;

  const RecordEditor({
    super.key,
    required this.record,
    required this.settings,
    required this.isNew,
  });

  @override
  State<RecordEditor> createState() => _RecordEditorState();
}

class _RecordEditorState extends State<RecordEditor> {
  late final FieldRecord r = widget.record.copy();
  late final _name = TextEditingController(text: r.name);
  late final _group = TextEditingController(text: r.group);
  late final _season = TextEditingController(text: r.season);
  late final _note = TextEditingController(text: r.note);
  List<String> _groups = [];
  List<String> _seasons = [];

  @override
  void initState() {
    super.initState();
    FieldStore.load().then((all) {
      if (!mounted) return;
      setState(() {
        _groups = all.map((e) => e.group).where((g) => g.isNotEmpty).toSet().toList()..sort();
        _seasons = {...all.map((e) => e.season), widget.settings.currentSeason}
            .where((g) => g.isNotEmpty)
            .toList()
          ..sort((a, b) => b.compareTo(a));
      });
    });
  }

  void _apply() {
    r
      ..name = _name.text.trim().isEmpty ? r.type.title : _name.text.trim()
      ..group = _group.text.trim()
      ..season = _season.text.trim()
      ..note = _note.text.trim();
  }

  Future<void> _addPhoto(ImageSource src) async {
    try {
      final x = await ImagePicker().pickImage(source: src, maxWidth: 2400, imageQuality: 85);
      if (x == null) return;
      final dir = await FieldStore.photoDir();
      final ext = x.path.contains('.') ? x.path.substring(x.path.lastIndexOf('.')) : '.jpg';
      final dest = '${dir.path}${Platform.pathSeparator}${FieldStore.newId()}$ext';
      await File(x.path).copy(dest);
      setState(() => r.photos.add(dest));
    } catch (e) {
      _toast('Не удалось добавить фото: $e');
    }
  }

  Future<void> _save() async {
    _apply();
    r.updated = DateTime.now();
    await FieldStore.upsert(r);
    if (mounted) Navigator.pop(context, r);
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Удалить «${r.name}»?'),
        content: const Text('Можно вместо удаления переместить в архив.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Удалить')),
        ],
      ),
    );
    if (ok != true) return;
    await FieldStore.remove(r.id);
    if (mounted) Navigator.pop(context, r);
  }

  Future<void> _export(ExportFormat f) async {
    _apply();
    try {
      final path = await exportFields([r], f);
      if (path != null) _toast('Сохранено: $path');
    } catch (e) {
      _toast('Ошибка экспорта: $e');
    }
  }

  Future<void> _split() async {
    final width = TextEditingController(text: '36');
    final bearing = TextEditingController(text: longestEdgeBearing(r.points).toStringAsFixed(0));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Разбить на загонки'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: width,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
                labelText: 'Ширина загонки, м', helperText: 'Кратно ширине агрегата/сеялки'),
          ),
          TextField(
            controller: bearing,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
                labelText: 'Направление проходов, ° от севера',
                helperText: 'По умолчанию — вдоль самой длинной стороны'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Разбить')),
        ],
      ),
    );
    if (ok != true) return;
    final w = double.tryParse(width.text.replaceAll(',', '.')) ?? 0;
    final b = double.tryParse(bearing.text.replaceAll(',', '.')) ?? 0;
    if (w < 1) {
      _toast('Укажите ширину от 1 м');
      return;
    }
    final strips = splitIntoStrips(r.points, w, b);
    if (strips.isEmpty) {
      _toast('Не удалось разбить поле');
      return;
    }
    if (strips.length > 500) {
      _toast('Получится ${strips.length} загонок — слишком много, увеличьте ширину');
      return;
    }
    _apply();
    final now = DateTime.now();
    final group = r.group.isEmpty ? r.name : r.group;
    final recs = <FieldRecord>[
      for (var i = 0; i < strips.length; i++)
        FieldRecord(
          id: FieldStore.newId(),
          name: '${r.name} — загонка ${i + 1}',
          type: MeasureType.area,
          points: strips[i],
          created: now,
          group: group,
          season: r.season,
          color: i.isEven ? 0xFF4CAF50 : 0xFFFF9800,
          note: 'Загонка ${i + 1} из ${strips.length}, ширина ${w.toStringAsFixed(1)} м, '
              'направление ${b.toStringAsFixed(0)}°',
        ),
    ];
    await FieldStore.addAll(recs);
    final total = recs.fold<double>(0, (a, e) => a + Measure.area(e.points));
    _toast('Создано ${recs.length} загонок в группе «$group», '
        'сумма ${fmtArea(total, widget.settings.areaUnit)}');
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 6)));
  }

  Widget _chips(List<String> items, TextEditingController c) => items.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Wrap(
            spacing: 6,
            runSpacing: 4,
            children: items
                .map((g) => ActionChip(label: Text(g), onPressed: () => setState(() => c.text = g)))
                .toList(),
          ),
        );

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final info = switch (r.type) {
      MeasureType.area => 'Площадь: ${fmtArea(r.area, s.areaUnit)}\n'
          'Периметр: ${fmtLength(r.perimeter, s.lengthUnit)} · точек: ${r.points.length}',
      MeasureType.distance =>
        'Длина: ${fmtLength(r.perimeter, s.lengthUnit)} · точек: ${r.points.length}',
      MeasureType.poi => fmtCoord(r.points.first, s.coordFormat),
    };

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isNew ? 'Сохранить: ${r.type.title}' : r.type.title),
        actions: [
          PopupMenuButton<ExportFormat>(
            icon: const Icon(Icons.ios_share),
            tooltip: 'Экспорт',
            onSelected: _export,
            itemBuilder: (_) => ExportFormat.values
                .map((f) => PopupMenuItem(value: f, child: Text(f.title)))
                .toList(),
          ),
          if (!widget.isNew)
            IconButton(icon: const Icon(Icons.delete_outline), onPressed: _delete),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SelectableText(info, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(
            icon: const Icon(Icons.navigation),
            label: Text(r.type == MeasureType.poi ? 'Навигация к точке' : 'Навигация к центру'),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => NavigateScreen(
                  target: r.type == MeasureType.poi ? r.points.first : r.center,
                  targetName: r.name,
                  settings: s,
                ),
              ),
            ),
          ),
          if (r.type != MeasureType.poi)
            OutlinedButton.icon(
              icon: const Icon(Icons.terrain),
              label: const Text('Профиль высот'),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => ElevationScreen(record: r, settings: s)),
              ),
            ),
          if (r.type == MeasureType.area)
            OutlinedButton.icon(
              icon: const Icon(Icons.view_week),
              label: const Text('Разбить на загонки'),
              onPressed: _split,
            ),
        ]),
        const SizedBox(height: 16),
        TextField(
          controller: _name,
          decoration: const InputDecoration(labelText: 'Название', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _group,
          decoration: const InputDecoration(
              labelText: 'Группа (хозяйство, бригада, культура…)', border: OutlineInputBorder()),
        ),
        _chips(_groups, _group),
        const SizedBox(height: 12),
        TextField(
          controller: _season,
          decoration: const InputDecoration(
              labelText: 'Сезон (например 2026 или «Весна 2026»)', border: OutlineInputBorder()),
        ),
        _chips(_seasons, _season),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('В архиве'),
          subtitle: const Text('Скрыт с карты и из основного списка'),
          value: r.archived,
          onChanged: (v) => setState(() => r.archived = v),
        ),
        const Text('Цвет'),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          children: measureColors
              .map((c) => GestureDetector(
                    onTap: () => setState(() => r.color = c),
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: Color(c),
                        shape: BoxShape.circle,
                        border: Border.all(
                            color: r.color == c ? Colors.black : Colors.black26,
                            width: r.color == c ? 3 : 1),
                      ),
                    ),
                  ))
              .toList(),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _note,
          minLines: 2,
          maxLines: 6,
          decoration: const InputDecoration(labelText: 'Заметка', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        Row(children: [
          const Text('Фото'),
          const Spacer(),
          if (Platform.isAndroid || Platform.isIOS)
            IconButton(
              icon: const Icon(Icons.photo_camera),
              tooltip: 'Снять',
              onPressed: () => _addPhoto(ImageSource.camera),
            ),
          IconButton(
            icon: const Icon(Icons.photo_library),
            tooltip: 'Из галереи / файла',
            onPressed: () => _addPhoto(ImageSource.gallery),
          ),
        ]),
        if (r.photos.isNotEmpty)
          SizedBox(
            height: 110,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: r.photos
                  .map((p) => Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: GestureDetector(
                          onTap: () => showDialog(
                            context: context,
                            builder: (ctx) => Dialog(
                              child: Column(mainAxisSize: MainAxisSize.min, children: [
                                Flexible(child: InteractiveViewer(child: Image.file(File(p)))),
                                TextButton.icon(
                                  icon: const Icon(Icons.delete_outline),
                                  label: const Text('Убрать фото'),
                                  onPressed: () {
                                    setState(() => r.photos.remove(p));
                                    Navigator.pop(ctx);
                                  },
                                ),
                              ]),
                            ),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.file(File(p),
                                width: 110,
                                height: 110,
                                fit: BoxFit.cover,
                                errorBuilder: (context, error, stack) => Container(
                                    width: 110,
                                    color: Colors.black12,
                                    child: const Icon(Icons.broken_image))),
                          ),
                        ),
                      ))
                  .toList(),
            ),
          ),
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: _save,
          icon: const Icon(Icons.save),
          label: const Text('Сохранить'),
        ),
      ]),
    );
  }
}
