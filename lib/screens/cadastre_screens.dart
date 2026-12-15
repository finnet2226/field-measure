import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:url_launcher/url_launcher.dart';

import '../cadastre/cadastre.dart';
import '../data/storage.dart';
import '../data/units.dart';
import '../geo/geom_ops.dart';
import '../geo/measure.dart';
import '../map/bool_layer.dart';
import '../map/layers.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Поиск участка по кадастровому номеру (НСПД).
class CadastreSearchScreen extends StatefulWidget {
  final AppSettings settings;
  final List<FieldRecord> saved;
  final String initialQuery; // номер из общего поиска — искать сразу
  const CadastreSearchScreen({super.key, required this.settings, required this.saved, this.initialQuery = ''});

  @override
  State<CadastreSearchScreen> createState() => _CadastreSearchScreenState();
}

class _CadastreSearchScreenState extends State<CadastreSearchScreen> with SafeSetState {
  late final _q = TextEditingController(text: widget.initialQuery);
  bool _busy = false;
  ParcelInfo? _info;
  String? _err;

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery.isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => _go());
  }

  Future<void> _go() async {
    final q = _q.text.trim();
    if (q.isEmpty) return;
    setState(() {
      _busy = true;
      _err = null;
      _info = null;
    });
    try {
      final r = await searchCadastral(q);
      setState(() {
        _info = r;
        if (r == null) _err = 'Участок с таким номером не найден';
      });
    } catch (e) {
      setState(() => _err = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final info = _info;
    final o = info?.outline;
    return Scaffold(
      appBar: AppBar(title: const Text('Участок по номеру')),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(14), children: [
          AgroBox(
            title: 'Кадастровый номер',
            icon: Icons.travel_explore,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(
                controller: _q,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _go(),
                decoration: const InputDecoration(hintText: 'например 50:20:0040101:123', prefixIcon: Icon(Icons.numbers)),
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: _busy ? null : _go,
                icon: _busy
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.search),
                label: const Text('Найти'),
              ),
              const SizedBox(height: 8),
              const Text(
                'Поиск работает по базе НСПД (Россия). Для Казахстана откройте карту ЕГКН и найдите участок там, '
                'либо коснитесь участка на карте в режиме «Обзор» со включённым слоем ЕГКН.',
                style: TextStyle(fontSize: 12),
              ),
              TextButton.icon(
                onPressed: () => launchUrl(Uri.parse('https://map.gov4c.kz/egkn/'), mode: LaunchMode.externalApplication),
                icon: const Icon(Icons.open_in_new),
                label: const Text('Открыть карту ЕГКН (Казахстан)'),
              ),
            ]),
          ),
          if (_err != null) AgroBox(child: Text(_err!)),
          if (info != null)
            AgroBox(
              title: info.cadNumber ?? 'Участок',
              icon: Icons.landscape,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (o != null) ...[
                  SizedBox(
                    height: 220,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: FlutterMap(
                        options: MapOptions(
                          initialCameraFit:
                              CameraFit.bounds(bounds: LatLngBounds.fromPoints(o), padding: const EdgeInsets.all(24)),
                        ),
                        children: [
                          for (final l in activeLayers(s).base) l.layer,
                          PolygonLayer(polygons: [
                            Polygon(points: o, color: Colors.yellow.withValues(alpha: .25), borderColor: Colors.yellow, borderStrokeWidth: 3),
                          ]),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  InfoRow('Площадь по контуру', fmtArea(Measure.area(o), s.areaUnit)),
                ],
                for (final e in info.fields.take(12)) InfoRow(e.key, e.value),
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  if (o != null)
                    FilledButton.icon(
                      onPressed: () => Navigator.pop(context, info),
                      icon: const Icon(Icons.crop_square),
                      label: const Text('Показать и взять в замер'),
                    ),
                  if (o != null && s.cadastreCompare)
                    OutlinedButton.icon(
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => CompareScreen(
                            settings: s,
                            parcel: info,
                            fields: widget.saved.where((f) => f.type == MeasureType.area).toList(),
                          ),
                        ),
                      ),
                      icon: const Icon(Icons.compare),
                      label: const Text('Сравнить с полем'),
                    ),
                ]),
                const Divider(),
                for (final l in parcelLinks(info))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.open_in_new),
                    title: Text(l.key),
                    onTap: () => launchUrl(l.value, mode: LaunchMode.externalApplication),
                  ),
              ]),
            ),
        ]),
      ),
    );
  }
}

/// Сравнение замеренного поля с кадастровым участком.
class CompareScreen extends StatefulWidget {
  final AppSettings settings;
  final ParcelInfo parcel;
  final List<FieldRecord> fields;
  final FieldRecord? initial;
  const CompareScreen({super.key, required this.settings, required this.parcel, required this.fields, this.initial});

  @override
  State<CompareScreen> createState() => _CompareScreenState();
}

class _CompareScreenState extends State<CompareScreen> with SafeSetState {
  FieldRecord? _f;
  double _common = 0;
  String? _err;

  @override
  void initState() {
    super.initState();
    _f = widget.initial ?? (widget.fields.isEmpty ? null : widget.fields.first);
    _calc();
  }

  void _calc() {
    final f = _f;
    final o = widget.parcel.outline;
    if (f == null || o == null) return;
    try {
      final parcel = Shape(o);
      _common = f.allParts.fold<double>(0, (a, p) => a + intersectionArea(Shape(p.outer, p.holes), parcel));
      _err = null;
    } catch (e) {
      _err = '$e';
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final o = widget.parcel.outline!;
    final f = _f;
    final parcelArea = Measure.area(o);
    final fieldArea = f?.area ?? 0;
    final common = _common;
    final outside = math.max(0.0, fieldArea - common), unused = math.max(0.0, parcelArea - common);
    final diff = fieldArea - parcelArea;
    final pct = parcelArea == 0 ? 0 : diff / parcelArea * 100;
    final all = [...o, ...?f?.allParts.expand((p) => p.outer)];

    return Scaffold(
      appBar: AppBar(title: const Text('Поле и кадастр')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        if (widget.fields.isEmpty)
          const AgroBox(child: Text('Нет сохранённых полей для сравнения.'))
        else
          DropdownButtonFormField<String>(
            // ignore: deprecated_member_use
            value: f?.id,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Моё поле'),
            items: widget.fields
                .map((e) => DropdownMenuItem(value: e.id, child: Text('${e.name} · ${fmtArea(e.area, s.areaUnit)}')))
                .toList(),
            onChanged: (id) => setState(() {
              _f = widget.fields.firstWhere((e) => e.id == id);
              _calc();
            }),
          ),
        const SizedBox(height: 12),
        SizedBox(
          height: 280,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: FlutterMap(
              key: ValueKey(f?.id),
              options: MapOptions(
                initialCameraFit: CameraFit.bounds(bounds: LatLngBounds.fromPoints(all), padding: const EdgeInsets.all(24)),
              ),
              children: [
                for (final l in activeLayers(s).base) l.layer,
                if (f != null) ...[
                  // поле за границей участка
                  DifferenceLayer(
                    a: Rings([for (final p in f.allParts) p.outer], [for (final p in f.allParts) ...p.holes]),
                    b: Rings([o]),
                    color: Colors.red.withValues(alpha: .45),
                  ),
                  // часть участка, которая не обрабатывается
                  DifferenceLayer(
                    a: Rings([o]),
                    b: Rings([for (final p in f.allParts) p.outer], [for (final p in f.allParts) ...p.holes]),
                    color: Colors.orange.withValues(alpha: .40),
                  ),
                ],
                PolygonLayer(polygons: [
                  Polygon(points: o, color: Colors.transparent, borderColor: Colors.yellow, borderStrokeWidth: 3),
                  if (f != null)
                    for (final p in f.allParts)
                      Polygon(points: p.outer, holePointsList: p.holes, color: Colors.transparent, borderColor: Colors.white, borderStrokeWidth: 2),
                ]),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        const Wrap(spacing: 12, runSpacing: 4, children: [
          _Leg(Colors.yellow, 'граница участка'),
          _Leg(Colors.white, 'моё поле'),
          _Leg(Colors.red, 'поле за границей участка'),
          _Leg(SemColors.warn, 'участок не обрабатывается'),
        ]),
        const SizedBox(height: 12),
        if (_err != null) Text('Ошибка расчёта: $_err'),
        AgroBox(
          title: widget.parcel.cadNumber ?? 'Результат',
          icon: Icons.compare,
          child: Column(children: [
            InfoRow('Площадь участка (по контуру)', fmtArea(parcelArea, s.areaUnit)),
            InfoRow('Площадь поля', fmtArea(fieldArea, s.areaUnit)),
            InfoRow('Разница', '${diff >= 0 ? '+' : ''}${fmtArea(diff.abs(), s.areaUnit)} (${pct >= 0 ? '+' : ''}${pct.toStringAsFixed(1)} %)',
                color: pct.abs() > 5 ? Colors.red : null),
            const Divider(),
            InfoRow('Совпадает', '${fmtArea(common, s.areaUnit)} (${parcelArea == 0 ? 0 : (common / parcelArea * 100).toStringAsFixed(1)} %)'),
            InfoRow('Поле выходит за участок', fmtArea(outside, s.areaUnit), color: outside > 1 ? Agro.of(context).bad : null),
            InfoRow('Часть участка не обрабатывается', fmtArea(unused, s.areaUnit), color: unused > 1 ? Agro.of(context).warn : null),
          ]),
        ),
      ]),
    );
  }
}

class _Leg extends StatelessWidget {
  final Color c;
  final String t;
  const _Leg(this.c, this.t);

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 12, height: 12, decoration: BoxDecoration(color: c, border: Border.all(color: Colors.black54))),
        const SizedBox(width: 4),
        Text(t, style: const TextStyle(fontSize: 12)),
      ]);
}
