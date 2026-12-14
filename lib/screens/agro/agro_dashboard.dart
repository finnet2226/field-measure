import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart' hide Path;

import '../../agro/agro_store.dart';
import '../../agro/weather.dart';
import '../../data/storage.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'agro_common.dart';
import 'field_card_screen.dart';
import 'weather_screen.dart';

/// Панель «Агро»: погода сегодня, окно опрыскивания, предупреждения,
/// поля с падением NDVI и последние работы — всё главное на одном экране.
class AgroDashboard extends StatefulWidget {
  final AppSettings settings;
  final List<FieldRecord> fields;
  final AgroData data;
  const AgroDashboard({super.key, required this.settings, required this.fields, required this.data});

  @override
  State<AgroDashboard> createState() => _AgroDashboardState();
}

class _AgroDashboardState extends State<AgroDashboard> {
  // прогноз кэшируется на 30 минут: панель не дёргает сеть при каждом открытии вкладки
  static Forecast? _fc;
  static DateTime _fcAt = DateTime(2000);
  static LatLng? _fcAtPlace;
  String? _err;

  @override
  void initState() {
    super.initState();
    _loadWeather();
  }

  LatLng? get _center {
    final f = widget.fields.where((e) => e.points.isNotEmpty).toList();
    if (f.isEmpty) return null;
    var la = 0.0, lo = 0.0;
    for (final x in f) {
      la += x.center.latitude;
      lo += x.center.longitude;
    }
    return LatLng(la / f.length, lo / f.length);
  }

  Future<void> _loadWeather() async {
    if (!widget.settings.agroWeather) return;
    final c = _center;
    if (c == null) return;
    final fresh = DateTime.now().difference(_fcAt) < const Duration(minutes: 30) &&
        _fcAtPlace != null &&
        (_fcAtPlace!.latitude - c.latitude).abs() < 0.2 &&
        (_fcAtPlace!.longitude - c.longitude).abs() < 0.2;
    if (fresh && _fc != null) return;
    try {
      final f = await fetchForecast(c);
      _fc = f;
      _fcAt = DateTime.now();
      _fcAtPlace = c;
      if (mounted) setState(() => _err = null);
    } catch (e) {
      if (mounted) setState(() => _err = 'Погода недоступна');
    }
  }

  /// Часы сегодня (и до утра завтра), когда можно опрыскивать: «06–10, 18–21».
  String _sprayToday(Forecast f) {
    final now = DateTime.now();
    final spans = <String>[];
    int? start;
    int? prev;
    for (var i = 0; i < f.hours.length; i++) {
      final h = f.hours[i];
      if (h.t.isBefore(now.subtract(const Duration(hours: 1)))) continue;
      if (h.t.day != now.day) break;
      final ok = sprayRating(f.hours, i).$1 == 0;
      if (ok) {
        start ??= h.t.hour;
        prev = h.t.hour;
      } else if (start != null) {
        spans.add('${start.toString().padLeft(2, '0')}–${(prev! + 1).toString().padLeft(2, '0')}');
        start = null;
      }
    }
    if (start != null) spans.add('${start.toString().padLeft(2, '0')}–${(prev! + 1).toString().padLeft(2, '0')}');
    return spans.isEmpty ? 'сегодня нет подходящих часов' : spans.join(', ');
  }

  /// Поля, у которых NDVI заметно упал между двумя последними ясными снимками.
  List<(FieldRecord, double, double)> get _ndviDrops {
    final out = <(FieldRecord, double, double)>[];
    final now = DateTime.now();
    for (final f in widget.fields) {
      final s = (widget.data.ndvi[f.id] ?? const <NdviPoint>[]).where((p) => p.cloud < 30).toList()
        ..sort((a, b) => a.date.compareTo(b.date));
      if (s.length < 2) continue;
      final last = s.last, prev = s[s.length - 2];
      if (now.difference(last.date).inDays > 30) continue;
      final drop = prev.mean - last.mean;
      if (drop >= 0.07) out.add((f, prev.mean, last.mean));
    }
    out.sort((a, b) => (b.$2 - b.$3).compareTo(a.$2 - a.$3));
    return out;
  }

  void _openField(FieldRecord f, [int tab = 0]) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => FieldCardScreen(settings: widget.settings, field: f, initialTab: tab)));

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    final s = widget.settings;
    final fc = _fc;
    final today = fc?.days.isNotEmpty == true ? fc!.days.first : null;
    final alerts = fc == null ? const <String>[] : forecastAlerts(fc);
    final drops = s.agroNdvi ? _ndviDrops : const <(FieldRecord, double, double)>[];
    final works = [...widget.data.works.where((w) => w.season == s.currentSeason)]..sort((x, y) => y.date.compareTo(x.date));
    final byId = {for (final f in widget.fields) f.id: f};
    final idle = widget.fields.where((f) => !works.any((w) => w.fieldId == f.id)).toList();

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (s.agroWeather && widget.fields.isNotEmpty)
        AgroBox(
          title: 'Сегодня',
          icon: Icons.wb_sunny_outlined,
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => WeatherScreen(settings: s))),
          child: today == null
              ? Text(_err ?? 'Загрузка прогноза…', style: TextStyle(color: a.muted))
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    Text(weatherIcon(today.code), style: const TextStyle(fontSize: 34)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${today.tmin.round()}…${today.tmax.round()}°',
                            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                        Text('осадки ${today.precip.toStringAsFixed(1)} мм · ветер до ${today.wind.round()} м/с',
                            style: TextStyle(color: a.muted)),
                      ]),
                    ),
                  ]),
                  const SizedBox(height: 6),
                  Row(children: [
                    Icon(Icons.water_drop_outlined, size: 18, color: a.accent),
                    const SizedBox(width: 6),
                    Expanded(child: Text('Опрыскивание: ${_sprayToday(fc!)}')),
                  ]),
                  for (final al in alerts.take(3))
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Icon(Icons.warning_amber, size: 18, color: a.warn),
                        const SizedBox(width: 6),
                        Expanded(child: Text(al, style: TextStyle(color: a.warn))),
                      ]),
                    ),
                ]),
        ),
      if (drops.isNotEmpty)
        AgroBox(
          title: 'NDVI снизился — проверьте',
          icon: Icons.trending_down,
          topColor: a.warn,
          child: Column(children: [
            for (final d in drops.take(5))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(d.$1.name),
                subtitle: Text('${d.$2.toStringAsFixed(2)} → ${d.$3.toStringAsFixed(2)}'
                    '${d.$1.crop.isEmpty ? '' : ' · ${d.$1.crop}'}'),
                trailing: Text('−${(d.$2 - d.$3).toStringAsFixed(2)}',
                    style: TextStyle(color: a.bad, fontWeight: FontWeight.w800)),
                onTap: () => _openField(d.$1, 2),
              ),
            Text('Перед уборкой снижение NDVI — нормальное созревание.', style: TextStyle(color: a.muted, fontSize: 12)),
          ]),
        ),
      if (s.agroJournal)
        AgroBox(
          title: 'Последние работы',
          icon: Icons.history,
          child: works.isEmpty
              ? Text('В этом сезоне записей нет', style: TextStyle(color: a.muted))
              : Column(children: [
                  for (final w in works.take(4))
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text('${dmy(w.date)} · ${w.operation.isEmpty ? workKindNames[w.kind] : w.operation}'),
                      subtitle: Text([byId[w.fieldId]?.name ?? '', if (w.product.isNotEmpty) w.product].where((e) => e.isNotEmpty).join(' · ')),
                      onTap: byId[w.fieldId] == null ? null : () => _openField(byId[w.fieldId]!, 1),
                    ),
                  if (idle.isNotEmpty)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text('Без записей в сезоне: ${idle.length} пол.', style: TextStyle(color: a.muted, fontSize: 12)),
                    ),
                ]),
        ),
      if (widget.fields.isNotEmpty)
        AgroBox(
          title: 'Поля сезона',
          icon: Icons.grass,
          child: SizedBox(
            height: 40,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (final f in widget.fields)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ActionChip(
                    avatar: CircleAvatar(backgroundColor: f.crop.isEmpty ? a.panelBorder : cropColor(f.crop), radius: 7),
                    label: Text(f.name),
                    onPressed: () => _openField(f),
                  ),
                ),
            ]),
          ),
        ),
    ]);
  }
}
