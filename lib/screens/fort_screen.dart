import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../app_bus.dart';
import '../data/storage.dart';
import '../data/units.dart';
import '../fort/fort_client.dart';
import '../fort/fort_service.dart';
import '../geo/geom_ops.dart';
import '../ui/widgets.dart';
import 'fort_fields_screen.dart';

String _hm(DateTime? t) =>
    t == null ? '—' : '${t.day.toString().padLeft(2, '0')}.${t.month.toString().padLeft(2, '0')} '
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// «Инструменты → Fort Monitor»: техника, её положение и треки.
class FortScreen extends StatefulWidget {
  final AppSettings settings;
  const FortScreen({super.key, required this.settings});

  @override
  State<FortScreen> createState() => _FortScreenState();
}

class _FortScreenState extends State<FortScreen> with SafeSetState {
  final _svc = FortService.instance;

  @override
  void initState() {
    super.initState();
    _svc.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    return Scaffold(
      appBar: AppBar(title: const Text('Fort Monitor'), actions: [
        IconButton(icon: const Icon(Icons.refresh), tooltip: 'Обновить', onPressed: _svc.refresh),
      ]),
      body: AgroBackground(
        child: ValueListenableBuilder<Map<String, FortState>>(
          valueListenable: _svc.positions,
          builder: (context, pos, _) => ListView(padding: const EdgeInsets.all(12), children: [
            ValueListenableBuilder<String>(
              valueListenable: _svc.status,
              builder: (_, st, __) => st.isEmpty ? const SizedBox.shrink() : Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(st)),
            ),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                onPressed: s.fortVehicles.isEmpty
                    ? null
                    : () => Navigator.push(context, MaterialPageRoute(builder: (_) => FortFieldsScreen(settings: s))),
                icon: const Icon(Icons.grid_view),
                label: const Text('Обработка полей'),
              ),
              OutlinedButton.icon(
                onPressed: () => _importZones(context, s),
                icon: const Icon(Icons.download),
                label: const Text('Геозоны → поля'),
              ),
            ]),
            const SizedBox(height: 8),
            ValueListenableBuilder<List<FortEvent>>(
              valueListenable: _svc.events,
              builder: (_, ev, __) => ev.isEmpty
                  ? const SizedBox.shrink()
                  : AgroBox(
                      title: 'События',
                      icon: Icons.notifications,
                      child: Column(children: [
                        for (final e in ev.take(15))
                          InfoRow('${e.time.hour.toString().padLeft(2, '0')}:${e.time.minute.toString().padLeft(2, '0')} ${e.vehicle}', e.text),
                      ]),
                    ),
            ),
            if (s.fortVehicles.isEmpty)
              const AgroBox(
                title: 'Техника не выбрана',
                icon: Icons.info_outline,
                child: Text('Настройки → Fort Monitor → «Выбрать технику».'),
              ),
            for (final v in s.fortVehicles)
              AgroBox(
                title: v.name,
                icon: Icons.local_shipping,
                topColor: Color(v.color),
                onTap: () => showFortVehicleSheet(context, s, v),
                child: Column(children: [
                  InfoRow('Последние данные', _hm(pos[v.id]?.time)),
                  InfoRow('Скорость', pos[v.id]?.speed == null ? '—' : '${pos[v.id]!.speed!.toStringAsFixed(0)} км/ч'),
                  if ((pos[v.id]?.ignition ?? '').isNotEmpty) InfoRow('Зажигание', pos[v.id]!.ignition),
                  const Align(
                    alignment: Alignment.centerRight,
                    child: Text('Нажмите — трек и обработанная площадь', style: TextStyle(fontSize: 12)),
                  ),
                ]),
              ),
            ValueListenableBuilder<List<FortTrackView>>(
              valueListenable: _svc.tracks,
              builder: (_, tr, __) => tr.isEmpty
                  ? const SizedBox.shrink()
                  : OutlinedButton.icon(
                      onPressed: _svc.clearTracks,
                      icon: const Icon(Icons.layers_clear),
                      label: Text('Убрать треки с карты (${tr.length})'),
                    ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Импорт геозон Fort Monitor как полей текущего сезона.
Future<void> _importZones(BuildContext context, AppSettings s) async {
  List<FortZone> zones;
  try {
    zones = await (await FortService.instance.client()).zones();
  } catch (e) {
    if (context.mounted) toast(context, 'Геозоны: $e');
    return;
  }
  final existing = (await FieldStore.load()).map((f) => f.note).join('\n');
  final cand = zones.where((z) => z.points.length >= 3 || (z.points.length == 1 && z.radius > 0)).toList();
  if (!context.mounted) return;
  if (cand.isEmpty) {
    toast(context, 'В Fort Monitor нет геозон-полигонов');
    return;
  }
  final sel = <String>{for (final z in cand) if (!existing.contains('Геозона Fort ${z.id}')) z.id};
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: const Text('Геозоны → поля'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(shrinkWrap: true, children: [
            for (final z in cand)
              CheckboxListTile(
                value: sel.contains(z.id),
                onChanged: (v) => setS(() => v == true ? sel.add(z.id) : sel.remove(z.id)),
                title: Text(z.name),
                subtitle: Text(existing.contains('Геозона Fort ${z.id}')
                    ? 'уже импортирована'
                    : (z.points.length == 1 ? 'круг R=${z.radius.toStringAsFixed(0)} м' : '${z.points.length} точек')),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Импорт (${sel.length})')),
        ],
      ),
    ),
  );
  if (ok != true || sel.isEmpty) return;
  final now = DateTime.now();
  final recs = <FieldRecord>[];
  var n = 0;
  for (final z in cand.where((z) => sel.contains(z.id))) {
    final pts = z.points.length >= 3 ? z.points : _circle(z.points.first, z.radius);
    recs.add(FieldRecord(
      id: '${FieldStore.newId()}${n++}',
      name: z.name,
      type: MeasureType.area,
      points: pts,
      created: now,
      group: 'Fort Monitor',
      season: s.currentSeason,
      color: 0xFF00BCD4,
      note: 'Геозона Fort ${z.id}',
    ));
  }
  await FieldStore.addAll(recs);
  AppBus.changed();
  if (context.mounted) toast(context, 'Добавлено полей: ${recs.length} (группа «Fort Monitor»)');
}

List<LatLng> _circle(LatLng c, double r) => [
      for (var i = 0; i < 48; i++)
        LatLng(
          c.latitude + r / 111320 * math.cos(i * math.pi / 24),
          c.longitude + r / (111320 * math.cos(c.latitude * math.pi / 180)) * math.sin(i * math.pi / 24),
        )
    ];

/// Лист техники: период трека, итоги, показ на карте, площадь обработки.
Future<void> showFortVehicleSheet(BuildContext context, AppSettings s, FortVehicle v) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => _VehicleSheet(settings: s, vehicle: v),
  );
}

class _VehicleSheet extends StatefulWidget {
  final AppSettings settings;
  final FortVehicle vehicle;
  const _VehicleSheet({required this.settings, required this.vehicle});

  @override
  State<_VehicleSheet> createState() => _VehicleSheetState();
}

class _VehicleSheetState extends State<_VehicleSheet> with SafeSetState {
  FortTrackView? _t;
  bool _busy = false;
  String? _err;
  double? _covered;

  Future<void> _load(DateTime from, DateTime to) async {
    setState(() {
      _busy = true;
      _err = null;
      _t = null;
      _covered = null;
    });
    try {
      final t = await FortService.instance.loadTrack(widget.vehicle, from, to);
      setState(() => _t = t);
    } catch (e) {
      setState(() => _err = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickDay() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: now.subtract(const Duration(days: 365)),
      lastDate: now,
      helpText: 'День трека',
    );
    if (d == null) return;
    _load(DateTime(d.year, d.month, d.day), DateTime(d.year, d.month, d.day, 23, 59, 59));
  }

  Future<void> _coverage() async {
    final t = _t;
    if (t == null || t.points.length < 2) return;
    final c = TextEditingController(text: widget.settings.implementWidth.toStringAsFixed(1));
    final w = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ширина захвата агрегата'),
        content: TextField(
          controller: c,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(suffixText: 'м', helperText: 'Учитываются только участки движения'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, double.tryParse(c.text.replaceAll(',', '.'))), child: const Text('Рассчитать')),
        ],
      ),
    );
    if (w == null || w <= 0) return;
    setState(() => _busy = true);
    try {
      // только точки в движении, по кускам — чтобы стоянки не давали «кляксы»
      final moving = t.points.where((p) => (p.speed ?? 5) > 1).map((p) => p.p).toList();
      final chunks = <Shape>[];
      for (var i = 0; i + 1 < moving.length; i += 200) {
        final part = moving.sublist(i, i + 201 > moving.length ? moving.length : i + 201);
        if (part.length >= 2) chunks.addAll(coverage(part, w));
      }
      final u = unionAll(chunks);
      setState(() => _covered = sumArea(u));
      if (!mounted) return;
      final save = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Обработанная площадь'),
          content: Text('${fmtArea(_covered!, widget.settings.areaUnit)} при ширине ${w.toStringAsFixed(1)} м'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Закрыть')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Сохранить как замер')),
          ],
        ),
      );
      if (save == true && u.isNotEmpty) {
        u.sort((a, b) => b.area.compareTo(a.area));
        await FieldStore.addAll([
          FieldRecord(
            id: FieldStore.newId(),
            name: '${widget.vehicle.name} ${_hm(t.from)}',
            type: MeasureType.area,
            points: u.first.outer,
            holes: u.first.holes,
            parts: [for (final x in u.skip(1)) FieldPart(x.outer, x.holes)],
            created: DateTime.now(),
            group: 'Обработка (Fort)',
            season: widget.settings.currentSeason,
            color: widget.vehicle.color,
            note: 'Fort Monitor, ширина ${w.toStringAsFixed(1)} м, ${_hm(t.from)} — ${_hm(t.to)}',
          ),
        ]);
        AppBus.changed();
        if (mounted) toast(context, 'Сохранено в «Замеры», группа «Обработка (Fort)»');
      }
    } catch (e) {
      setState(() => _err = 'Расчёт площади: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveRoute() async {
    final t = _t;
    if (t == null || t.points.length < 2) return;
    await FieldStore.addAll([
      FieldRecord(
        id: FieldStore.newId(),
        name: '${widget.vehicle.name} ${_hm(t.from)}',
        type: MeasureType.distance,
        points: t.points.map((e) => e.p).toList(),
        created: DateTime.now(),
        group: 'Треки (Fort)',
        season: widget.settings.currentSeason,
        color: widget.vehicle.color,
      ),
    ]);
    AppBus.changed();
    if (mounted) toast(context, 'Трек сохранён как маршрут');
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final v = widget.vehicle;
    final st = FortService.instance.positions.value[v.id];
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final t = _t;
    final moving = t == null
        ? Duration.zero
        : t.points.length < 2
            ? Duration.zero
            : t.points.last.time.difference(t.points.first.time) -
                t.stops.fold<Duration>(Duration.zero, (a, x) => a + x.duration);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: .6,
      maxChildSize: .92,
      builder: (ctx, sc) => ListView(controller: sc, padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
        Row(children: [
          Icon(Icons.local_shipping, color: Color(v.color), size: 30),
          const SizedBox(width: 10),
          Expanded(child: Text(v.name, style: Theme.of(ctx).textTheme.titleLarge)),
        ]),
        if (st != null) ...[
          InfoRow('Последние данные', _hm(st.time)),
          InfoRow('Скорость', st.speed == null ? '—' : '${st.speed!.toStringAsFixed(0)} км/ч'),
          if (st.ignition.isNotEmpty) InfoRow('Зажигание', st.ignition),
        ],
        const SizedBox(height: 10),
        const Text('Трек за период', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton(onPressed: _busy ? null : () => _load(today, now), child: const Text('Сегодня')),
          OutlinedButton(
              onPressed: _busy ? null : () => _load(today.subtract(const Duration(days: 1)), today),
              child: const Text('Вчера')),
          OutlinedButton(
              onPressed: _busy ? null : () => _load(now.subtract(const Duration(hours: 24)), now),
              child: const Text('24 часа')),
          OutlinedButton.icon(
              onPressed: _busy ? null : _pickDay, icon: const Icon(Icons.calendar_month), label: const Text('Дата…')),
        ]),
        if (_busy) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
        if (_err != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_err!, style: const TextStyle(color: Colors.red))),
        if (t != null) ...[
          const SizedBox(height: 10),
          AgroBox(
            title: '${_hm(t.from)} — ${_hm(t.to)}',
            icon: Icons.route,
            topColor: Color(v.color),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (t.points.isEmpty) const Text('За этот период трека нет'),
              if (t.points.isNotEmpty) ...[
                InfoRow('Пробег', fmtLength(t.distance, s.lengthUnit)),
                InfoRow('В движении (≈)', '${moving.inHours} ч ${(moving.inMinutes % 60).toString().padLeft(2, '0')} мин'),
                InfoRow('Стоянок от ${s.fortStopMinutes} мин', '${t.stops.length}'),
                InfoRow('Точек трека', '${t.points.length}'),
                if (_covered != null) InfoRow('Обработанная площадь', fmtArea(_covered!, s.areaUnit)),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  FilledButton.icon(
                    onPressed: () {
                      FortService.instance.showTrack(t);
                      Navigator.popUntil(context, (r) => r.isFirst);
                      AppBus.fitOnMap(t.points.map((e) => e.p).toList());
                    },
                    icon: const Icon(Icons.map_outlined),
                    label: const Text('Показать на карте'),
                  ),
                  OutlinedButton.icon(
                      onPressed: _busy ? null : _coverage, icon: const Icon(Icons.agriculture), label: const Text('Обработанная площадь')),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.push(
                        context, MaterialPageRoute(builder: (_) => FortFieldsScreen(settings: s, vehicle: v))),
                    icon: const Icon(Icons.grid_view),
                    label: const Text('По полям'),
                  ),
                  OutlinedButton.icon(onPressed: _saveRoute, icon: const Icon(Icons.save_outlined), label: const Text('Сохранить трек')),
                ]),
              ],
            ]),
          ),
        ],
      ]),
    );
  }
}
