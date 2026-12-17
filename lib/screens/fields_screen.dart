import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../agro/agro_store.dart';
import '../app_bus.dart';
import '../data/crops.dart';
import '../data/export.dart';
import '../data/importers.dart';
import '../data/storage.dart';
import '../data/text_fix.dart';
import '../data/units.dart';
import '../geo/geom_ops.dart';
import '../ui/field_thumb.dart';
import '../ui/sync_status.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'agro/agro_common.dart' show cropColor, haOf;
import 'agro/field_card_screen.dart';
import 'record_editor.dart';
import 'repair_names_screen.dart';
import 'trash_screen.dart';

enum _Sort { date, name, area, crop, group, ndvi, yieldCha }

const _sortTitles = {
  _Sort.date: 'По дате изменения',
  _Sort.name: 'По названию',
  _Sort.area: 'По площади',
  _Sort.crop: 'По культуре',
  _Sort.group: 'По группе',
  _Sort.ndvi: 'По NDVI (последний снимок)',
  _Sort.yieldCha: 'По урожайности',
};

class FieldsScreen extends StatefulWidget {
  final AppSettings settings;
  const FieldsScreen({super.key, required this.settings});

  @override
  State<FieldsScreen> createState() => _FieldsScreenState();
}

class _FieldsScreenState extends State<FieldsScreen> with SafeSetState {
  List<FieldRecord> _all = [];
  bool _loading = true;
  String _query = '';
  bool _archive = false;
  String? _season; // null — все сезоны
  MeasureType? _typeFilter;
  late _Sort _sort = _Sort.values[widget.settings.fieldsSort.clamp(0, _Sort.values.length - 1).toInt()];
  bool _grouped = true;
  Map<String, double> _ndvi = {}; // id поля → NDVI последнего снимка
  Map<String, double> _yield = {}; // id поля → ц/га
  final Set<String> _sel = {};
  final Set<String> _collapsed = {};
  final Set<String> _openStrips = {}; // поля с раскрытым списком загонок
  Map<String, List<FieldRecord>> _kids = {};
  List<FieldRecord>? _kidsOf;

  /// Загонки по id поля (пересчёт только при смене списка записей).
  Map<String, List<FieldRecord>> get _strips {
    if (!identical(_kidsOf, _all)) {
      final m = <String, List<FieldRecord>>{};
      for (final e in _all) {
        if (e.isPlainStrip) m.putIfAbsent(e.parentId, () => []).add(e);
      }
      for (final l in m.values) {
        l.sort((a, b) => _stripNo(a).compareTo(_stripNo(b)));
      }
      _kids = m;
      _kidsOf = _all;
    }
    return _kids;
  }

  /// Контур «фактически посеяно» по id поля (у поля одного сезона он один).
  Map<String, FieldRecord> get _sown {
    final m = <String, FieldRecord>{};
    for (final e in _all) {
      if (e.isSown) m[e.parentId] = e;
    }
    return m;
  }

  AppSettings get s => widget.settings;

  @override
  void initState() {
    super.initState();
    _season = null;
    _reload();
    AppBus.dataChanged.addListener(_reload);
  }

  @override
  void dispose() {
    AppBus.dataChanged.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final items = await FieldStore.load();
    final nd = <String, double>{}, yl = <String, double>{};
    try {
      final d = await AgroStore.load();
      for (final e in d.ndvi.entries) {
        if (e.key.contains('|') || e.value.isEmpty) continue;
        final last = e.value.reduce((a, b) => a.date.isAfter(b.date) ? a : b);
        nd[e.key] = last.mean;
      }
      final byId = {for (final f in items) f.id: f};
      for (final e in d.harvests.entries) {
        final f = byId[e.key];
        final y = f == null ? null : e.value.yieldCha(haOf(f));
        if (y != null) yl[e.key] = y;
      }
    } catch (_) {}
    if (!mounted) return;
    final ids = {for (final e in items) e.id};
    setState(() {
      _all = items;
      _ndvi = nd;
      _yield = yl;
      _loading = false;
      _sel.removeWhere((id) => !ids.contains(id));
    });
  }

  void _setSort(_Sort v) {
    setState(() => _sort = v);
    s.fieldsSort = v.index;
    s.save();
  }

  List<String> get _groups => _all.map((e) => e.group).where((g) => g.isNotEmpty).toSet().toList()..sort();

  List<String> get _seasons => {..._all.map((e) => e.season), s.currentSeason}
      .where((x) => x.isNotEmpty)
      .toList()
    ..sort((a, b) => b.compareTo(a));

  List<FieldRecord> get _visible {
    final q = _query.toLowerCase();
    final ids = _all.map((e) => e.id).toSet();
    final list = _all.where((f) {
      // загонки показываются под своим полем, а не отдельно
      if (f.isStrip && ids.contains(f.parentId)) return false;
      if (f.archived != _archive) return false;
      if (_season != null && f.season != _season) return false;
      if (_typeFilter != null && f.type != _typeFilter) return false;
      if (q.isNotEmpty &&
          !f.name.toLowerCase().contains(q) &&
          !f.note.toLowerCase().contains(q) &&
          !f.group.toLowerCase().contains(q)) {
        return false;
      }
      return true;
    }).toList();
    int byName(FieldRecord a, FieldRecord b) => a.name.toLowerCase().compareTo(b.name.toLowerCase());
    // пустые значения (нет культуры, снимка, урожая) — в конце списка
    int empty(bool ea, bool eb) => ea == eb ? 0 : (ea ? 1 : -1);
    switch (_sort) {
      case _Sort.date:
        list.sort((a, b) => b.updated.compareTo(a.updated));
      case _Sort.name:
        list.sort(byName);
      case _Sort.area:
        list.sort((a, b) => b.area.compareTo(a.area));
      case _Sort.crop:
        list.sort((a, b) {
          final e = empty(a.crop.isEmpty, b.crop.isEmpty);
          if (e != 0) return e;
          final c = a.crop.toLowerCase().compareTo(b.crop.toLowerCase());
          return c != 0 ? c : byName(a, b);
        });
      case _Sort.group:
        list.sort((a, b) {
          final e = empty(a.group.isEmpty, b.group.isEmpty);
          if (e != 0) return e;
          final c = a.group.toLowerCase().compareTo(b.group.toLowerCase());
          return c != 0 ? c : byName(a, b);
        });
      case _Sort.ndvi:
        list.sort((a, b) {
          final x = _ndvi[a.id], y = _ndvi[b.id];
          final e = empty(x == null, y == null);
          return e != 0 ? e : (x == null ? byName(a, b) : y!.compareTo(x));
        });
      case _Sort.yieldCha:
        list.sort((a, b) {
          final x = _yield[a.id], y = _yield[b.id];
          final e = empty(x == null, y == null);
          return e != 0 ? e : (x == null ? byName(a, b) : y!.compareTo(x));
        });
    }
    return list;
  }

  List<FieldRecord> get _selected => _all.where((e) => _sel.contains(e.id)).toList();

  void _toast(String m) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 6)));

  // ---------------- действия ----------------

  Future<void> _export(List<FieldRecord> list) async {
    final f = await showDialog<ExportFormat>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('Экспорт (${list.length})'),
        children: ExportFormat.values
            .map((f) => SimpleDialogOption(onPressed: () => Navigator.pop(ctx, f), child: Text(f.title)))
            .toList(),
      ),
    );
    if (f == null) return;
    try {
      final path = await exportFields(list, f);
      if (path != null) _toast('Сохранено: $path');
    } catch (e) {
      _toast('Ошибка экспорта: $e');
    }
  }

  Future<void> _import() async {
    try {
      final res = await pickAndImportAny(context);
      if (res == null) return;
      if (res.isEmpty) {
        _toast('В файле не найдено объектов');
        return;
      }
      for (final r in res) {
        if (r.season.isEmpty) r.season = s.currentSeason;
      }
      await FieldStore.addAll(res);
      AppBus.changed();
      _toast('Импортировано: ${res.length}');
    } catch (e) {
      _toast('Ошибка импорта: ${e.toString().replaceFirst('Exception: ', '')}');
    }
  }

  Future<String?> _askText(String title, String label, List<String> suggestions, {String initial = ''}) {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: c, autofocus: true, decoration: InputDecoration(labelText: label)),
          if (suggestions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: suggestions
                    .map((g) => ActionChip(label: Text(g), onPressed: () => Navigator.pop(ctx, g)))
                    .toList(),
              ),
            ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('OK')),
        ],
      ),
    );
  }

  Future<int?> _pickColor() => showDialog<int>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Цвет'),
          content: Wrap(spacing: 10, runSpacing: 10, children: [
            for (final c in const [
              0xFFFFEB3B, 0xFFFFC107, 0xFFFF9800, 0xFFFF5722, 0xFFF44336, 0xFFE91E63, 0xFF9C27B0, 0xFF673AB7,
              0xFF3F51B5, 0xFF2196F3, 0xFF03A9F4, 0xFF00BCD4, 0xFF009688, 0xFF4CAF50, 0xFF8BC34A, 0xFFCDDC39,
              0xFF795548, 0xFF9E9E9E, 0xFF607D8B, 0xFFFFFFFF,
            ])
              InkWell(
                onTap: () => Navigator.pop(ctx, c),
                customBorder: const CircleBorder(),
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(color: Color(c), shape: BoxShape.circle, border: Border.all(color: Colors.black26)),
                ),
              ),
          ]),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена'))],
        ),
      );

  Future<void> _bulk(String action) async {
    final sel = _selected;
    if (sel.isEmpty) return;
    // действия над полем касаются и его загонок (кроме объединения и экспорта)
    final selIds = sel.map((e) => e.id).toSet();
    final list = const {'merge', 'export', 'show', 'copy'}.contains(action)
        ? sel
        : [...sel, ..._all.where((e) => e.isStrip && selIds.contains(e.parentId) && !selIds.contains(e.id))];
    switch (action) {
      case 'group':
        final g = await _askText('Переместить в группу', 'Группа (пусто — без группы)', _groups);
        if (g == null) return;
        for (final r in list) {
          r.group = g;
        }
        await FieldStore.upsertAll(list);
        _toast('Группа «${g.isEmpty ? 'без группы' : g}»: ${list.length}');
      case 'season':
        final v = await _askText('Назначить сезон', 'Сезон', _seasons, initial: s.currentSeason);
        if (v == null) return;
        for (final r in list) {
          r.season = v;
        }
        await FieldStore.upsertAll(list);
        _toast('Сезон «$v»: ${list.length}');
      case 'copy':
        final v = await _askText('Копировать в новый сезон',
            'Сезон (поля перейдут без фото и заметок)', _seasons,
            initial: '${(int.tryParse(s.currentSeason) ?? DateTime.now().year) + 1}');
        if (v == null || v.isEmpty) return;
        final now = DateTime.now();
        final copies = list
            .map((r) => r.copy())
            .map((c) => FieldRecord(
                  id: FieldStore.newId(),
                  name: c.name,
                  type: c.type,
                  points: c.points,
                  created: now,
                  group: c.group,
                  season: v,
                  color: c.color,
                  holes: c.holes,
                  parts: c.parts,
                  lineage: c.lineage,
                ))
            .toList();
        await FieldStore.addAll(copies);
        _toast('Скопировано в сезон «$v»: ${copies.length}');
      case 'archive':
        for (final r in list) {
          r.archived = !_archive;
        }
        await FieldStore.upsertAll(list);
        _toast(_archive ? 'Возвращено из архива: ${list.length}' : 'В архиве: ${list.length}');
      case 'export':
        await _export(list);
        return;
      case 'show':
        AppBus.showOnMap(FieldAction(list));
        return;
      case 'crop':
        final names = {...crops.map((c) => c.name), ..._all.map((e) => e.crop).where((c) => c.isNotEmpty)}.toList()..sort();
        final v = await _askText('Культура для ${list.length} шт.', 'Культура (пусто — убрать)', names);
        if (v == null) return;
        for (final r in list) {
          r.crop = v;
        }
        await FieldStore.upsertAll(list);
        _toast(v.isEmpty ? 'Культура убрана: ${list.length}' : 'Культура «$v»: ${list.length}');
      case 'color':
        final c = await _pickColor();
        if (c == null) return;
        for (final r in list) {
          r.color = c;
        }
        await FieldStore.upsertAll(list);
        _toast('Цвет изменён: ${list.length}');
      case 'hideMap':
        await _setHidden(list, true);
        _toast('Скрыто на карте: ${list.length}');
      case 'showMap':
        await _setHidden(list, false);
        _toast('Показано на карте: ${list.length}');
      case 'merge':
        final areas = list.where((e) => e.type == MeasureType.area).toList();
        if (areas.length < 2) {
          _toast('Выберите минимум два поля (площади)');
          return;
        }
        final merged = await _mergeDialog(areas);
        if (merged == null) return;
        await FieldStore.addAll([merged]);
        await FieldStore.removeAll(areas.map((e) => e.id).toSet());
        _toast('Объединено ${areas.length} поля: ${fmtArea(merged.area, s.areaUnit)}. Исходные — в корзине.');
      case 'delete':
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Удалить ${list.length} шт.?'),
            content: const Text('Записи попадут в корзину и будут храниться 30 дней.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Удалить')),
            ],
          ),
        );
        if (ok != true) return;
        await FieldStore.removeAll(list.map((e) => e.id).toSet());
        _toast('В корзине: ${list.length}');
    }
    _sel.clear();
    AppBus.changed();
  }

  /// Объединение: один контур, если поля касаются; иначе выбор способа.
  Future<FieldRecord?> _mergeDialog(List<FieldRecord> areas) async {
    final shapes = [for (final r in areas) for (final p in r.allParts) Shape(p.outer, p.holes)];
    Shape? single;
    List<Shape> parts = [], gaps = [];
    Shape? hull;
    try {
      single = unionShapes(shapes);
      if (single == null) {
        parts = unionAll(shapes)..sort((a, b) => b.area.compareTo(a.area));
        gaps = unionWithGaps(shapes, 2.0);
        hull = convexHullShape(shapes);
      }
    } catch (e) {
      _toast('Ошибка: $e');
      return null;
    }
    if (!mounted) return null;
    final sumOrig = areas.fold<double>(0, (a, e) => a + e.area);
    String choice;
    if (single != null) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Объединить ${areas.length} поля в одно?'),
          content: Text('Общий контур: ${fmtArea(single!.area, s.areaUnit)}'
              '${(sumOrig - single!.area).abs() > 1 ? '\nСумма исходных: ${fmtArea(sumOrig, s.areaUnit)} (наложения учтены один раз)' : ''}'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Объединить')),
          ],
        ),
      );
      if (ok != true) return null;
      choice = 'single';
    } else {
      final c = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('Поля не соприкасаются'),
          children: [
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 'parts'),
              child: ListTile(
                leading: const Icon(Icons.dashboard),
                title: Text('Одно поле из ${parts.length} частей'),
                subtitle: Text('Площадь ${fmtArea(sumArea(parts), s.areaUnit)} — только сами участки'),
              ),
            ),
            if (gaps.length == 1)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, 'gaps'),
                child: ListTile(
                  leading: const Icon(Icons.join_full),
                  title: const Text('Заполнить щели до 2 м'),
                  subtitle: Text('Один контур, ${fmtArea(gaps.first.area, s.areaUnit)}'),
                ),
              ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 'hull'),
              child: ListTile(
                leading: const Icon(Icons.pentagon_outlined),
                title: const Text('Общий контур вокруг всех полей'),
                subtitle: Text('${fmtArea(hull!.area, s.areaUnit)} — вместе с землёй между ними'),
              ),
            ),
          ],
        ),
      );
      if (c == null) return null;
      choice = c;
    }
    final List<Shape> res = switch (choice) {
      'single' => [single!],
      'gaps' => gaps,
      'hull' => [hull!],
      _ => parts,
    };
    final first = areas.first;
    final j = first.copy().toJson()
      ..['id'] = FieldStore.newId()
      ..['name'] = '${first.name} (объединено)'
      ..['lineage'] = null
      ..['parent'] = null
      ..['hidden'] = false
      ..['merged'] = [for (final a in areas) a.toJson()]
      ..['updated'] = DateTime.now().toIso8601String();
    final r = FieldRecord.fromJson(j)
      ..points = res.first.outer
      ..holes = res.first.holes
      ..parts = [for (final x in res.skip(1)) FieldPart(x.outer, x.holes)];
    r.logChange('Объединено из ${areas.length} полей: ${areas.map((e) => e.name).join(', ')}');
    return r;
  }

  Future<void> _renameGroup(String g) async {
    final v = await _askText('Переименовать группу', 'Новое название', const [], initial: g);
    if (v == null || v.isEmpty || v == g) return;
    final list = _all.where((e) => e.group == g).toList();
    for (final r in list) {
      r.group = v;
    }
    await FieldStore.upsertAll(list);
    await _reload();
  }

  Future<void> _openCard(FieldRecord f) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => RecordEditor(record: f, settings: s, isNew: false)),
    );
    _reload();
  }

  IconData _icon(MeasureType t) => switch (t) {
        MeasureType.area => Icons.crop_square,
        MeasureType.distance => Icons.timeline,
        MeasureType.poi => Icons.place_outlined,
      };

  String _totals(List<FieldRecord> l) {
    final a = l.fold<double>(0, (x, f) => x + f.area);
    final d = l.where((f) => f.type == MeasureType.distance).fold<double>(0, (x, f) => x + f.perimeter);
    return '${l.length} шт. · ${fmtArea(a, s.areaUnit)}'
        '${d > 0 ? ' · линии ${fmtLength(d, s.lengthUnit)}' : ''}';
  }

  Widget _tile(FieldRecord f) {
    final val = switch (f.type) {
      MeasureType.area => '${fmtArea(f.area, s.areaUnit)} · P ${fmtLength(f.perimeter, s.lengthUnit)}',
      MeasureType.distance => fmtLength(f.perimeter, s.lengthUnit),
      MeasureType.poi => f.note.isEmpty ? 'Точка' : f.note,
    };
    final d = f.updated;
    final selecting = _sel.isNotEmpty;
    final checked = _sel.contains(f.id);
    return MouseRegion(
      onEnter: (_) => AppBus.hover.value = f.id,
      onExit: (_) {
        if (AppBus.hover.value == f.id) AppBus.hover.value = null;
      },
      child: GestureDetector(
        // правая кнопка мыши — меню действий
        onSecondaryTapUp: selecting ? null : (d) => _contextMenu(f, d.globalPosition),
        child: ListTile(
      selected: checked,
      leading: selecting
          ? Checkbox(value: checked, onChanged: (_) => setState(() => checked ? _sel.remove(f.id) : _sel.add(f.id)))
          : Row(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 4,
                height: 44,
                margin: const EdgeInsets.only(right: 6),
                decoration: BoxDecoration(
                  color: f.crop.isEmpty ? Colors.transparent : cropColor(f.crop),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              FieldThumb(f, dimmed: f.hidden),
            ]),
      title: Text(f.name, style: f.hidden ? const TextStyle(color: Colors.grey) : null),
      subtitle: Text('$val\n'
          '${f.season.isEmpty ? '' : '🗓 ${f.season} · '}'
          '${!_grouped && f.group.isNotEmpty ? '📁 ${f.group} · ' : ''}'
          '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}'
          '${f.photos.isNotEmpty ? ' · 📷 ${f.photos.length}' : ''}'
          '${f.crop.isNotEmpty ? ' · ${f.crop}' : ''}'
          '${_ndvi[f.id] != null ? ' · NDVI ${_ndvi[f.id]!.toStringAsFixed(2)}' : ''}'
          '${_yield[f.id] != null ? ' · ${_yield[f.id]!.toStringAsFixed(1)} ц/га' : ''}'
          '${f.hidden ? ' · скрыт на карте' : ''}'
          '${f.canUnmerge ? ' · объединено из ${f.mergedFrom.length}' : ''}'),
      isThreeLine: true,
      onLongPress: () => setState(() => checked ? _sel.remove(f.id) : _sel.add(f.id)),
      onTap: selecting
          ? () => setState(() => checked ? _sel.remove(f.id) : _sel.add(f.id))
          : () => AppBus.showOnMap(FieldAction([f])),
      trailing: selecting
          ? null
          : Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(
              tooltip: f.hidden ? 'Показывать на карте' : 'Скрыть на карте',
              visualDensity: VisualDensity.compact,
              icon: Icon(f.hidden ? Icons.visibility_off : Icons.visibility_outlined, size: 20),
              onPressed: () => _setHidden([f], !f.hidden),
            ),
            PopupMenuButton<String>(
              onSelected: (v) {
                switch (v) {
                  case 'unmerge':
                    _unmerge(f);
                  case 'agro':
                    _openAgro(f);
                  case 'show':
                    AppBus.showOnMap(FieldAction([f]));
                  case 'edit':
                    AppBus.showOnMap(FieldAction([f], edit: true));
                  case 'card':
                    _openCard(f);
                  case 'sown':
                    _sownSheet(f);
                  case 'export':
                    _export([f]);
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'show', child: Text('Показать на карте')),
                if (f.type != MeasureType.poi)
                  const PopupMenuItem(value: 'edit', child: Text('Изменить контур')),
                const PopupMenuItem(
                    value: 'card', child: Text('Карточка: группа, сезон, фото, высоты, загонки')),
                if (f.type == MeasureType.area && !f.isStrip)
                  const PopupMenuItem(value: 'sown', child: Text('Фактически посеяно и базовые границы')),
                const PopupMenuItem(value: 'export', child: Text('Экспорт')),
                if (s.agroTab && f.type == MeasureType.area)
                  const PopupMenuItem(value: 'agro', child: Text('Агро-карточка: журнал, NDVI, урожай, экономика')),
                if (f.canUnmerge)
                  PopupMenuItem(value: 'unmerge', child: Text('Разъединить на ${f.mergedFrom.length} исходных')),
              ],
            ),
          ]),
        ),
      ),
    );
  }

  /// Меню по правой кнопке мыши (ПК).
  Future<void> _contextMenu(FieldRecord f, Offset at) async {
    final o = Overlay.of(context).context.findRenderObject() as RenderBox;
    final v = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & o.size),
      items: [
        const PopupMenuItem(value: 'show', child: ListTile(leading: Icon(Icons.map_outlined), title: Text('Показать на карте'))),
        if (f.type != MeasureType.poi)
          const PopupMenuItem(value: 'edit', child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('Изменить контур'))),
        const PopupMenuItem(value: 'card', child: ListTile(leading: Icon(Icons.description_outlined), title: Text('Карточка'))),
        if (s.agroTab && f.type == MeasureType.area)
          const PopupMenuItem(value: 'agro', child: ListTile(leading: Icon(Icons.eco_outlined), title: Text('Агро-карточка'))),
        PopupMenuItem(
            value: 'hide',
            child: ListTile(
                leading: Icon(f.hidden ? Icons.visibility_outlined : Icons.visibility_off),
                title: Text(f.hidden ? 'Показывать на карте' : 'Скрыть на карте'))),
        if (f.type == MeasureType.area && !f.isStrip)
          const PopupMenuItem(value: 'sown', child: ListTile(leading: Icon(Icons.grass), title: Text('Фактически посеяно, базовые границы'))),
        const PopupMenuItem(value: 'export', child: ListTile(leading: Icon(Icons.ios_share), title: Text('Экспорт'))),
        const PopupMenuItem(value: 'select', child: ListTile(leading: Icon(Icons.check_box_outlined), title: Text('Выбрать'))),
        if (f.canUnmerge)
          const PopupMenuItem(value: 'unmerge', child: ListTile(leading: Icon(Icons.call_split), title: Text('Разъединить'))),
        const PopupMenuItem(value: 'delete', child: ListTile(leading: Icon(Icons.delete_outline), title: Text('В корзину'))),
      ],
    );
    switch (v) {
      case 'show':
        AppBus.showOnMap(FieldAction([f]));
      case 'edit':
        AppBus.showOnMap(FieldAction([f], edit: true));
      case 'card':
        _openCard(f);
      case 'agro':
        _openAgro(f);
      case 'hide':
        _setHidden([f], !f.hidden);
      case 'sown':
        _sownSheet(f);
      case 'export':
        _export([f]);
      case 'select':
        setState(() => _sel.add(f.id));
      case 'unmerge':
        _unmerge(f);
      case 'delete':
        setState(() {
          _sel
            ..clear()
            ..add(f.id);
        });
        _bulk('delete');
    }
  }

  /// Плитка поля: крупная миниатюра контура.
  Widget _gridTile(FieldRecord f) {
    final a = Agro.of(context);
    final checked = _sel.contains(f.id);
    void toggle() => setState(() => checked ? _sel.remove(f.id) : _sel.add(f.id));
    return MouseRegion(
      onEnter: (_) => AppBus.hover.value = f.id,
      onExit: (_) {
        if (AppBus.hover.value == f.id) AppBus.hover.value = null;
      },
      child: GestureDetector(
        onSecondaryTapUp: _sel.isNotEmpty ? null : (d) => _contextMenu(f, d.globalPosition),
        child: Card(
          margin: const EdgeInsets.all(4),
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: checked ? a.accent : a.panelBorder, width: checked ? 2.5 : 1),
          ),
          child: InkWell(
            onTap: _sel.isNotEmpty ? toggle : () => AppBus.showOnMap(FieldAction([f])),
            onLongPress: toggle,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(height: 4, color: f.crop.isEmpty ? a.panelBorder : cropColor(f.crop)),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: LayoutBuilder(
                    builder: (_, c) => Center(child: FieldThumb(f, size: c.biggest.shortestSide, dimmed: f.hidden)),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                  Text(
                    [
                      if (f.type == MeasureType.area) fmtArea(f.area, s.areaUnit),
                      if (f.type == MeasureType.distance) fmtLength(f.perimeter, s.lengthUnit),
                      if (f.crop.isNotEmpty) f.crop,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: a.muted, fontSize: 12),
                  ),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _grid(List<FieldRecord> vis) => GridView.extent(
        maxCrossAxisExtent: 190,
        childAspectRatio: .82,
        padding: const EdgeInsets.all(6),
        children: [for (final f in vis) _gridTile(f)],
      );

  void _openAgro(FieldRecord f) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => FieldCardScreen(settings: s, field: f)));

  Future<void> _setHidden(List<FieldRecord> list, bool hidden) async {
    for (final r in list) {
      r.hidden = hidden;
    }
    await FieldStore.upsertAll(list);
    AppBus.changed();
    await _reload();
  }

  Future<void> _unmerge(FieldRecord f) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Разъединить поле?'),
        content: Text('Вернутся исходные поля (${f.mergedFrom.length} шт.) в том виде, как до объединения. '
            '«${f.name}» уйдёт в корзину, его можно будет восстановить.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Разъединить')),
        ],
      ),
    );
    if (ok != true) return;
    final n = await FieldStore.unmerge(f);
    _toast('Возвращено полей: $n');
    AppBus.changed();
    await _reload();
  }

  /// Поле и под ним — раскрывающийся список его загонок.
  List<Widget> _withStrips(FieldRecord f) {
    final kids = (_strips[f.id] ?? const <FieldRecord>[]).where((e) => e.archived == f.archived).toList();
    final sown = _sown[f.id];
    final sownRow = sown == null ? null : _sownTile(f, sown);
    if (kids.isEmpty) return [_tile(f), if (sownRow != null) sownRow];
    final open = _openStrips.contains(f.id);
    final sum = kids.fold<double>(0, (a, e) => a + e.area);
    return [
      _tile(f),
      if (sownRow != null) sownRow,
      Padding(
        padding: const EdgeInsets.only(left: 40),
        child: ListTile(
          dense: true,
          leading: const Icon(Icons.view_column, size: 20),
          title: Text('Загонки: ${kids.length} · ${fmtArea(sum, s.areaUnit)}'),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(
              tooltip: 'Показать загонки на карте',
              icon: const Icon(Icons.map_outlined, size: 20),
              onPressed: () => AppBus.showOnMap(FieldAction(kids)),
            ),
            Icon(open ? Icons.expand_less : Icons.expand_more),
          ]),
          onTap: () => setState(() => open ? _openStrips.remove(f.id) : _openStrips.add(f.id)),
        ),
      ),
      if (open)
        for (final k in kids) Padding(padding: const EdgeInsets.only(left: 40), child: _tile(k)),
    ];
  }

  /// Строка под полем: фактически посеянная площадь сезона.
  Widget _sownTile(FieldRecord f, FieldRecord k) {
    final pct = f.area > 0 ? k.area / f.area * 100 : 0.0;
    final rest = f.area - k.area;
    return Padding(
      padding: const EdgeInsets.only(left: 40),
      child: ListTile(
        dense: true,
        leading: const Icon(Icons.grass, size: 20, color: Color(0xFFFF6F00)),
        title: Text('Фактически посеяно: ${fmtArea(k.area, s.areaUnit)} · ${pct.toStringAsFixed(0)}% границ поля'),
        subtitle: Text(rest > 1 ? 'Не засеяно: ${fmtArea(rest, s.areaUnit)}' : 'Засеяно всё поле'),
        trailing: IconButton(
          tooltip: 'Изменить контур посева на карте',
          icon: const Icon(Icons.edit_outlined, size: 20),
          onPressed: () => AppBus.showOnMap(FieldAction([k], edit: true)),
        ),
        onTap: () => AppBus.showOnMap(FieldAction([f, k])),
      ),
    );
  }

  /// Создаёт контур «фактически посеяно» на основе границ поля (его потом можно подрезать на карте).
  Future<FieldRecord> _sownCreate(FieldRecord f) async {
    List<LatLng> cp(List<LatLng> l) => List<LatLng>.of(l);
    final rec = FieldRecord(
      id: FieldStore.newId(),
      name: '${f.name} — посеяно ${f.season.isEmpty ? '' : f.season}'.trim(),
      type: MeasureType.area,
      points: cp(f.points),
      holes: [for (final h in f.holes) cp(h)],
      parts: [for (final p in f.parts) FieldPart(cp(p.outer), [for (final h in p.holes) cp(h)])],
      created: DateTime.now(),
      group: f.group,
      season: f.season,
      crop: f.crop,
      parentId: f.id,
      role: 'sown',
      lineage: f.lineage,
      color: 0xFFFF6F00,
      dashed: true,
      fillOpacity: 0.35,
      hatch: 1,
      note: 'Фактически посеянная площадь сезона ${f.season}',
    );
    rec.logChange('Создан контур «фактически посеяно»');
    await FieldStore.upsert(rec);
    AppBus.changed();
    await _reload();
    return rec;
  }

  /// «Фактически посеяно» и базовые границы поля.
  Future<void> _sownSheet(FieldRecord f) async {
    final cur = _sown[f.id];
    final others = _all.where((e) => e.lineage == f.lineage && e.id != f.id && !e.isStrip && e.type == MeasureType.area).toList()
      ..sort((a, b) => a.season.compareTo(b.season));
    final act = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text('${f.name} · сезон ${f.season.isEmpty ? '—' : f.season}', style: Theme.of(ctx).textTheme.titleMedium),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'Границы поля: ${fmtArea(f.area, s.areaUnit)}'
                '${cur == null ? '\nФактически посеяно: контур не задан' : '\nФактически посеяно: ${fmtArea(cur.area, s.areaUnit)} '
                    '(${f.area > 0 ? (cur.area / f.area * 100).toStringAsFixed(0) : '—'}% границ поля)'}',
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 0),
              child: Text('Фактически посеяно (этот сезон)', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
            if (cur == null) ...[
              ListTile(
                  leading: const Icon(Icons.draw_outlined),
                  title: const Text('Нарисовать на карте'),
                  subtitle: const Text('Контур создаётся по границам поля, вершины подрезаются на карте'),
                  onTap: () => Navigator.pop(ctx, 'draw')),
              ListTile(
                  leading: const Icon(Icons.crop_square),
                  title: const Text('Посеяно всё поле'),
                  subtitle: const Text('Копия границ поля без правки'),
                  onTap: () => Navigator.pop(ctx, 'all')),
            ] else ...[
              ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Изменить контур на карте'), onTap: () => Navigator.pop(ctx, 'draw')),
              ListTile(leading: const Icon(Icons.map_outlined), title: const Text('Показать поле и посев на карте'), onTap: () => Navigator.pop(ctx, 'show')),
              ListTile(leading: const Icon(Icons.restart_alt), title: const Text('Сбросить к границам поля'), onTap: () => Navigator.pop(ctx, 'reset')),
              ListTile(leading: const Icon(Icons.delete_outline), title: const Text('Удалить контур посева'), onTap: () => Navigator.pop(ctx, 'remove')),
            ],
            const Divider(),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 0),
              child: Text('Базовые границы поля', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
            ListTile(
              leading: const Icon(Icons.layers_outlined),
              enabled: others.isNotEmpty,
              title: const Text('Сделать эти границы базовыми для всех сезонов'),
              subtitle: Text(others.isEmpty
                  ? 'У поля один сезон. Новые сезоны («Копировать в сезон») получают границы поля'
                  : 'Контур, вырезы и части перейдут в сезоны: ${others.map((e) => e.season.isEmpty ? '—' : e.season).join(', ')}'),
              onTap: others.isEmpty ? null : () => Navigator.pop(ctx, 'base'),
            ),
            const SizedBox(height: 8),
          ]),
        ),
      ),
    );
    if (act == null || !mounted) return;
    switch (act) {
      case 'draw':
        final r = cur ?? await _sownCreate(f);
        AppBus.showOnMap(FieldAction([r], edit: true));
      case 'all':
        await _sownCreate(f);
        _toast('Контур посева создан: всё поле, ${fmtArea(f.area, s.areaUnit)}');
      case 'show':
        AppBus.showOnMap(FieldAction([f, cur!]));
      case 'reset':
        if (!await _confirm('Сбросить контур посева к границам поля?', 'Нарисованный контур будет заменён копией границ поля.')) return;
        await FieldStore.remove(cur!.id);
        await _sownCreate(f);
        _toast('Контур посева сброшен к границам поля');
      case 'remove':
        if (!await _confirm('Удалить контур посева?', 'Контур «фактически посеяно» этого сезона уйдёт в корзину на 30 дней.')) return;
        await FieldStore.remove(cur!.id);
        AppBus.changed();
        await _reload();
      case 'base':
        if (!await _confirm('Сделать границы базовыми?',
            'Контур, вырезы и части сезона ${f.season} заменят границы в сезонах: ${others.map((e) => e.season).join(', ')}. '
            'Контуры «фактически посеяно» не меняются.')) return;
        for (final o in others) {
          o.points = List<LatLng>.of(f.points);
          o.holes = [for (final h in f.holes) List<LatLng>.of(h)];
          o.parts = [for (final p in f.parts) FieldPart(List<LatLng>.of(p.outer), [for (final h in p.holes) List<LatLng>.of(h)])];
          o.updated = DateTime.now();
          o.logChange('Базовые границы из сезона ${f.season}');
        }
        await FieldStore.upsertAll(others);
        AppBus.changed();
        await _reload();
        _toast('Базовые границы применены: сезонов ${others.length}');
    }
  }

  Future<bool> _confirm(String title, String text) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Да')),
        ],
      ),
    );
    return r == true;
  }

  int _stripNo(FieldRecord r) => int.tryParse(RegExp(r'(\d+)\s*$').firstMatch(r.name)?.group(1) ?? '') ?? 0;

  List<Widget> _groupedList(List<FieldRecord> vis) {
    final map = <String, List<FieldRecord>>{};
    for (final f in vis) {
      map.putIfAbsent(f.group, () => []).add(f);
    }
    final keys = map.keys.toList()
      ..sort((a, b) => a.isEmpty ? 1 : (b.isEmpty ? -1 : a.toLowerCase().compareTo(b.toLowerCase())));
    final out = <Widget>[];
    for (final g in keys) {
      final items = map[g]!;
      final open = !_collapsed.contains(g);
      final allSel = items.every((e) => _sel.contains(e.id));
      out.add(Material(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: ListTile(
          dense: true,
          leading: Icon(open ? Icons.folder_open : Icons.folder_outlined),
          title: Text(g.isEmpty ? 'Без группы' : g, style: const TextStyle(fontWeight: FontWeight.bold)),
          subtitle: Text(_totals(items)),
          onTap: () => setState(() => open ? _collapsed.add(g) : _collapsed.remove(g)),
          onLongPress: g.isEmpty ? null : () => _renameGroup(g),
          trailing: IconButton(
            tooltip: 'Выбрать всю группу',
            icon: Icon(allSel ? Icons.check_box : Icons.check_box_outline_blank),
            onPressed: () => setState(() {
              if (allSel) {
                _sel.removeAll(items.map((e) => e.id));
              } else {
                _sel.addAll(items.map((e) => e.id));
              }
            }),
          ),
        ),
      ));
      if (open) out.addAll(items.expand(_withStrips));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final vis = _visible;
    final selecting = _sel.isNotEmpty;

    return PopScope(
      canPop: !selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && selecting) setState(_sel.clear);
      },
      child: Scaffold(
        appBar: selecting
            ? AppBar(
                leading: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(_sel.clear)),
                title: Text('Выбрано: ${_sel.length}'),
                actions: [
                  IconButton(
                    tooltip: 'Выбрать все видимые',
                    icon: const Icon(Icons.select_all),
                    onPressed: () => setState(() => _sel.addAll(vis.map((e) => e.id))),
                  ),
                  IconButton(
                    tooltip: 'Показать на карте',
                    icon: const Icon(Icons.map_outlined),
                    onPressed: () => _bulk('show'),
                  ),
                  PopupMenuButton<String>(
                    onSelected: _bulk,
                    itemBuilder: (_) => [
                      const PopupMenuItem(value: 'group', child: Text('Переместить в группу…')),
                      const PopupMenuItem(value: 'season', child: Text('Назначить сезон…')),
                      const PopupMenuItem(value: 'crop', child: Text('Назначить культуру…')),
                      const PopupMenuItem(value: 'color', child: Text('Изменить цвет…')),
                      const PopupMenuItem(value: 'copy', child: Text('Копировать в новый сезон…')),
                      PopupMenuItem(value: 'archive', child: Text(_archive ? 'Вернуть из архива' : 'В архив')),
                      const PopupMenuItem(value: 'export', child: Text('Экспорт…')),
                      const PopupMenuItem(value: 'hideMap', child: Text('Скрыть на карте')),
                      const PopupMenuItem(value: 'showMap', child: Text('Показывать на карте')),
                      const PopupMenuItem(value: 'merge', child: Text('Объединить поля в одно')),
                      const PopupMenuItem(value: 'delete', child: Text('Удалить в корзину')),
                    ],
                  ),
                ],
              )
            : AppBar(
                title: Text(_archive ? 'Архив' : 'Поля и замеры'),
                actions: [
                  const SyncStatusButton(),
                  IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: 'Корзина',
                    onPressed: () => Navigator.push(
                        context, MaterialPageRoute(builder: (_) => TrashScreen(settings: s))),
                  ),
                  IconButton(
                      icon: const Icon(Icons.file_open),
                      tooltip: 'Импорт файлов',
                      onPressed: _import),
                  if (vis.isNotEmpty)
                    IconButton(
                        icon: const Icon(Icons.ios_share),
                        tooltip: 'Экспорт списка',
                        onPressed: () => _export(vis)),
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.sort),
                    tooltip: 'Сортировка и вид',
                    onSelected: (v) {
                      if (v == 'repair') {
                        Navigator.push(context, MaterialPageRoute(builder: (_) => const RepairNamesScreen()));
                      } else if (v == 'group') {
                        setState(() => _grouped = !_grouped);
                      } else if (v == 'grid') {
                        setState(() => s.fieldsGrid = !s.fieldsGrid);
                        s.save();
                      } else {
                        _setSort(_Sort.values.byName(v));
                      }
                    },
                    itemBuilder: (_) => [
                      for (final e in _sortTitles.entries)
                        CheckedPopupMenuItem(value: e.key.name, checked: _sort == e.key, child: Text(e.value)),
                      const PopupMenuDivider(),
                      CheckedPopupMenuItem(value: 'group', checked: _grouped, child: const Text('Группировать по группам')),
                      CheckedPopupMenuItem(value: 'grid', checked: s.fieldsGrid, child: const Text('Плитка с крупными контурами')),
                      const PopupMenuDivider(),
                      const PopupMenuItem(value: 'repair', child: Text('Починить названия («???» вместо букв)')),
                    ],
                  ),
                ],
              ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : AgroBackground(child: Column(children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Row(children: [
                    Expanded(
                      child: TextField(
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search),
                          hintText: 'Поиск',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (v) => setState(() => _query = v),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SegmentedButton<bool>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: false, icon: Icon(Icons.list), tooltip: 'Активные'),
                        ButtonSegment(value: true, icon: Icon(Icons.inventory_2), tooltip: 'Архив'),
                      ],
                      selected: {_archive},
                      onSelectionChanged: (v) => setState(() {
                        _archive = v.first;
                        _sel.clear();
                      }),
                    ),
                  ]),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: Row(children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        avatar: const Icon(Icons.calendar_month, size: 16),
                        label: const Text('Все сезоны'),
                        selected: _season == null,
                        onSelected: (_) => setState(() => _season = null),
                      ),
                    ),
                    for (final se in _seasons)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(se),
                          selected: _season == se,
                          onSelected: (v) => setState(() => _season = v ? se : null),
                        ),
                      ),
                    const SizedBox(width: 8),
                    for (final t in MeasureType.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: FilterChip(
                          avatar: Icon(_icon(t), size: 16),
                          label: Text(t.title),
                          selected: _typeFilter == t,
                          onSelected: (v) => setState(() => _typeFilter = v ? t : null),
                        ),
                      ),
                  ]),
                ),
                if (_all.any((e) => looksBroken(e.name)))
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.healing, color: SemColors.warn),
                    title: Text('Испорченные названия: ${_all.where((e) => looksBroken(e.name)).length}'),
                    subtitle: const Text('Знаки «?» вместо букв — нажмите, чтобы починить'),
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RepairNamesScreen())),
                  ),
                ListTile(
                  dense: true,
                  title: Text('Итого: ${_totals(vis)}'),
                  subtitle: const Text('Долгое нажатие — выбор нескольких; на группе — переименовать'),
                ),
                const Divider(height: 1),
                Expanded(
                  child: vis.isEmpty
                      ? (_archive
                          ? const EmptyState(icon: Icons.inventory_2, title: 'Архив пуст', text: 'Сюда попадают поля, убранные в архив.')
                          : (_all.where((e) => !e.archived).isEmpty
                              ? EmptyState(
                                  icon: Icons.grass,
                                  title: 'Замеров пока нет',
                                  text: 'Нарисуйте поле на карте, обойдите его с GPS или загрузите файл KML, SHP, GeoJSON.',
                                  action: 'Нарисовать поле',
                                  onAction: () {
                                    AppBus.tab.value = 0;
                                    AppBus.startDraw.value++;
                                  },
                                  secondary: 'Импорт файла',
                                  onSecondary: _import,
                                )
                              : const EmptyState(icon: Icons.search_off, title: 'Ничего не найдено', text: 'Измените поиск или фильтры.')))
                      : (s.fieldsGrid
                          ? _grid(vis)
                          : ListView(children: _grouped && _sort != _Sort.group ? _groupedList(vis) : vis.expand(_withStrips).toList())),
                ),
              ])),
      ),
    );
  }
}
