import 'dart:io';
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../agro/agro_store.dart';
import '../data/storage.dart';
import '../data/xlsx.dart';
import '../fort/fort_client.dart';
import '../fort/fort_service.dart';
import '../fort/time_report.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'agro/agro_common.dart';

Future<DayTime> _dayAsync(DateTime day, List<FortPoint> pts, List<FieldRecord> f) =>
    Isolate.run(() => computeDayTime(day, pts, f));

/// Учёт времени техники и табель механизаторов по трекам Fort Monitor.
class FortTimeScreen extends StatefulWidget {
  final AppSettings settings;
  const FortTimeScreen({super.key, required this.settings});

  @override
  State<FortTimeScreen> createState() => _FortTimeScreenState();
}

class _FortTimeScreenState extends State<FortTimeScreen> with SafeSetState {
  late DateTimeRange _range = () {
    final n = DateTime.now();
    final d = DateTime(n.year, n.month, n.day);
    return DateTimeRange(start: d, end: d);
  }();
  final _res = <String, List<DayTime>>{}; // id техники → дни
  bool _busy = false;
  String _status = '';
  Map<String, String> _ops = {};

  AppSettings get s => widget.settings;

  @override
  void initState() {
    super.initState();
    AgroStore.load().then((d) {
      if (mounted) setState(() => _ops = Map.of(d.operators));
    });
    _run();
  }

  Future<void> _run() async {
    setState(() {
      _busy = true;
      _res.clear();
    });
    final fields = await seasonFields(s.currentSeason);
    final days = <DateTime>[
      for (var d = _range.start; !d.isAfter(_range.end); d = DateTime(d.year, d.month, d.day + 1)) d
    ];
    for (final v in s.fortVehicles) {
      final list = <DayTime>[];
      for (final day in days) {
        if (!mounted) return;
        setState(() => _status = '${v.name}: ${dmy(day)}');
        try {
          var to = DateTime(day.year, day.month, day.day, 23, 59, 59);
          if (to.isAfter(DateTime.now())) to = DateTime.now();
          if (day.isAfter(DateTime.now())) continue;
          final t = await FortService.instance.loadTrack(v, day, to);
          list.add(await _dayAsync(day, t.points, fields));
        } catch (e) {
          if (mounted) setState(() => _status = '${v.name}: $e');
        }
      }
      if (mounted) setState(() => _res[v.id] = list);
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _status = '';
      });
    }
  }

  Future<void> _setOperator(FortVehicle v) async {
    final c = TextEditingController(text: _ops[v.id] ?? '');
    final t = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Механизатор: ${v.name}'),
        content: TextField(controller: c, autofocus: true, decoration: const InputDecoration(labelText: 'Ф. И. О.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('OK')),
        ],
      ),
    );
    if (t == null) return;
    final d = await AgroStore.load();
    if (t.isEmpty) {
      d.operators.remove(v.id);
    } else {
      d.operators[v.id] = t;
    }
    await AgroStore.save(d);
    setState(() => _ops = Map.of(d.operators));
  }

  Future<void> _export() async {
    String hm(DateTime? t) => t == null ? '' : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    double h2(Duration d) => double.parse(hours(d).toStringAsFixed(2));
    final rows = <List<Object?>>[];
    final fieldRows = <List<Object?>>[];
    for (final v in s.fortVehicles) {
      for (final d in _res[v.id] ?? <DayTime>[]) {
        rows.add([
          dmy(d.day), v.name, _ops[v.id] ?? '', hm(d.start), hm(d.end), h2(d.shift), h2(d.work), h2(d.transfer),
          h2(d.stopField), h2(d.idle), h2(d.noData), double.parse((d.distanceM / 1000).toStringAsFixed(1)),
        ]);
        for (final e in d.byField.entries) {
          fieldRows.add([dmy(d.day), v.name, _ops[v.id] ?? '', e.key, h2(e.value)]);
        }
      }
    }
    final bytes = buildXlsx([
      (
        'Табель',
        ['Дата', 'Техника', 'Механизатор', 'Начало', 'Конец', 'Смена, ч', 'Работа на полях, ч', 'Переезды, ч',
          'Стоянки на поле, ч', 'Простои вне полей, ч', 'Нет связи, ч', 'Пробег, км'],
        rows,
        [11, 18, 22, 8, 8, 9, 12, 11, 12, 13, 10, 10],
      ),
      ('По полям', ['Дата', 'Техника', 'Механизатор', 'Поле', 'Работа, ч'], fieldRows, [11, 18, 22, 26, 10]),
    ]);
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/Tabel_${dmy(_range.start)}_${dmy(_range.end)}.xlsx');
    await f.writeAsBytes(bytes);
    await Share.shareXFiles([XFile(f.path, mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')]);
  }

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Время техники'),
        actions: [
          IconButton(
            tooltip: 'Табель в Excel',
            onPressed: _busy || _res.isEmpty ? null : _export,
            icon: const Icon(Icons.table_view),
          ),
        ],
      ),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(12), children: [
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      final n = DateTime.now();
                      final r = await showDateRangePicker(
                        context: context,
                        firstDate: n.subtract(const Duration(days: 365)),
                        lastDate: n,
                        initialDateRange: _range,
                        helpText: 'Период (до 31 дня)',
                      );
                      if (r == null) return;
                      _range = r.duration.inDays > 30
                          ? DateTimeRange(start: r.end.subtract(const Duration(days: 30)), end: r.end)
                          : r;
                      _run();
                    },
              icon: const Icon(Icons.date_range),
              label: Text(_range.start == _range.end ? dmy(_range.start) : '${dmy(_range.start)} — ${dmy(_range.end)}'),
            ),
            for (final (t, dd) in [('Сегодня', 0), ('Вчера', 1), ('7 дней', 6)])
              ActionChip(
                label: Text(t),
                onPressed: _busy
                    ? null
                    : () {
                        final n = DateTime.now();
                        final today = DateTime(n.year, n.month, n.day);
                        _range = dd == 1
                            ? DateTimeRange(start: today.subtract(const Duration(days: 1)), end: today.subtract(const Duration(days: 1)))
                            : DateTimeRange(start: today.subtract(Duration(days: dd)), end: today);
                        _run();
                      },
              ),
          ]),
          if (_busy) ...[const SizedBox(height: 8), const LinearProgressIndicator(), Text(_status)],
          const SizedBox(height: 8),
          if (s.fortVehicles.isEmpty) const AgroBox(child: Text('Не выбрана техника: Настройки → Fort Monitor.')),
          for (final v in s.fortVehicles)
            if (_res[v.id] != null) _vehicle(v, _res[v.id]!, a),
          Text(
            'Работа — движение по полям текущего сезона; переезды — движение вне полей; стоянки и простои — скорость '
            'ниже 2 км/ч. Нажмите на технику, чтобы указать механизатора для табеля.',
            style: TextStyle(color: a.muted, fontSize: 12),
          ),
        ]),
      ),
    );
  }

  Widget _vehicle(FortVehicle v, List<DayTime> days, Agro a) {
    Duration sum(Duration Function(DayTime) f) => days.fold(Duration.zero, (x, d) => x + f(d));
    final work = sum((d) => d.work), tr = sum((d) => d.transfer), sf = sum((d) => d.stopField), idle = sum((d) => d.idle);
    final total = work + tr + sf + idle;
    final km = days.fold<double>(0, (x, d) => x + d.distanceM) / 1000;
    final byField = <String, Duration>{};
    for (final d in days) {
      for (final e in d.byField.entries) {
        byField[e.key] = (byField[e.key] ?? Duration.zero) + e.value;
      }
    }
    Widget bar() {
      if (total == Duration.zero) return const SizedBox.shrink();
      Widget seg(Duration d, Color c) =>
          d == Duration.zero ? const SizedBox.shrink() : Expanded(flex: d.inMinutes + 1, child: Container(height: 12, color: c));
      return ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Row(children: [
          seg(work, Colors.green),
          seg(tr, Colors.blue),
          seg(sf, SemColors.warn),
          seg(idle, Colors.red),
        ]),
      );
    }

    return AgroBox(
      title: '${v.name}${_ops[v.id] == null ? '' : ' · ${_ops[v.id]}'}',
      icon: Icons.local_shipping,
      topColor: Color(v.color),
      onTap: () => _setOperator(v),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        bar(),
        const SizedBox(height: 6),
        Wrap(spacing: 12, runSpacing: 2, children: [
          _leg(Colors.green, 'работа ${fmtDur(work)}'),
          _leg(Colors.blue, 'переезды ${fmtDur(tr)}'),
          _leg(SemColors.warn, 'стоянки на поле ${fmtDur(sf)}'),
          _leg(Colors.red, 'простои ${fmtDur(idle)}'),
        ]),
        InfoRow('Пробег', '${km.toStringAsFixed(1)} км'),
        if (total > Duration.zero)
          InfoRow('Доля полезной работы', '${(work.inMinutes / total.inMinutes * 100).toStringAsFixed(0)}%'),
        if (byField.isNotEmpty) ...[
          const Divider(),
          for (final e in byField.entries.toList()..sort((x, y) => y.value.compareTo(x.value)))
            InfoRow(e.key, fmtDur(e.value)),
        ],
        if (days.length > 1) ...[
          const Divider(),
          for (final d in days)
            InfoRow(
              dmy(d.day),
              d.start == null
                  ? 'не работала'
                  : '${_hm(d.start!)}–${_hm(d.end!)} · работа ${fmtDur(d.work)} · ${(d.distanceM / 1000).toStringAsFixed(0)} км',
            ),
        ] else if (days.isNotEmpty && days.first.start != null)
          InfoRow('Смена', '${_hm(days.first.start!)}–${_hm(days.first.end!)} (${fmtDur(days.first.shift)})'),
      ]),
    );
  }

  String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Widget _leg(Color c, String t) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 10, height: 10, color: c),
        const SizedBox(width: 4),
        Text(t, style: const TextStyle(fontSize: 12)),
      ]);
}
