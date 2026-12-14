import 'package:flutter/material.dart';

import '../../agro/agro_store.dart';
import '../../ui/theme.dart';
import 'agro_common.dart';

/// Журнал в виде календаря: месяц, точки в днях с работами, список работ выбранного дня.
class JournalCalendar extends StatefulWidget {
  final List<WorkEntry> works;
  final String Function(WorkEntry) fieldName;
  final void Function(WorkEntry) onOpen;
  const JournalCalendar({super.key, required this.works, required this.fieldName, required this.onOpen});

  @override
  State<JournalCalendar> createState() => _JournalCalendarState();
}

class _JournalCalendarState extends State<JournalCalendar> {
  late DateTime _month;
  DateTime? _day;

  static const _months = [
    'Январь', 'Февраль', 'Март', 'Апрель', 'Май', 'Июнь',
    'Июль', 'Август', 'Сентябрь', 'Октябрь', 'Ноябрь', 'Декабрь',
  ];
  static const _wd = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];

  static Color kindColor(WorkKind k) => switch (k) {
        WorkKind.tillage => const Color(0xFF8D6E63),
        WorkKind.sowing => const Color(0xFF43A047),
        WorkKind.fertilizer => const Color(0xFF1E88E5),
        WorkKind.spraying => const Color(0xFF8E24AA),
        WorkKind.harvest => const Color(0xFFF9A825),
        WorkKind.other => const Color(0xFF757575),
      };

  @override
  void initState() {
    super.initState();
    // открываем месяц последней работы (или текущий)
    final last = widget.works.isEmpty ? DateTime.now() : widget.works.map((w) => w.date).reduce((a, b) => a.isAfter(b) ? a : b);
    _month = DateTime(last.year, last.month);
  }

  static DateTime _d(DateTime t) => DateTime(t.year, t.month, t.day);

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    final byDay = <DateTime, List<WorkEntry>>{};
    for (final w in widget.works) {
      byDay.putIfAbsent(_d(w.date), () => []).add(w);
    }
    final first = DateTime(_month.year, _month.month, 1);
    final days = DateTime(_month.year, _month.month + 1, 0).day;
    final lead = first.weekday - 1; // понедельник — первый
    final cells = lead + days;
    final rows = (cells / 7).ceil();
    final today = _d(DateTime.now());
    final sel = _day;
    final dayWorks = sel == null ? const <WorkEntry>[] : (byDay[sel] ?? const <WorkEntry>[]);
    final monthCount = widget.works.where((w) => w.date.year == _month.year && w.date.month == _month.month).length;

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        IconButton(
          tooltip: 'Предыдущий месяц',
          icon: const Icon(Icons.chevron_left),
          onPressed: () => setState(() {
            _month = DateTime(_month.year, _month.month - 1);
            _day = null;
          }),
        ),
        Expanded(
          child: Text('${_months[_month.month - 1]} ${_month.year} · работ: $monthCount',
              textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
        ),
        IconButton(
          tooltip: 'Следующий месяц',
          icon: const Icon(Icons.chevron_right),
          onPressed: () => setState(() {
            _month = DateTime(_month.year, _month.month + 1);
            _day = null;
          }),
        ),
      ]),
      Row(children: [
        for (final w in _wd)
          Expanded(child: Text(w, textAlign: TextAlign.center, style: TextStyle(color: a.muted, fontSize: 12))),
      ]),
      const SizedBox(height: 4),
      for (var r = 0; r < rows; r++)
        Row(children: [
          for (var c = 0; c < 7; c++)
            Expanded(
              child: Builder(builder: (_) {
                final n = r * 7 + c - lead + 1;
                if (n < 1 || n > days) return const SizedBox(height: 48);
                final date = DateTime(_month.year, _month.month, n);
                final ws = byDay[date] ?? const <WorkEntry>[];
                final isSel = sel == date;
                return InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => setState(() => _day = isSel ? null : date),
                  child: Container(
                    height: 48,
                    margin: const EdgeInsets.all(1.5),
                    decoration: BoxDecoration(
                      color: isSel ? a.accent.withValues(alpha: .2) : (ws.isNotEmpty ? a.panel : null),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: date == today ? a.gold : (ws.isNotEmpty ? a.panelBorder : Colors.transparent), width: date == today ? 2 : 1),
                    ),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Text('$n', style: TextStyle(fontWeight: ws.isNotEmpty ? FontWeight.w800 : FontWeight.w400)),
                      if (ws.isNotEmpty)
                        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                          for (final k in ws.map((w) => w.kind).toSet().take(4))
                            Container(
                              width: 6,
                              height: 6,
                              margin: const EdgeInsets.symmetric(horizontal: 1),
                              decoration: BoxDecoration(color: kindColor(k), shape: BoxShape.circle),
                            ),
                        ]),
                    ]),
                  ),
                );
              }),
            ),
        ]),
      const SizedBox(height: 8),
      Wrap(spacing: 10, runSpacing: 4, children: [
        for (final k in WorkKind.values)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(color: kindColor(k), shape: BoxShape.circle)),
            const SizedBox(width: 4),
            Text(workKindNames[k]!, style: TextStyle(fontSize: 11, color: a.muted)),
          ]),
      ]),
      const SizedBox(height: 8),
      if (sel != null) ...[
        Text('${dmy(sel)}: ${dayWorks.isEmpty ? 'работ нет' : 'работ ${dayWorks.length}'}',
            style: const TextStyle(fontWeight: FontWeight.w700)),
        for (final w in dayWorks)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: CircleAvatar(radius: 6, backgroundColor: kindColor(w.kind)),
            title: Text(w.operation.isEmpty ? workKindNames[w.kind]! : w.operation),
            subtitle: Text([
              widget.fieldName(w),
              if (w.product.isNotEmpty) w.product,
              fmtHa(w.areaHa),
            ].join(' · ')),
            onTap: () => widget.onOpen(w),
          ),
      ] else
        Text('Нажмите на день, чтобы увидеть работы', style: TextStyle(color: a.muted)),
    ]);
  }
}
