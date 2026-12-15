import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';

import '../agro/agro_store.dart';
import '../data/storage.dart';
import '../data/units.dart';
import '../fort/field_work.dart';
import '../fort/fort_client.dart';
import '../fort/fort_service.dart';
import '../map/bool_layer.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'agro/agro_common.dart';

/// Обработка полей по трекам Fort Monitor: какая техника какое поле прошла,
/// процент покрытия, пропуски и перекрытия.
class FortFieldsScreen extends StatefulWidget {
  final AppSettings settings;
  final FortVehicle? vehicle; // только одна техника
  const FortFieldsScreen({super.key, required this.settings, this.vehicle});

  @override
  State<FortFieldsScreen> createState() => _FortFieldsScreenState();
}

class _VehicleWork {
  final FortVehicle v;
  final double width;
  final List<FieldWork> works;
  final List<FortPoint> track;
  _VehicleWork(this.v, this.width, this.works, this.track);
}

class _FortFieldsScreenState extends State<FortFieldsScreen> with SafeSetState {
  late DateTime _day = DateTime.now();
  bool _busy = false;
  String _status = '';
  final _res = <_VehicleWork>[];
  late final _width = TextEditingController(text: widget.settings.implementWidth.toStringAsFixed(1));
  List<FieldRecord> _fields = [];

  List<FortVehicle> get _vehicles => widget.vehicle != null ? [widget.vehicle!] : widget.settings.fortVehicles;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final w = parseNum(_width.text) ?? widget.settings.implementWidth;
    if (w <= 0) return;
    setState(() {
      _busy = true;
      _res.clear();
      _status = 'Загрузка полей…';
    });
    _fields = await seasonFields(widget.settings.currentSeason);
    final from = DateTime(_day.year, _day.month, _day.day);
    var to = from.add(const Duration(days: 1)).subtract(const Duration(seconds: 1));
    if (to.isAfter(DateTime.now())) to = DateTime.now();
    for (final v in _vehicles) {
      if (!mounted) return;
      setState(() => _status = '${v.name}: загрузка трека…');
      try {
        final t = await FortService.instance.loadTrack(v, from, to);
        if (!mounted) return;
        setState(() => _status = '${v.name}: расчёт по полям…');
        final works = await _computeAsync(t.points, _fields, w);
        if (!mounted) return;
        setState(() => _res.add(_VehicleWork(v, w, works, t.points)));
      } catch (e) {
        if (mounted) setState(() => _res.add(_VehicleWork(v, w, [], [])));
        if (mounted) toast(context, '${v.name}: $e');
      }
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _status = '';
      });
    }
  }

  Future<void> _toJournal(_VehicleWork vw, FieldWork fw) async {
    final kind = await showDialog<WorkKind>(
      context: context,
      builder: (ctx) => SimpleDialog(title: const Text('Вид работы'), children: [
        for (final k in WorkKind.values)
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, k), child: Text(workKindNames[k]!)),
      ]),
    );
    if (kind == null) return;
    final f = _fields.where((x) => x.id == fw.fieldId).firstOrNull;
    if (f == null) return;
    final d = await AgroStore.load();
    d.works.add(WorkEntry(
      id: AgroStore.newId(),
      fieldId: f.id,
      lineage: f.lineage,
      season: f.season,
      date: fw.from,
      kind: kind,
      machine: vw.v.name,
      areaHa: fw.coveredM2 / 10000,
      note: 'Fort Monitor: ${_hm(fw.from)}–${_hm(fw.to)}, ширина ${vw.width.toStringAsFixed(1)} м, '
          'покрытие ${fw.pct.toStringAsFixed(0)}%, перекрытия ${fmtHa(fw.overlapM2 / 10000)}',
      source: 'fort',
    ));
    await AgroStore.save(d);
    if (mounted) toast(context, 'Добавлено в журнал работ');
  }

  String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final a = Agro.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(widget.vehicle == null ? 'Обработка полей' : 'Поля: ${widget.vehicle!.name}')),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(12), children: [
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () async {
                        final d = await showDatePicker(
                          context: context,
                          initialDate: _day,
                          firstDate: DateTime.now().subtract(const Duration(days: 365)),
                          lastDate: DateTime.now(),
                        );
                        if (d != null) {
                          _day = d;
                          _run();
                        }
                      },
                icon: const Icon(Icons.event),
                label: Text(dmy(_day)),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 110,
              child: TextField(
                controller: _width,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Захват, м', isDense: true),
                onSubmitted: (_) => _run(),
              ),
            ),
            IconButton(onPressed: _busy ? null : _run, icon: const Icon(Icons.refresh)),
          ]),
          if (_busy) ...[const SizedBox(height: 8), const LinearProgressIndicator(), Text(_status)],
          const SizedBox(height: 8),
          if (_vehicles.isEmpty) const AgroBox(child: Text('Не выбрана техника: Настройки → Fort Monitor.')),
          for (final vw in _res)
            AgroBox(
              title: vw.v.name,
              icon: Icons.local_shipping,
              topColor: Color(vw.v.color),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (vw.track.isEmpty) const Text('Нет трека за день'),
                if (vw.track.isNotEmpty && vw.works.isEmpty) const Text('В этот день техника не работала на полях текущего сезона'),
                for (final fw in vw.works)
                  InkWell(
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => _WorkMap(
                          settings: s,
                          field: _fields.firstWhere((f) => f.id == fw.fieldId),
                          work: fw,
                          color: Color(vw.v.color),
                          onJournal: () => _toJournal(vw, fw),
                        ),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Row(children: [
                          Expanded(child: Text(fw.fieldName, style: const TextStyle(fontWeight: FontWeight.w700))),
                          Text('${fw.pct.toStringAsFixed(0)}%', style: const TextStyle(fontWeight: FontWeight.w800)),
                        ]),
                        const SizedBox(height: 3),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: fw.pct / 100,
                            minHeight: 8,
                            color: fw.pct >= 95 ? a.good : (fw.pct >= 60 ? SemColors.warn : a.bad),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${_hm(fw.from)}–${_hm(fw.to)} · обработано ${fmtArea(fw.coveredM2, s.areaUnit)} · '
                          'пропуски ${fmtHa(fw.skippedM2 / 10000)} · перекрытия ${fmtHa(fw.overlapM2 / 10000)} · '
                          'пробег ${fmtLength(fw.distanceM, s.lengthUnit)}',
                          style: TextStyle(color: a.muted, fontSize: 12),
                        ),
                      ]),
                    ),
                  ),
              ]),
            ),
          const SizedBox(height: 6),
          Text(
            'Учитываются только участки движения внутри полей текущего сезона. Перекрытия — повторные проходы '
            'по уже обработанному. Нажмите на поле — карта с пропусками (красным) и кнопка записи в журнал работ.',
            style: TextStyle(color: a.muted, fontSize: 12),
          ),
        ]),
      ),
    );
  }
}

class _WorkMap extends StatelessWidget {
  final AppSettings settings;
  final FieldRecord field;
  final FieldWork work;
  final Color color;
  final VoidCallback onJournal;
  const _WorkMap({required this.settings, required this.field, required this.work, required this.color, required this.onJournal});

  @override
  Widget build(BuildContext context) {
    final s = settings;
    final cov = Rings([for (final c in work.coverage) c.outer], [for (final c in work.coverage) ...c.holes]);
    return Scaffold(
      appBar: AppBar(title: Text(field.name)),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        MiniMap(
          settings: s,
          fit: field.allParts.expand((p) => p.outer).toList(),
          height: 380,
          layers: [
            PolygonLayer(polygons: [
              for (final c in work.coverage)
                Polygon(points: c.outer, holePointsList: c.holes.isEmpty ? null : c.holes, color: color.withValues(alpha: .35)),
            ]),
            // пропуски: поле минус обработанное
            DifferenceLayer(
              a: Rings([for (final p in field.allParts) p.outer], [for (final p in field.allParts) ...p.holes]),
              b: cov,
              color: Colors.red.withValues(alpha: .45),
            ),
            PolylineLayer(polylines: [
              for (final p in work.passes) Polyline(points: p, color: color, strokeWidth: 1.5),
            ]),
            fieldOutline(field),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 12, children: [
          _leg(color.withValues(alpha: .6), 'обработано'),
          _leg(Colors.red.withValues(alpha: .6), 'пропуски'),
        ]),
        AgroBox(
          child: Column(children: [
            InfoRow('Площадь поля', fmtArea(work.fieldM2, s.areaUnit)),
            InfoRow('Обработано', '${fmtArea(work.coveredM2, s.areaUnit)} (${work.pct.toStringAsFixed(1)}%)'),
            InfoRow('Пропуски', fmtArea(work.skippedM2, s.areaUnit)),
            InfoRow('Перекрытия', fmtArea(work.overlapM2, s.areaUnit)),
            InfoRow('Проходов', '${work.passes.length}'),
            InfoRow('Пробег по полю', fmtLength(work.distanceM, s.lengthUnit)),
          ]),
        ),
        FilledButton.icon(onPressed: onJournal, icon: const Icon(Icons.menu_book), label: const Text('Записать в журнал работ')),
        const SizedBox(height: 6),
        Text('Пропуски у края поля часто — это поворотная полоса, обработанная отдельным проходом или не обработанная.',
            style: TextStyle(color: Agro.of(context).muted, fontSize: 12)),
      ]),
    );
  }

  Widget _leg(Color c, String t) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 14, height: 14, color: c),
        const SizedBox(width: 4),
        Text(t, style: const TextStyle(fontSize: 12)),
      ]);
}

/// Отдельная функция верхнего уровня: в изолят уходят только трек, поля и ширина.
Future<List<FieldWork>> _computeAsync(List<FortPoint> pts, List<FieldRecord> flds, double w) =>
    Isolate.run(() => computeFieldWork(pts, flds, w));
