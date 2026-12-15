import 'package:flutter/material.dart';

import '../../agro/agro_store.dart';
import '../../data/storage.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'agro_common.dart';
import 'journal_calendar.dart';

/// Журнал работ: посев, обработки, удобрения, СЗР, уборка — по каждому полю.
class JournalScreen extends StatefulWidget {
  final AppSettings settings;
  final FieldRecord? field; // если задано — журнал одного поля
  const JournalScreen({super.key, required this.settings, this.field});

  @override
  State<JournalScreen> createState() => _JournalScreenState();
}

class _JournalScreenState extends State<JournalScreen> with SafeSetState {
  AgroData? _d;
  List<FieldRecord> _fields = [];
  late String _season = widget.field?.season ?? widget.settings.currentSeason;
  WorkKind? _kind;
  bool _calendar = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final d = await AgroStore.load();
    final f = await seasonFields(_season, includeArchived: true);
    if (mounted) {
      setState(() {
        _d = d;
        _fields = f;
      });
    }
  }

  FieldRecord? _fieldOf(WorkEntry w) =>
      _fields.where((f) => f.id == w.fieldId).firstOrNull ??
      _fields.where((f) => f.lineage == w.lineage).firstOrNull;

  Future<void> _edit([WorkEntry? w]) async {
    var field = widget.field;
    if (w == null && field == null) {
      field = await pickField(context, _fields.where((f) => !f.archived).toList(), title: 'Для какого поля запись?');
      if (field == null || !mounted) return;
    }
    final res = await Navigator.push<WorkEntry>(
      context,
      MaterialPageRoute(builder: (_) => WorkEditor(settings: widget.settings, entry: w, field: field ?? _fieldOf(w!), fields: _fields)),
    );
    if (res == null) return;
    final d = await AgroStore.load();
    d.works.removeWhere((e) => e.id == res.id);
    d.works.add(res);
    await AgroStore.save(d);
    _load();
  }

  Future<void> _delete(WorkEntry w) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить запись?'),
        content: Text('${workKindNames[w.kind]} · ${dmy(w.date)}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Удалить')),
        ],
      ),
    );
    if (ok != true) return;
    final d = await AgroStore.load();
    d.works.removeWhere((e) => e.id == w.id);
    await AgroStore.save(d);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    final f = widget.field;
    var list = d == null
        ? <WorkEntry>[]
        : (f != null ? d.worksFor(f) : d.works.where((w) => w.season == _season).toList()
          ..sort((a, b) => b.date.compareTo(a.date)));
    if (_kind != null) list = list.where((w) => w.kind == _kind).toList();
    final area = list.fold<double>(0, (a, w) => a + w.areaHa);

    return Scaffold(
      appBar: AppBar(
        title: Text(f == null ? 'Журнал работ · $_season' : 'Журнал: ${f.name}'),
        actions: [
          IconButton(
            tooltip: _calendar ? 'Списком' : 'Календарь',
            icon: Icon(_calendar ? Icons.view_list : Icons.calendar_month),
            onPressed: () => setState(() => _calendar = !_calendar),
          ),
          if (f == null)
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
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(),
        icon: const Icon(Icons.add),
        label: const Text('Запись'),
      ),
      body: AgroBackground(
        child: d == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 90), children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(label: const Text('Все'), selected: _kind == null, onSelected: (_) => setState(() => _kind = null)),
                    ),
                    for (final k in WorkKind.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(workKindNames[k]!),
                          selected: _kind == k,
                          onSelected: (_) => setState(() => _kind = _kind == k ? null : k),
                        ),
                      ),
                  ]),
                ),
                const SizedBox(height: 6),
                Text('Записей: ${list.length} · обработано ${fmtHa(area)}', style: TextStyle(color: Agro.of(context).muted)),
                const SizedBox(height: 6),
                if (list.isEmpty)
                  const AgroBox(
                    icon: Icons.menu_book,
                    title: 'Журнал пуст',
                    child: Text('Нажмите «Запись», чтобы внести посев, обработку, внесение удобрений или СЗР. '
                        'Работы из Fort Monitor можно добавить из отчёта «Обработка полей».'),
                  ),
                if (_calendar && list.isNotEmpty)
                  JournalCalendar(
                    works: list,
                    fieldName: (w) => _fieldOf(w)?.name ?? 'поле удалено',
                    onOpen: (w) => _edit(w),
                  )
                else
                  for (final w in list) _tile(w),
              ]),
      ),
    );
  }

  IconData _icon(WorkKind k) => switch (k) {
        WorkKind.tillage => Icons.agriculture,
        WorkKind.sowing => Icons.grass,
        WorkKind.fertilizer => Icons.science,
        WorkKind.spraying => Icons.water_drop,
        WorkKind.harvest => Icons.inventory_2,
        WorkKind.other => Icons.build,
      };

  Widget _tile(WorkEntry w) {
    final fld = _fieldOf(w);
    final a = Agro.of(context);
    final rate = w.rate == null ? '' : ' · ${_n(w.rate!)} ${w.rateUnit}';
    final total = w.total == null ? '' : ' · всего ${_n(w.total!)} ${w.rateUnit.split('/').first}';
    return AgroBox(
      margin: const EdgeInsets.only(bottom: 8),
      onTap: () => _edit(w),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        IconBadge(_icon(w.kind)),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${dmy(w.date)} · ${w.operation.isEmpty ? workKindNames[w.kind] : w.operation}',
                style: const TextStyle(fontWeight: FontWeight.w700)),
            if (widget.field == null) Text(fld?.name ?? 'поле удалено', style: TextStyle(color: a.gold, fontWeight: FontWeight.w600)),
            if (w.product.isNotEmpty) Text('${w.product}$rate$total'),
            Text([
              fmtHa(w.areaHa),
              if (w.machine.isNotEmpty) w.machine,
              if (w.operator.isNotEmpty) w.operator,
              if (w.source == 'fort') 'Fort Monitor',
            ].join(' · '), style: TextStyle(color: a.muted, fontSize: 13)),
            if (w.note.isNotEmpty) Text(w.note, style: TextStyle(color: a.muted, fontSize: 13)),
          ]),
        ),
        IconButton(onPressed: () => _delete(w), icon: const Icon(Icons.delete_outline)),
      ]),
    );
  }

  String _n(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);
}

/// Карточка записи журнала.
class WorkEditor extends StatefulWidget {
  final AppSettings settings;
  final WorkEntry? entry;
  final FieldRecord? field;
  final List<FieldRecord> fields;
  const WorkEditor({super.key, required this.settings, this.entry, this.field, this.fields = const []});

  @override
  State<WorkEditor> createState() => _WorkEditorState();
}

const _operations = {
  WorkKind.tillage: ['Вспашка', 'Дискование', 'Культивация', 'Глубокое рыхление', 'Боронование', 'Прикатывание', 'Лущение'],
  WorkKind.sowing: ['Посев', 'Пересев', 'Посадка'],
  WorkKind.fertilizer: ['Основное внесение', 'Припосевное', 'Подкормка', 'Листовая подкормка'],
  WorkKind.spraying: ['Гербицид', 'Фунгицид', 'Инсектицид', 'Десикация', 'Протравливание', 'Баковая смесь'],
  WorkKind.harvest: ['Прямое комбайнирование', 'Свал в валки', 'Подбор валков', 'Сенокос', 'Заготовка сенажа'],
  WorkKind.other: ['Снегозадержание', 'Обследование', 'Отбор проб почвы'],
};

class _WorkEditorState extends State<WorkEditor> with SafeSetState {
  late final WorkEntry? e = widget.entry;
  late FieldRecord? _field = widget.field;
  late DateTime _date = e?.date ?? DateTime.now();
  late WorkKind _kind = e?.kind ?? WorkKind.sowing;
  late final _op = TextEditingController(text: e?.operation ?? '');
  late final _machine = TextEditingController(text: e?.machine ?? '');
  late final _operator = TextEditingController(text: e?.operator ?? '');
  late final _product = TextEditingController(text: e?.product ?? '');
  late final _rate = TextEditingController(text: e?.rate == null ? '' : '${e!.rate}');
  late String _unit = e?.rateUnit ?? 'кг/га';
  late final _area = TextEditingController(
      text: (e?.areaHa ?? (widget.field == null ? 0 : haOf(widget.field!))).toStringAsFixed(2));
  late final _note = TextEditingController(text: e?.note ?? '');

  List<String> _recent(String Function(WorkEntry) f) {
    final d = _cacheWorks;
    final seen = <String>{};
    final out = <String>[];
    for (final w in d.reversed) {
      final v = f(w).trim();
      if (v.isNotEmpty && seen.add(v)) out.add(v);
      if (out.length >= 8) break;
    }
    return out;
  }

  List<WorkEntry> _cacheWorks = [];

  @override
  void initState() {
    super.initState();
    AgroStore.load().then((d) {
      if (mounted) setState(() => _cacheWorks = d.works..sort((a, b) => a.date.compareTo(b.date)));
    });
  }

  Widget _suggest(TextEditingController c, List<String> items) => items.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 4),
          child: Wrap(spacing: 6, runSpacing: 4, children: [
            for (final s in items)
              ActionChip(
                label: Text(s, style: const TextStyle(fontSize: 12)),
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => c.text = s),
              ),
          ]),
        );

  void _save() {
    final f = _field;
    if (f == null) {
      toast(context, 'Выберите поле');
      return;
    }
    final w = WorkEntry(
      id: e?.id ?? AgroStore.newId(),
      fieldId: f.id,
      lineage: f.lineage,
      season: f.season,
      date: _date,
      kind: _kind,
      operation: _op.text.trim(),
      machine: _machine.text.trim(),
      operator: _operator.text.trim(),
      product: _product.text.trim(),
      rate: parseNum(_rate.text),
      rateUnit: _unit,
      areaHa: parseNum(_area.text) ?? haOf(f),
      note: _note.text.trim(),
      source: e?.source ?? '',
      contour: e?.contour,
    );
    Navigator.pop(context, w);
  }

  @override
  Widget build(BuildContext context) {
    final f = _field;
    return Scaffold(
      appBar: AppBar(
        title: Text(e == null ? 'Новая запись' : 'Запись журнала'),
        actions: [IconButton(onPressed: _save, icon: const Icon(Icons.check))],
      ),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.grass),
          title: Text(f?.name ?? 'Выберите поле'),
          subtitle: f == null ? null : Text('${fmtHa(haOf(f))} · сезон ${f.season}${f.crop.isEmpty ? '' : ' · ${f.crop}'}'),
          trailing: widget.fields.isEmpty ? null : const Icon(Icons.edit_outlined),
          onTap: widget.fields.isEmpty
              ? null
              : () async {
                  final x = await pickField(context, widget.fields);
                  if (x != null) {
                    setState(() {
                      _field = x;
                      _area.text = haOf(x).toStringAsFixed(2);
                    });
                  }
                },
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.event),
          title: Text(dmy(_date)),
          subtitle: const Text('Дата работы'),
          onTap: () async {
            final d = await showDatePicker(
              context: context,
              initialDate: _date,
              firstDate: DateTime(2000),
              lastDate: DateTime.now().add(const Duration(days: 365)),
            );
            if (d != null) setState(() => _date = d);
          },
        ),
        const SizedBox(height: 4),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final k in WorkKind.values)
            ChoiceChip(
              label: Text(workKindNames[k]!),
              selected: _kind == k,
              onSelected: (_) => setState(() {
                _kind = k;
                if (k == WorkKind.spraying && _unit == 'кг/га') _unit = 'л/га';
              }),
            ),
        ]),
        const SizedBox(height: 10),
        TextField(controller: _op, decoration: const InputDecoration(labelText: 'Операция')),
        _suggest(_op, _operations[_kind]!),
        TextField(
          controller: _product,
          decoration: InputDecoration(
            labelText: switch (_kind) {
              WorkKind.sowing => 'Культура, сорт, семена',
              WorkKind.fertilizer => 'Удобрение (аммофос, карбамид…)',
              WorkKind.spraying => 'Препарат(ы) и действующее вещество',
              WorkKind.harvest => 'Культура',
              _ => 'Материал / препарат',
            },
            helperText: _kind == WorkKind.spraying
                ? 'Укажите препарат — по нему проверяется последействие гербицидов в севообороте'
                : null,
            helperMaxLines: 2,
          ),
        ),
        _suggest(_product, _recent((w) => w.kind == _kind ? w.product : '')),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _rate,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Норма'),
            ),
          ),
          const SizedBox(width: 10),
          DropdownButton<String>(
            value: _unit,
            items: [
              for (final u in ['кг/га', 'л/га', 'т/га', 'шт/га', 'млн шт/га', 'ц/га'])
                DropdownMenuItem(value: u, child: Text(u)),
            ],
            onChanged: (v) => setState(() => _unit = v ?? _unit),
          ),
        ]),
        TextField(
          controller: _area,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'Обработанная площадь, га',
            helperText: (e?.contour.isNotEmpty ?? false) ? 'Площадь и контур записаны по GPS (агроуказатель)' : null,
          ),
        ),
        TextField(controller: _machine, decoration: const InputDecoration(labelText: 'Техника / агрегат')),
        _suggest(_machine, _recent((w) => w.machine)),
        TextField(controller: _operator, decoration: const InputDecoration(labelText: 'Механизатор')),
        _suggest(_operator, _recent((w) => w.operator)),
        TextField(controller: _note, maxLines: 3, decoration: const InputDecoration(labelText: 'Заметка')),
        const SizedBox(height: 16),
        FilledButton.icon(onPressed: _save, icon: const Icon(Icons.save_outlined), label: const Text('Сохранить')),
      ]),
    );
  }
}
