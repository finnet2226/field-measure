import 'package:flutter/material.dart';

import '../../agro/agro_store.dart';
import '../../agro/economics.dart';
import '../../data/storage.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'agro_common.dart';

/// Калькулятор: семена, удобрения по действующему веществу, баковая смесь.
class CalcScreen extends StatefulWidget {
  final AppSettings settings;
  const CalcScreen({super.key, required this.settings});

  @override
  State<CalcScreen> createState() => _CalcScreenState();
}

/// Культура: норма высева (млн всхожих зёрен/га), масса 1000 зёрен (г), семян в посевной единице (0 — нет).
const _seedDefaults = <String, (double, double, int)>{
  'Пшеница яровая': (4.5, 38, 0),
  'Пшеница озимая': (5.0, 42, 0),
  'Ячмень': (4.0, 45, 0),
  'Овёс': (5.0, 35, 0),
  'Рожь': (5.0, 30, 0),
  'Подсолнечник': (0.055, 70, 150000),
  'Кукуруза': (0.07, 300, 80000),
  'Рапс': (1.2, 4, 0),
  'Горчица': (1.5, 3, 0),
  'Горох': (1.0, 220, 0),
  'Нут': (0.5, 300, 0),
  'Чечевица': (2.0, 50, 0),
  'Соя': (0.5, 160, 0),
  'Лён': (6.0, 7, 0),
  'Гречиха': (3.0, 30, 0),
  'Просо': (3.5, 7, 0),
  'Сафлор': (0.4, 40, 0),
};

/// Удобрение: N, P2O5, K2O, S в % и плотность (для жидких, кг/л; 0 — твёрдое).
const _ferts = <String, (double, double, double, double, double)>{
  'Карбамид (мочевина)': (46, 0, 0, 0, 0),
  'Аммиачная селитра': (34.4, 0, 0, 0, 0),
  'Сульфат аммония': (21, 0, 0, 24, 0),
  'КАС-32': (32, 0, 0, 0, 1.32),
  'КАС-28': (28, 0, 0, 0, 1.28),
  'Аммофос 12-52': (12, 52, 0, 0, 0),
  'Диаммофоска 10-26-26': (10, 26, 26, 0, 0),
  'Нитроаммофоска 16-16-16': (16, 16, 16, 0, 0),
  'Суперфосфат двойной': (0, 46, 0, 0, 0),
  'Хлористый калий': (0, 0, 60, 0, 0),
  'Сульфоаммофос 20-20+14S': (20, 20, 0, 14, 0),
};

class _CalcScreenState extends State<CalcScreen> with SingleTickerProviderStateMixin, SafeSetState {
  late final _tabs = TabController(length: 3, vsync: this);
  List<FieldRecord> _all = [];
  final Set<String> _sel = {};
  final _areaC = TextEditingController();
  AgroData? _d;
  List<String> _products = []; // препараты из журнала и цен — подсказки при вводе

  // семена
  String _crop = 'Пшеница яровая';
  final _norm = TextEditingController(text: '4.5');
  final _m1000 = TextEditingController(text: '38');
  final _germ = TextEditingController(text: '95');
  final _purity = TextEditingController(text: '98');
  final _seedBag = TextEditingController(text: '1000');
  final _seeder = TextEditingController();
  final _seedPrice = TextEditingController();
  // удобрения
  String _fert = 'Карбамид (мочевина)';
  static const _customFert = 'Своё удобрение…';
  final _cust = [TextEditingController(text: '0'), TextEditingController(text: '0'), TextEditingController(text: '0'), TextEditingController(text: '0')];
  int _nutr = 0; // 0 N, 1 P, 2 K, 3 S
  final _target = TextEditingController(text: '40');
  final _spreader = TextEditingController();
  final _fertPrice = TextEditingController();
  // баковая смесь
  final _water = TextEditingController(text: '150');
  final _tank = TextEditingController(text: '3000');
  final _mix = <_Prod>[];

  @override
  void initState() {
    super.initState();
    _addProduct();
    _init();
  }

  Future<void> _init() async {
    final f = await seasonFields(widget.settings.currentSeason);
    final d = await AgroStore.load();
    final names = <String>{
      ...d.works.where((w) => w.kind == WorkKind.spraying && w.product.trim().isNotEmpty).map((w) => w.product.trim()),
      ...d.prices.keys,
    }.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    if (!mounted) return;
    setState(() {
      _all = f;
      _d = d;
      _products = names;
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    for (final c in [_areaC, _norm, _m1000, _germ, _purity, _seedBag, _seeder, _seedPrice, _target, _spreader, _fertPrice, _water, _tank, ..._cust]) {
      c.dispose();
    }
    for (final m in _mix) {
      m.dispose();
    }
    super.dispose();
  }

  void _addProduct() => _mix.add(_Prod());

  double get _area => parseNum(_areaC.text) ?? 0;

  List<FieldRecord> get _selFields => _all.where((f) => _sel.contains(f.id)).toList();

  String _n(double v, [int d = 1]) => v.isFinite ? v.toStringAsFixed(d) : '—';

  static String _trim(double v, [int d = 2]) {
    final t = v.toStringAsFixed(d);
    return t.contains('.') ? t.replaceFirst(RegExp(r'\.?0+$'), '') : t;
  }

  /// Выбор поля: площадь подставляется сама, культура — в расчёт семян.
  void _applySelection(Set<String> ids) {
    setState(() {
      _sel
        ..clear()
        ..addAll(ids);
      final sum = _selFields.fold<double>(0, (a, f) => a + haOf(f));
      if (_sel.isNotEmpty) _areaC.text = _trim(sum);
      final crops = _selFields.map((f) => f.crop).where((c) => c.isNotEmpty).toSet();
      if (crops.length == 1) _setCrop(crops.first, silent: true);
    });
  }

  String? _matchCrop(String crop) {
    final c = crop.toLowerCase();
    for (final k in _seedDefaults.keys) {
      if (k.toLowerCase() == c) return k;
    }
    for (final k in _seedDefaults.keys) {
      final base = k.toLowerCase().split(' ').first;
      if (c.startsWith(base) || base.startsWith(c.split(' ').first)) return k;
    }
    return null;
  }

  void _setCrop(String crop, {bool silent = false}) {
    final k = _seedDefaults.containsKey(crop) ? crop : _matchCrop(crop);
    if (k == null) return;
    final d = _seedDefaults[k]!;
    void apply() {
      _crop = k;
      _norm.text = _trim(d.$1, 3);
      _m1000.text = d.$2.toStringAsFixed(0);
      _seedBag.text = d.$3 > 0 ? '' : _seedBag.text;
      final p = _d?.prices[k] ?? _d?.prices['Семена $k'];
      if (p != null) _seedPrice.text = _trim(p);
    }

    silent ? apply() : setState(apply);
  }

  Future<void> _pickMany() async {
    final tmp = Set<String>.of(_sel);
    var q = '';
    final res = await showDialog<Set<String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final list = _all.where((f) => q.isEmpty || f.name.toLowerCase().contains(q) || f.crop.toLowerCase().contains(q)).toList();
        final sum = _all.where((f) => tmp.contains(f.id)).fold<double>(0, (a, f) => a + haOf(f));
        return AlertDialog(
          title: Text('Поля: ${tmp.length} · ${fmtHa(sum)}'),
          contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
          content: SizedBox(
            width: 420,
            height: 420,
            child: Column(children: [
              TextField(
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Поиск по названию или культуре', isDense: true),
                onChanged: (v) => setD(() => q = v.trim().toLowerCase()),
              ),
              Row(children: [
                TextButton(onPressed: () => setD(() => tmp.addAll(list.map((e) => e.id))), child: const Text('Выбрать все')),
                TextButton(onPressed: () => setD(tmp.clear), child: const Text('Снять')),
              ]),
              Expanded(
                child: ListView(children: [
                  for (final f in list)
                    CheckboxListTile(
                      dense: true,
                      value: tmp.contains(f.id),
                      title: Text(f.name),
                      subtitle: Text('${fmtHa(haOf(f))}${f.crop.isEmpty ? '' : ' · ${f.crop}'}'),
                      onChanged: (v) => setD(() => v == true ? tmp.add(f.id) : tmp.remove(f.id)),
                    ),
                ]),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(ctx, tmp), child: const Text('Готово')),
          ],
        );
      }),
    );
    if (res != null) _applySelection(res);
  }

  Widget _areaPicker() {
    final a = Agro.of(context);
    final String value = _sel.isEmpty ? '_manual' : (_sel.length == 1 ? _sel.first : '_multi');
    final fieldsHa = _selFields.fold<double>(0, (s, f) => s + haOf(f));
    final partial = _sel.isNotEmpty && (_area - fieldsHa).abs() > 0.005;
    return AgroBox(
      title: 'Где работаем',
      icon: Icons.grass,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        DropdownButtonFormField<String>(
          // ignore: deprecated_member_use
          value: value,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Поле', isDense: true),
          items: [
            const DropdownMenuItem(value: '_manual', child: Text('Без поля — ввести площадь')),
            DropdownMenuItem(
              value: '_multi',
              child: Text(_sel.length > 1 ? 'Несколько полей: ${_sel.length}' : 'Несколько полей…'),
            ),
            for (final f in _all)
              DropdownMenuItem(
                value: f.id,
                child: Text('${f.name} · ${fmtHa(haOf(f))}${f.crop.isEmpty ? '' : ' · ${f.crop}'}', overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (v) {
            if (v == null) return;
            if (v == '_multi') {
              _pickMany();
            } else if (v == '_manual') {
              _applySelection({});
            } else {
              _applySelection({v});
            }
          },
        ),
        if (_sel.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(spacing: 6, runSpacing: 4, children: [
              for (final f in _selFields)
                InputChip(
                  label: Text('${f.name} ${haOf(f).toStringAsFixed(1)}'),
                  onDeleted: () => _applySelection(Set.of(_sel)..remove(f.id)),
                  visualDensity: VisualDensity.compact,
                ),
              ActionChip(avatar: const Icon(Icons.edit_outlined, size: 16), label: const Text('Изменить'), onPressed: _pickMany),
            ]),
          ),
        const SizedBox(height: 6),
        TextField(
          controller: _areaC,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'Обрабатываемая площадь',
            suffixText: 'га',
            isDense: true,
            helperText: partial ? 'Часть поля: ${_n(_area / fieldsHa * 100, 0)} % от ${fmtHa(fieldsHa)}' : null,
            suffixIcon: partial
                ? IconButton(
                    tooltip: 'Вся площадь полей',
                    icon: const Icon(Icons.restart_alt),
                    onPressed: () => setState(() => _areaC.text = _trim(fieldsHa)),
                  )
                : null,
          ),
          onChanged: (_) => setState(() {}),
        ),
        if (_all.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('Полей в сезоне ${widget.settings.currentSeason} нет — укажите площадь вручную', style: TextStyle(color: a.muted)),
          ),
      ]),
    );
  }

  Widget _num(TextEditingController c, String label, {String? suffix, String? helper}) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: TextField(
          controller: c,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: label, suffixText: suffix, helperText: helper, isDense: true),
          onChanged: (_) => setState(() {}),
        ),
      );

  String get _cur => widget.settings.currency;

  /// Запись результата в журнал работ: по одной записи на каждое выбранное поле.
  Future<void> _toJournal(WorkKind kind, String operation, List<(String, double, String)> items) async {
    final fields = _selFields;
    if (fields.isEmpty) {
      toast(context, 'Выберите поле, чтобы записать работу в журнал');
      return;
    }
    final good = items.where((e) => e.$1.trim().isNotEmpty && e.$2 > 0).toList();
    if (good.isEmpty) {
      toast(context, 'Нет данных для записи');
      return;
    }
    var date = DateTime.now();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Записать в журнал'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${workKindNames[kind]} · ${fields.length == 1 ? fields.first.name : '${fields.length} полей'}'),
            for (final e in good) Text('• ${e.$1}: ${_trim(e.$2, 3)} ${e.$3}'),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.event),
              title: Text(dmy(date)),
              onTap: () async {
                final d = await showDatePicker(context: ctx, initialDate: date, firstDate: DateTime(2000), lastDate: DateTime(2100));
                if (d != null) setD(() => date = d);
              },
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Записать')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final d = await AgroStore.load();
    final fieldsHa = fields.fold<double>(0, (a, f) => a + haOf(f));
    final k = fieldsHa > 0 ? (_area / fieldsHa).clamp(0.0, 1.0).toDouble() : 1.0; // доля поля, если площадь уменьшена
    var n = 0;
    for (final f in fields) {
      for (final e in good) {
        d.works.add(WorkEntry(
          id: FieldStore.newId(),
          fieldId: f.id,
          lineage: f.lineage,
          season: f.season,
          date: date,
          kind: kind,
          operation: operation,
          product: e.$1.trim(),
          rate: e.$2,
          rateUnit: e.$3,
          areaHa: double.parse((haOf(f) * k).toStringAsFixed(2)),
          note: 'Из калькулятора',
        ));
        n++;
      }
    }
    await AgroStore.save(d);
    if (mounted) toast(context, 'В журнал добавлено записей: $n');
  }

  Widget _seeds() {
    final a = Agro.of(context);
    final norm = parseNum(_norm.text) ?? 0, m = parseNum(_m1000.text) ?? 0;
    final pg = (parseNum(_germ.text) ?? 0) * (parseNum(_purity.text) ?? 0) / 100;
    final kgHa = pg > 0 ? norm * m * 100 / pg : double.nan;
    final unit = _seedDefaults[_crop]?.$3 ?? 0;
    final area = _area;
    final totalKg = kgHa * area;
    final bag = parseNum(_seedBag.text) ?? 0, seeder = parseNum(_seeder.text) ?? 0, price = parseNum(_seedPrice.text) ?? 0;
    return ListView(padding: const EdgeInsets.all(12), children: [
      _areaPicker(),
      AgroBox(
        title: 'Семена',
        icon: Icons.spa,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          DropdownButtonFormField<String>(
            // ignore: deprecated_member_use
            value: _crop,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Культура', isDense: true),
            items: [for (final c in _seedDefaults.keys) DropdownMenuItem(value: c, child: Text(c))],
            onChanged: (v) {
              if (v != null) _setCrop(v);
            },
          ),
          _num(_norm, 'Норма высева', suffix: 'млн всх. зёрен/га'),
          _num(_m1000, 'Масса 1000 зёрен', suffix: 'г'),
          Row(children: [
            Expanded(child: _num(_germ, 'Всхожесть', suffix: '%')),
            const SizedBox(width: 10),
            Expanded(child: _num(_purity, 'Чистота', suffix: '%')),
          ]),
          Row(children: [
            Expanded(child: _num(_seedBag, unit > 0 ? 'Мешок, кг (необяз.)' : 'Мешок / биг-бэг', suffix: 'кг')),
            const SizedBox(width: 10),
            Expanded(child: _num(_seeder, 'Бункер сеялки', suffix: 'кг')),
          ]),
          _num(_seedPrice, 'Цена семян (необяз.)', suffix: '$_cur/кг'),
        ]),
      ),
      AgroBox(
        title: 'Результат',
        icon: Icons.calculate,
        child: Column(children: [
          InfoRow('Посевная годность', '${_n(pg)} %'),
          InfoRow('Норма высева', '${_n(kgHa)} кг/га'),
          InfoRow('Всего на ${_n(area, 2)} га', totalKg >= 1000 ? '${_n(totalKg / 1000, 2)} т' : '${_n(totalKg, 0)} кг'),
          InfoRow('Всхожих зёрен на м²', _n(norm * 100, 0)),
          if (unit > 0)
            InfoRow('Посевных единиц (по $unit шт)', '${_n(norm * 1e6 / unit, 2)}/га · ${_n((norm * 1e6 / unit * area).ceilToDouble(), 0)} всего'),
          if (bag > 0 && totalKg.isFinite) InfoRow('Мешков по ${_trim(bag)} кг', _n((totalKg / bag).ceilToDouble(), 0)),
          if (seeder > 0 && kgHa > 0) InfoRow('Одна заправка сеялки', '${_n(seeder / kgHa, 2)} га · заправок ${_n((totalKg / seeder).ceilToDouble(), 0)}'),
          if (price > 0 && totalKg.isFinite) InfoRow('Стоимость семян', '${money(totalKg * price, _cur)} · ${money(kgHa * price, _cur)}/га'),
        ]),
      ),
      OutlinedButton.icon(
        onPressed: () => _toJournal(WorkKind.sowing, 'Посев', [('Семена $_crop', kgHa.isFinite ? double.parse(kgHa.toStringAsFixed(1)) : 0.0, 'кг/га')]),
        icon: const Icon(Icons.menu_book),
        label: const Text('Записать посев в журнал'),
      ),
      const SizedBox(height: 8),
      Text('кг/га = млн зёрен × масса 1000 зёрен × 100 / посевная годность. '
          'Посевная годность = всхожесть × чистота / 100.', style: TextStyle(color: a.muted, fontSize: 12)),
    ]);
  }

  (double, double, double, double, double) get _fertComp {
    if (_fert == _customFert) {
      final v = _cust.map((c) => parseNum(c.text) ?? 0).toList();
      return (v[0], v[1], v[2], v[3], 0);
    }
    return _ferts[_fert]!;
  }

  Widget _fertTab() {
    final f = _fertComp;
    final comp = [f.$1, f.$2, f.$3, f.$4];
    final pct = comp[_nutr];
    final target = parseNum(_target.text) ?? 0;
    final kgHa = pct > 0 ? target / pct * 100 : double.nan;
    final area = _area;
    final totalKg = kgHa * area;
    final spreader = parseNum(_spreader.text) ?? 0, price = parseNum(_fertPrice.text) ?? 0;
    const names = ['N (азот)', 'P₂O₅ (фосфор)', 'K₂O (калий)', 'S (сера)'];
    const short = ['N', 'P₂O₅', 'K₂O', 'S'];
    return ListView(padding: const EdgeInsets.all(12), children: [
      _areaPicker(),
      AgroBox(
        title: 'Удобрение',
        icon: Icons.science,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          DropdownButtonFormField<String>(
            // ignore: deprecated_member_use
            value: _fert,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Удобрение', isDense: true),
            items: [
              for (final k in _ferts.keys)
                DropdownMenuItem(
                  value: k,
                  child: Text(
                      '$k  ·  ${[for (var i = 0; i < 4; i++) if ([_ferts[k]!.$1, _ferts[k]!.$2, _ferts[k]!.$3, _ferts[k]!.$4][i] > 0) '${short[i]} ${_trim([_ferts[k]!.$1, _ferts[k]!.$2, _ferts[k]!.$3, _ferts[k]!.$4][i], 1)}%'].join(' ')}',
                      overflow: TextOverflow.ellipsis),
                ),
              const DropdownMenuItem(value: _customFert, child: Text(_customFert)),
            ],
            onChanged: (v) => setState(() {
              _fert = v ?? _fert;
              final p = _d?.prices[_fert];
              if (p != null) _fertPrice.text = _trim(p);
            }),
          ),
          if (_fert == _customFert)
            Row(children: [
              for (var i = 0; i < 4; i++) ...[
                Expanded(child: _num(_cust[i], short[i], suffix: '%')),
                if (i < 3) const SizedBox(width: 6),
              ],
            ]),
          const SizedBox(height: 8),
          Text('Считать дозу по элементу:', style: TextStyle(color: Agro.of(context).muted, fontSize: 12)),
          Wrap(spacing: 6, children: [
            for (var i = 0; i < 4; i++)
              ChoiceChip(label: Text(names[i]), selected: _nutr == i, onSelected: (_) => setState(() => _nutr = i)),
          ]),
          _num(_target, 'Нужно внести действующего вещества', suffix: 'кг д.в./га'),
          Row(children: [
            Expanded(child: _num(_spreader, 'Бункер разбрасывателя', suffix: 'кг')),
            const SizedBox(width: 10),
            Expanded(child: _num(_fertPrice, 'Цена (необяз.)', suffix: '$_cur/кг')),
          ]),
        ]),
      ),
      AgroBox(
        title: 'Результат',
        icon: Icons.calculate,
        child: pct <= 0
            ? Text('В «$_fert» нет ${names[_nutr]}')
            : Column(children: [
                InfoRow('Доза удобрения', '${_n(kgHa)} кг/га${f.$5 > 0 ? ' = ${_n(kgHa / f.$5)} л/га' : ''}'),
                InfoRow('На ${_n(area, 2)} га',
                    '${totalKg >= 1000 ? '${_n(totalKg / 1000, 2)} т' : '${_n(totalKg, 0)} кг'}${f.$5 > 0 ? ' = ${_n(totalKg / f.$5 / 1000, 2)} м³' : ''}'),
                if (spreader > 0) InfoRow('Загрузок разбрасывателя', '${_n((totalKg / spreader).ceilToDouble(), 0)} · ${_n(spreader / kgHa, 2)} га на загрузку'),
                if (price > 0) InfoRow('Стоимость', '${money(totalKg * price, _cur)} · ${money(kgHa * price, _cur)}/га'),
                const Divider(),
                for (var i = 0; i < 4; i++)
                  if (comp[i] > 0) InfoRow('Внесётся ${names[i]}', '${_n(kgHa * comp[i] / 100)} кг/га'),
              ]),
      ),
      OutlinedButton.icon(
        onPressed: pct <= 0
            ? null
            : () => _toJournal(WorkKind.fertilizer, 'Внесение удобрений',
                [(_fert == _customFert ? 'Удобрение' : _fert, double.parse(kgHa.toStringAsFixed(1)), 'кг/га')]),
        icon: const Icon(Icons.menu_book),
        label: const Text('Записать внесение в журнал'),
      ),
    ]);
  }

  Widget _tankTab() {
    final water = parseNum(_water.text) ?? 0, tank = parseNum(_tank.text) ?? 0;
    final area = _area;
    final haPerTank = water > 0 ? tank / water : double.nan;
    final total = water * area;
    final full = (tank > 0 && total.isFinite) ? (total / tank).floor() : 0;
    final rest = tank > 0 ? total - full * tank : 0.0;
    final a = Agro.of(context);
    var cost = 0.0;
    for (final m in _mix) {
      final r = parseNum(m.rate.text) ?? 0, p = parseNum(m.price.text) ?? 0;
      cost += r * _unitK(m.unit) * p * area;
    }
    return ListView(padding: const EdgeInsets.all(12), children: [
      _areaPicker(),
      AgroBox(
        title: 'Опрыскиватель',
        icon: Icons.water_drop,
        child: Row(children: [
          Expanded(child: _num(_water, 'Расход раствора', suffix: 'л/га')),
          const SizedBox(width: 10),
          Expanded(child: _num(_tank, 'Объём бака', suffix: 'л')),
        ]),
      ),
      AgroBox(
        title: 'Препараты (гербициды, фунгициды, инсектициды, ПАВ)',
        icon: Icons.science_outlined,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (var i = 0; i < _mix.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(children: [
                Row(children: [
                  Expanded(
                    child: Autocomplete<String>(
                      key: ValueKey(_mix[i]),
                      initialValue: TextEditingValue(text: _mix[i].name.text),
                      optionsBuilder: (v) {
                        final q = v.text.trim().toLowerCase();
                        if (q.isEmpty) return _products.take(20);
                        return _products.where((p) => p.toLowerCase().contains(q)).take(20);
                      },
                      onSelected: (v) => setState(() {
                        _mix[i].name.text = v;
                        final p = _d?.prices[v];
                        if (p != null) _mix[i].price.text = _trim(p);
                      }),
                      fieldViewBuilder: (ctx, c, focus, onSubmit) => TextField(
                        controller: c,
                        focusNode: focus,
                        decoration: InputDecoration(labelText: 'Препарат ${i + 1}', isDense: true),
                        onChanged: (v) => setState(() => _mix[i].name.text = v),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Убрать',
                    onPressed: _mix.length == 1 ? null : () => setState(() => _mix.removeAt(i).dispose()),
                    icon: const Icon(Icons.close),
                  ),
                ]),
                Row(children: [
                  Expanded(flex: 3, child: _num(_mix[i].rate, 'Норма')),
                  const SizedBox(width: 6),
                  DropdownButton<String>(
                    value: _mix[i].unit,
                    items: [for (final u in ['л/га', 'мл/га', 'кг/га', 'г/га']) DropdownMenuItem(value: u, child: Text(u))],
                    onChanged: (u) => setState(() => _mix[i].unit = u ?? _mix[i].unit),
                  ),
                  const SizedBox(width: 6),
                  Expanded(flex: 3, child: _num(_mix[i].price, 'Цена', suffix: '$_cur/${_baseUnit(_mix[i].unit)}')),
                ]),
              ]),
            ),
          TextButton.icon(onPressed: () => setState(_addProduct), icon: const Icon(Icons.add), label: const Text('Добавить препарат')),
        ]),
      ),
      AgroBox(
        title: 'Результат',
        icon: Icons.calculate,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          InfoRow('Раствора всего', '${_n(total, 0)} л'),
          InfoRow('Один бак обрабатывает', '${_n(haPerTank, 2)} га'),
          InfoRow('Полных баков', '$full${rest > 0.5 ? ' + неполный ${_n(rest, 0)} л' : ''}'),
          if (cost > 0) InfoRow('Стоимость препаратов', '${money(cost, _cur)} · ${money(area > 0 ? cost / area : 0, _cur)}/га'),
          const Divider(),
          for (final m in _mix)
            if (m.name.text.trim().isNotEmpty && (parseNum(m.rate.text) ?? 0) > 0) ...[
              Text(m.name.text.trim(), style: const TextStyle(fontWeight: FontWeight.w700)),
              InfoRow('  на полный бак', _amount((parseNum(m.rate.text) ?? 0) * haPerTank, m.unit)),
              if (rest > 0.5) InfoRow('  на неполный бак', _amount((parseNum(m.rate.text) ?? 0) * rest / (water == 0 ? 1 : water), m.unit)),
              InfoRow('  всего на площадь', _amount((parseNum(m.rate.text) ?? 0) * area, m.unit)),
            ],
        ]),
      ),
      OutlinedButton.icon(
        onPressed: () => _toJournal(WorkKind.spraying, 'Опрыскивание',
            [for (final m in _mix) (m.name.text, parseNum(m.rate.text) ?? 0.0, m.unit)]),
        icon: const Icon(Icons.menu_book),
        label: const Text('Записать обработку в журнал'),
      ),
      const SizedBox(height: 8),
      Text(
        'Порядок смешивания: бак наполовину водой, мешалка включена → водорастворимые пакеты → гранулы и порошки (ВДГ, СП) '
        '→ суспензии (СК, КС) → эмульсии (КЭ, МЭ) → растворы (ВР) → прилипатели и ПАВ → доливка водой. '
        'Совместимость незнакомых препаратов проверьте в банке.',
        style: TextStyle(color: a.muted, fontSize: 12),
      ),
    ]);
  }

  static String _baseUnit(String u) => u.startsWith('кг') || u.startsWith('г') ? 'кг' : 'л';
  // перевод нормы в базовую единицу цены (л или кг)
  static double _unitK(String u) => (u.startsWith('мл') || u.startsWith('г/')) ? 0.001 : 1.0;

  /// Количество с переходом в крупные единицы: 2500 мл → 2,5 л.
  String _amount(double v, String unit) {
    final u = unit.split('/').first;
    if (!v.isFinite) return '— $u';
    if ((u == 'мл' || u == 'г') && v >= 1000) return '${_n(v / 1000, 2)} ${u == 'мл' ? 'л' : 'кг'}';
    return '${_n(v, 2)} $u';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Калькулятор'),
        bottom: TabBar(controller: _tabs, tabs: const [Tab(text: 'Семена'), Tab(text: 'Удобрения'), Tab(text: 'СЗР · бак')]),
      ),
      body: TabBarView(controller: _tabs, children: [_seeds(), _fertTab(), _tankTab()]),
    );
  }
}

/// Препарат баковой смеси.
class _Prod {
  final name = TextEditingController();
  final rate = TextEditingController(text: '1');
  final price = TextEditingController();
  String unit = 'л/га';
  void dispose() {
    name.dispose();
    rate.dispose();
    price.dispose();
  }
}
