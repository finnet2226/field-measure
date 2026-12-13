import 'package:flutter/material.dart';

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
  final _manualHa = TextEditingController();

  // семена
  String _crop = 'Пшеница яровая';
  final _norm = TextEditingController(text: '4.5');
  final _m1000 = TextEditingController(text: '38');
  final _germ = TextEditingController(text: '95');
  final _purity = TextEditingController(text: '98');
  // удобрения
  String _fert = 'Карбамид (мочевина)';
  int _nutr = 0; // 0 N, 1 P, 2 K, 3 S
  final _target = TextEditingController(text: '40');
  // баковая смесь
  final _water = TextEditingController(text: '150');
  final _tank = TextEditingController(text: '3000');
  final _mix = <(TextEditingController, TextEditingController, String)>[];

  @override
  void initState() {
    super.initState();
    seasonFields(widget.settings.currentSeason).then((f) {
      if (mounted) setState(() => _all = f);
    });
    _addProduct();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  void _addProduct() => _mix.add((TextEditingController(), TextEditingController(text: '1'), 'л/га'));

  double get _area {
    final m = parseNum(_manualHa.text);
    if (_sel.isEmpty && m != null) return m;
    return _all.where((f) => _sel.contains(f.id)).fold<double>(0, (a, f) => a + haOf(f));
  }

  String _n(double v, [int d = 1]) => v.isFinite ? v.toStringAsFixed(d) : '—';

  Widget _areaPicker() {
    final a = Agro.of(context);
    return AgroBox(
      title: 'Площадь: ${_n(_area, 2)} га',
      icon: Icons.grass,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 6, runSpacing: 4, children: [
          for (final f in _all)
            FilterChip(
              label: Text('${f.name} ${haOf(f).toStringAsFixed(0)}'),
              selected: _sel.contains(f.id),
              onSelected: (v) => setState(() => v ? _sel.add(f.id) : _sel.remove(f.id)),
            ),
        ]),
        if (_sel.isEmpty)
          TextField(
            controller: _manualHa,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'или площадь вручную, га'),
            onChanged: (_) => setState(() {}),
          ),
        if (_all.isEmpty) Text('Полей в текущем сезоне нет — укажите площадь вручную', style: TextStyle(color: a.muted)),
      ]),
    );
  }

  Widget _num(TextEditingController c, String label, {String? suffix}) => TextField(
        controller: c,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(labelText: label, suffixText: suffix),
        onChanged: (_) => setState(() {}),
      );

  Widget _seeds() {
    final norm = parseNum(_norm.text) ?? 0, m = parseNum(_m1000.text) ?? 0;
    final pg = (parseNum(_germ.text) ?? 0) * (parseNum(_purity.text) ?? 0) / 100;
    final kgHa = pg > 0 ? norm * m * 100 / pg : double.nan;
    final unit = _seedDefaults[_crop]?.$3 ?? 0;
    final area = _area;
    return ListView(padding: const EdgeInsets.all(12), children: [
      _areaPicker(),
      DropdownButtonFormField<String>(
        // ignore: deprecated_member_use
        value: _crop,
        decoration: const InputDecoration(labelText: 'Культура'),
        items: [for (final c in _seedDefaults.keys) DropdownMenuItem(value: c, child: Text(c))],
        onChanged: (v) {
          if (v == null) return;
          final d = _seedDefaults[v]!;
          setState(() {
            _crop = v;
            _norm.text = '${d.$1}';
            _m1000.text = d.$2.toStringAsFixed(0);
          });
        },
      ),
      _num(_norm, 'Норма высева, млн всхожих зёрен на га', suffix: 'млн/га'),
      _num(_m1000, 'Масса 1000 зёрен', suffix: 'г'),
      Row(children: [
        Expanded(child: _num(_germ, 'Всхожесть', suffix: '%')),
        const SizedBox(width: 10),
        Expanded(child: _num(_purity, 'Чистота', suffix: '%')),
      ]),
      const SizedBox(height: 10),
      AgroBox(
        title: 'Результат',
        icon: Icons.calculate,
        child: Column(children: [
          InfoRow('Посевная годность', '${_n(pg)}%'),
          InfoRow('Норма высева', '${_n(kgHa)} кг/га'),
          InfoRow('Семян на ${_n(area, 2)} га', '${_n(kgHa * area / 1000, 2)} т'),
          InfoRow('Всхожих зёрен на м²', _n(norm * 100, 0)),
          if (unit > 0) InfoRow('Посевных единиц (по $unit шт)', '${_n(norm * 1e6 / unit, 2)} /га · ${_n(norm * 1e6 / unit * area, 0)} всего'),
        ]),
      ),
      Text('Формула: кг/га = млн зёрен × масса 1000 зёрен × 100 / посевная годность. '
          'Посевная годность = всхожесть × чистота / 100.', style: TextStyle(color: Agro.of(context).muted, fontSize: 12)),
    ]);
  }

  Widget _fertTab() {
    final f = _ferts[_fert]!;
    final pct = [f.$1, f.$2, f.$3, f.$4][_nutr];
    final target = parseNum(_target.text) ?? 0;
    final kgHa = pct > 0 ? target / pct * 100 : double.nan;
    final area = _area;
    const names = ['N (азот)', 'P₂O₅ (фосфор)', 'K₂O (калий)', 'S (сера)'];
    return ListView(padding: const EdgeInsets.all(12), children: [
      _areaPicker(),
      DropdownButtonFormField<String>(
        // ignore: deprecated_member_use
        value: _fert,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Удобрение'),
        items: [for (final k in _ferts.keys) DropdownMenuItem(value: k, child: Text(k))],
        onChanged: (v) => setState(() => _fert = v ?? _fert),
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 6, children: [
        for (var i = 0; i < 4; i++)
          ChoiceChip(label: Text(names[i]), selected: _nutr == i, onSelected: (_) => setState(() => _nutr = i)),
      ]),
      _num(_target, 'Нужно внести действующего вещества', suffix: 'кг д.в./га'),
      const SizedBox(height: 10),
      AgroBox(
        title: 'Результат',
        icon: Icons.science,
        child: pct <= 0
            ? Text('В «$_fert» нет ${names[_nutr]}')
            : Column(children: [
                InfoRow('Доза удобрения', '${_n(kgHa)} кг/га${f.$5 > 0 ? ' = ${_n(kgHa / f.$5)} л/га' : ''}'),
                InfoRow('На ${_n(area, 2)} га', '${_n(kgHa * area / 1000, 2)} т${f.$5 > 0 ? ' = ${_n(kgHa * area / f.$5 / 1000, 2)} м³' : ''}'),
                const Divider(),
                for (var i = 0; i < 4; i++)
                  if ([f.$1, f.$2, f.$3, f.$4][i] > 0)
                    InfoRow('Попутно ${names[i]}', '${_n(kgHa * [f.$1, f.$2, f.$3, f.$4][i] / 100)} кг/га'),
              ]),
      ),
    ]);
  }

  Widget _tankTab() {
    final water = parseNum(_water.text) ?? 0, tank = parseNum(_tank.text) ?? 0;
    final area = _area;
    final haPerTank = water > 0 ? tank / water : double.nan;
    final total = water * area;
    final full = tank > 0 ? (total / tank).floor() : 0;
    final rest = tank > 0 ? total - full * tank : 0.0;
    final a = Agro.of(context);
    return ListView(padding: const EdgeInsets.all(12), children: [
      _areaPicker(),
      Row(children: [
        Expanded(child: _num(_water, 'Расход рабочего раствора', suffix: 'л/га')),
        const SizedBox(width: 10),
        Expanded(child: _num(_tank, 'Объём бака', suffix: 'л')),
      ]),
      const SizedBox(height: 8),
      Text('Препараты', style: TextStyle(color: a.muted, fontWeight: FontWeight.w600)),
      for (var i = 0; i < _mix.length; i++)
        Row(children: [
          Expanded(
            flex: 3,
            child: TextField(controller: _mix[i].$1, decoration: InputDecoration(labelText: 'Препарат ${i + 1}')),
          ),
          const SizedBox(width: 6),
          Expanded(flex: 2, child: _num(_mix[i].$2, 'Норма')),
          DropdownButton<String>(
            value: _mix[i].$3,
            items: [for (final u in ['л/га', 'кг/га', 'г/га', 'мл/га']) DropdownMenuItem(value: u, child: Text(u))],
            onChanged: (u) => setState(() => _mix[i] = (_mix[i].$1, _mix[i].$2, u ?? _mix[i].$3)),
          ),
          IconButton(onPressed: () => setState(() => _mix.removeAt(i)), icon: const Icon(Icons.close)),
        ]),
      TextButton.icon(onPressed: () => setState(_addProduct), icon: const Icon(Icons.add), label: const Text('Добавить препарат')),
      AgroBox(
        title: 'Результат',
        icon: Icons.water_drop,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          InfoRow('Раствора всего', '${_n(total, 0)} л'),
          InfoRow('Один бак обрабатывает', '${_n(haPerTank, 2)} га'),
          InfoRow('Полных баков', '$full${rest > 0.5 ? ' + неполный ${_n(rest, 0)} л' : ''}'),
          const Divider(),
          for (final m in _mix)
            if (m.$1.text.trim().isNotEmpty && (parseNum(m.$2.text) ?? 0) > 0) ...[
              Text(m.$1.text.trim(), style: const TextStyle(fontWeight: FontWeight.w700)),
              InfoRow('  на полный бак', '${_n((parseNum(m.$2.text) ?? 0) * haPerTank, 2)} ${m.$3.split('/').first}'),
              if (rest > 0.5)
                InfoRow('  на неполный бак', '${_n((parseNum(m.$2.text) ?? 0) * rest / (water == 0 ? 1 : water), 2)} ${m.$3.split('/').first}'),
              InfoRow('  всего на площадь', '${_n((parseNum(m.$2.text) ?? 0) * area, 2)} ${m.$3.split('/').first}'),
            ],
        ]),
      ),
      Text(
        'Порядок смешивания: бак наполовину водой, мешалка включена → водорастворимые пакеты → гранулы и порошки (ВДГ, СП) '
        '→ суспензии (СК, КС) → эмульсии (КЭ, МЭ) → растворы (ВР) → прилипатели и ПАВ → доливка водой. '
        'Совместимость незнакомых препаратов проверьте в банке.',
        style: TextStyle(color: a.muted, fontSize: 12),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Калькулятор'),
        bottom: TabBar(controller: _tabs, tabs: const [Tab(text: 'Семена'), Tab(text: 'Удобрения'), Tab(text: 'Бак')]),
      ),
      body: TabBarView(controller: _tabs, children: [_seeds(), _fertTab(), _tankTab()]),
    );
  }
}
