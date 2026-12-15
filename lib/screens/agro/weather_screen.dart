import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../../agro/agro_store.dart';
import '../../agro/weather.dart';
import '../../data/storage.dart';
import '../../gps/position.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'agro_common.dart';

/// Погода по полю: прогноз на 7 дней, окна для опрыскивания, сумма температур и осадки за сезон.
class WeatherScreen extends StatefulWidget {
  final AppSettings settings;
  final FieldRecord? field;
  const WeatherScreen({super.key, required this.settings, this.field});

  @override
  State<WeatherScreen> createState() => _WeatherScreenState();
}

class _WeatherScreenState extends State<WeatherScreen> with SafeSetState {
  FieldRecord? _field;
  LatLng? _p;
  String _place = '';
  Forecast? _fc;
  SeasonClimate? _clim;
  DateTime? _from;
  String? _err;
  bool _busy = false;
  List<FieldRecord> _fields = [];

  @override
  void initState() {
    super.initState();
    _field = widget.field;
    _init();
  }

  Future<void> _init() async {
    _fields = await seasonFields(widget.settings.currentSeason);
    if (_field == null && _fields.isNotEmpty) _field = _fields.first;
    await _setField(_field);
  }

  Future<void> _setField(FieldRecord? f) async {
    _field = f;
    if (f != null) {
      _p = f.center;
      _place = f.name;
      // начало отсчёта — посев этого поля из журнала, иначе 1 апреля
      final d = await AgroStore.load();
      final sow = d.worksFor(f).where((w) => w.kind == WorkKind.sowing).map((w) => w.date).toList()..sort();
      final y = int.tryParse(f.season) ?? DateTime.now().year;
      _from = sow.isNotEmpty ? sow.first : DateTime(y, 4, 1);
    } else {
      try {
        final fix = await PositionService.instance.current();
        if (fix != null) {
          _p = LatLng(fix.lat, fix.lon);
          _place = 'Моё местоположение';
        }
      } catch (_) {}
      _from = DateTime(DateTime.now().year, 4, 1);
    }
    if (_from!.isAfter(DateTime.now())) _from = DateTime(DateTime.now().year - 1, 4, 1);
    _load();
  }

  Future<void> _load() async {
    final p = _p;
    if (p == null) {
      setState(() => _err = 'Нет координат: выберите поле');
      return;
    }
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final fc = await fetchForecast(p);
      SeasonClimate? cl;
      try {
        cl = await fetchSeason(p, _from!);
      } catch (_) {}
      if (mounted) {
        setState(() {
          _fc = fc;
          _clim = cl;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static const _wd = ['пн', 'вт', 'ср', 'чт', 'пт', 'сб', 'вс'];

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    final fc = _fc;
    final cl = _clim;
    return Scaffold(
      appBar: AppBar(
        title: Text('Погода · $_place'),
        actions: [
          IconButton(
            tooltip: 'Другое поле',
            icon: const Icon(Icons.swap_horiz),
            onPressed: () async {
              final f = await pickField(context, _fields);
              if (f != null) _setField(f);
            },
          ),
          IconButton(onPressed: _busy ? null : _load, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(12), children: [
          if (_busy) const LinearProgressIndicator(),
          if (_err != null) AgroBox(child: Text(_err!, style: TextStyle(color: a.bad))),
          if (fc != null) ...[
            SizedBox(
              height: 128,
              child: ListView(scrollDirection: Axis.horizontal, children: [
                for (final d in fc.days)
                  Container(
                    width: 86,
                    margin: const EdgeInsets.only(right: 8),
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: a.panel, borderRadius: BorderRadius.circular(12), border: Border.all(color: a.panelBorder)),
                    child: Column(children: [
                      Text('${_wd[d.d.weekday - 1]} ${dm(d.d)}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                      Text(weatherIcon(d.code), style: const TextStyle(fontSize: 24)),
                      Text('${d.tmax.round()}° / ${d.tmin.round()}°', style: const TextStyle(fontWeight: FontWeight.w700)),
                      Text('${d.precip.toStringAsFixed(1)} мм', style: TextStyle(fontSize: 12, color: a.muted)),
                      Text('${d.wind.toStringAsFixed(0)} м/с', style: TextStyle(fontSize: 12, color: a.muted)),
                    ]),
                  ),
              ]),
            ),
            for (final al in forecastAlerts(fc))
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(children: [
                  Icon(Icons.warning_amber, color: a.bad, size: 18),
                  const SizedBox(width: 6),
                  Expanded(child: Text(al)),
                ]),
              ),
            const SizedBox(height: 8),
            AgroBox(
              title: 'Окна для опрыскивания',
              icon: Icons.water_drop,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Зелёный — можно работать, жёлтый — с осторожностью, красный — нельзя. Нажмите на час, чтобы увидеть причину.',
                    style: TextStyle(color: a.muted, fontSize: 12)),
                const SizedBox(height: 6),
                ..._sprayDays(fc),
              ]),
            ),
          ],
          if (cl != null)
            AgroBox(
              title: 'Сезон с ${dmy(cl.from)}',
              icon: Icons.thermostat,
              trailing: TextButton(
                onPressed: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: _from ?? DateTime.now(),
                    firstDate: DateTime(2000),
                    lastDate: DateTime.now().subtract(const Duration(days: 2)),
                    helpText: 'Считать с даты (посев)',
                  );
                  if (d != null) {
                    _from = d;
                    _load();
                  }
                },
                child: const Text('Дата'),
              ),
              child: Column(children: [
                InfoRow('Сумма активных температур (>10°)', '${cl.gdd10.round()} °C'),
                InfoRow('Сумма эффективных температур (>5°)', '${cl.gdd5.round()} °C'),
                InfoRow('Осадки', '${cl.precip.toStringAsFixed(0)} мм'),
                InfoRow('Дней', '${cl.days}'),
                const SizedBox(height: 6),
                LineChart(
                  points: [for (final d in cl.daily) (d.$1, d.$2)],
                  color: SemColors.warn,
                  height: 140,
                  fmtY: (v) => '${v.round()}°',
                ),
                Text('Средняя суточная температура', style: TextStyle(color: a.muted, fontSize: 12)),
                const SizedBox(height: 6),
                Text(_gddHint(cl.gdd10, _field?.crop ?? ''), style: TextStyle(color: a.muted, fontSize: 13)),
              ]),
            ),
          Text('Данные: Open-Meteo', style: TextStyle(color: a.muted, fontSize: 11)),
        ]),
      ),
    );
  }

  List<Widget> _sprayDays(Forecast fc) {
    final now = DateTime.now();
    final out = <Widget>[];
    final byDay = <String, List<int>>{};
    for (var i = 0; i < fc.hours.length; i++) {
      final h = fc.hours[i];
      if (h.t.isBefore(now.subtract(const Duration(hours: 1)))) continue;
      if (h.t.isAfter(now.add(const Duration(days: 3)))) break;
      byDay.putIfAbsent('${h.t.year}-${h.t.month}-${h.t.day}', () => []).add(i);
    }
    for (final e in byDay.entries) {
      final first = fc.hours[e.value.first].t;
      out.add(Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 2),
        child: Text('${_wd[first.weekday - 1]} ${dm(first)}', style: const TextStyle(fontWeight: FontWeight.w700)),
      ));
      out.add(Wrap(spacing: 3, runSpacing: 3, children: [
        for (final i in e.value)
          Builder(builder: (ctx) {
            final (r, why) = sprayRating(fc.hours, i);
            final h = fc.hours[i];
            final col = r == 0 ? Colors.green : (r == 1 ? SemColors.warn : Colors.red);
            return InkWell(
              onTap: () => showDialog(
                context: ctx,
                builder: (c) => AlertDialog(
                  title: Text('${dm(h.t)} ${h.t.hour}:00'),
                  content: Text([
                    '${h.temp.round()}°, влажность ${h.hum.round()}%, ветер ${h.wind.toStringAsFixed(1)} м/с (порывы ${h.gust.toStringAsFixed(0)}), осадки ${h.precip.toStringAsFixed(1)} мм',
                    '',
                    if (why.isEmpty) 'Условия подходят для опрыскивания' else ...why,
                  ].join('\n')),
                ),
              ),
              child: Container(
                width: 30,
                height: 30,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: col.withValues(alpha: .8), borderRadius: BorderRadius.circular(5)),
                child: Text('${h.t.hour}', style: const TextStyle(fontSize: 11, color: Colors.black87, fontWeight: FontWeight.w600)),
              ),
            );
          }),
      ]));
    }
    return out;
  }

  String _gddHint(double g, String crop) {
    const need = {
      'Пшеница яровая': 1500,
      'Ячмень': 1300,
      'Овёс': 1400,
      'Подсолнечник': 2200,
      'Рапс': 1700,
      'Кукуруза': 2400,
      'Горох': 1400,
      'Нут': 1600,
      'Чечевица': 1500,
      'Лён': 1600,
      'Соя': 2300,
      'Гречиха': 1300,
      'Просо': 1700,
      'Сафлор': 2000,
    };
    final n = need[crop];
    if (n == null) return 'Сумма активных температур помогает прогнозировать фазы развития и сроки уборки.';
    final pct = (g / n * 100).clamp(0, 200);
    return 'Культуре «$crop» до созревания нужно ~$n °C активных температур — набрано ${pct.toStringAsFixed(0)}%.';
  }
}
