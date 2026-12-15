import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../agro/fires.dart';
import '../../agro/weather_alerts.dart';
import '../../data/secure.dart';
import '../../data/storage.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'agro_common.dart';

/// Опасная погода по полям на неделю.
class WeatherAlertsScreen extends StatefulWidget {
  final AppSettings settings;
  const WeatherAlertsScreen({super.key, required this.settings});

  @override
  State<WeatherAlertsScreen> createState() => _WeatherAlertsScreenState();
}

class _WeatherAlertsScreenState extends State<WeatherAlertsScreen> with SafeSetState {
  List<WxAlert>? _list;
  String? _err;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _list = null;
      _err = null;
    });
    try {
      final f = await seasonFields(widget.settings.currentSeason);
      final l = await weatherAlerts(f);
      if (mounted) setState(() => _list = l);
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final a = Agro.of(context);
    final l = _list;
    return Scaffold(
      appBar: AppBar(title: const Text('Опасная погода'), actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))]),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(12), children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Уведомлять'),
            subtitle: const Text('Заморозки, град, шквал, ливень, жара — при запуске и каждые 3 часа, пока приложение открыто'),
            value: s.weatherAlerts,
            onChanged: (v) {
              setState(() => s.weatherAlerts = v);
              s.save();
            },
          ),
          if (_err != null) Text(_err!, style: TextStyle(color: a.bad)),
          if (l == null && _err == null) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
          if (l != null && l.isEmpty)
            const AgroBox(icon: Icons.check_circle, title: 'На неделю опасной погоды не ожидается', child: SizedBox.shrink()),
          for (final x in l ?? <WxAlert>[])
            AgroBox(
              margin: const EdgeInsets.only(bottom: 8),
              topColor: x.level == 2 ? Colors.red : SemColors.warn,
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(x.icon, style: const TextStyle(fontSize: 28)),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${dm(x.day)} — ${x.text}', style: const TextStyle(fontWeight: FontWeight.w700)),
                    Text(x.fields.toSet().join(', '), style: TextStyle(color: a.muted, fontSize: 13)),
                    Text(_advice(x.type), style: const TextStyle(fontSize: 12)),
                  ]),
                ),
              ]),
            ),
          Text('Прогноз Open-Meteo; поля в радиусе ~10 км проверяются по одной точке.', style: TextStyle(color: a.muted, fontSize: 11)),
        ]),
      ),
    );
  }

  String _advice(String t) => switch (t) {
        'frost' => 'Отложите опрыскивания гербицидами; всходы теплолюбивых культур (кукуруза, соя, подсолнечник) под угрозой.',
        'hail' => 'Проверьте страховку посевов; после града — осмотр полей и фото повреждений для акта.',
        'storm' => 'Гроза: не работайте на открытой технике; опрыскивания перенести.',
        'wind' => 'Опрыскивание запрещено (снос); полегание зерновых, осыпание при перестое.',
        'rain' => 'Вымывание удобрений, эрозия на склонах; техника не пройдёт по полю 1–2 дня.',
        'heat' => 'Опрыскивать только рано утром/вечером; стресс на цветении — риск недобора урожая.',
        _ => '',
      };
}

/// Пожары NASA FIRMS рядом с полями.
class FiresScreen extends StatefulWidget {
  final AppSettings settings;
  const FiresScreen({super.key, required this.settings});

  @override
  State<FiresScreen> createState() => _FiresScreenState();
}

class _FiresScreenState extends State<FiresScreen> with SafeSetState {
  List<FireSpot>? _spots;
  List<FieldRecord> _fields = [];
  String? _err;
  int _days = 2;
  bool _hasKey = true;

  AppSettings get s => widget.settings;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _spots = null;
      _err = null;
    });
    _hasKey = (await Secure.read(firmsKeyName) ?? '').isNotEmpty;
    _fields = await seasonFields(s.currentSeason);
    if (!_hasKey) {
      if (mounted) setState(() {});
      return;
    }
    try {
      final bb = fieldsBbox(_fields, 50);
      if (bb == null) throw FireError('Нет полей текущего сезона');
      final sp = await fetchFires(bb, _days);
      attachFields(sp, _fields);
      sp.sort((a, b) => a.distKm.compareTo(b.distKm));
      if (mounted) setState(() => _spots = sp);
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    }
  }

  Future<void> _setKey() async {
    final c = TextEditingController();
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ключ NASA FIRMS (MAP_KEY)'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Бесплатно: укажите e-mail на странице NASA FIRMS — ключ придёт письмом.'),
          TextButton(
            onPressed: () => launchUrl(Uri.parse(firmsKeyUrl), mode: LaunchMode.externalApplication),
            child: const Text('Получить ключ'),
          ),
          TextField(controller: c, decoration: const InputDecoration(labelText: 'MAP_KEY')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Сохранить')),
        ],
      ),
    );
    if (v == null || v.isEmpty) return;
    await Secure.write(firmsKeyName, v);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    final sp = _spots;
    final near = sp?.where((x) => x.distKm <= s.fireRadiusKm).toList() ?? [];
    final pts = [for (final f in _fields) for (final p in f.allParts) ...p.outer];
    return Scaffold(
      appBar: AppBar(title: const Text('Пожары рядом с полями'), actions: [
        IconButton(onPressed: _setKey, icon: const Icon(Icons.key), tooltip: 'Ключ NASA FIRMS'),
        IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
      ]),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(12), children: [
          if (!_hasKey)
            AgroBox(
              icon: Icons.key,
              title: 'Нужен ключ NASA FIRMS',
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Text('Спутниковые данные о пожарах бесплатны, но NASA выдаёт ключ по e-mail. '
                    'Получите ключ и вставьте его сюда — один раз.'),
                const SizedBox(height: 8),
                FilledButton.icon(onPressed: _setKey, icon: const Icon(Icons.key), label: const Text('Ввести ключ')),
              ]),
            ),
          if (_hasKey) ...[
            Row(children: [
              const Text('За '),
              for (final d in [1, 2, 3, 7])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text('$d сут'),
                    selected: _days == d,
                    onSelected: (_) {
                      _days = d;
                      _load();
                    },
                  ),
                ),
            ]),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Уведомлять о пожарах ближе ${s.fireRadiusKm.round()} км'),
              value: s.fireAlerts,
              onChanged: (v) {
                setState(() => s.fireAlerts = v);
                s.save();
              },
            ),
            Slider(
              value: s.fireRadiusKm.clamp(1.0, 50.0),
              min: 1,
              max: 50,
              divisions: 49,
              label: '${s.fireRadiusKm.round()} км',
              onChanged: (v) => setState(() => s.fireRadiusKm = v.roundToDouble()),
              onChangeEnd: (_) => s.save(),
            ),
          ],
          if (_err != null) Text(_err!, style: TextStyle(color: a.bad)),
          if (_hasKey && sp == null && _err == null) const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
          if (sp != null) ...[
            MiniMap(
              key: ValueKey('fires_${sp.length}_$_days'),
              settings: s,
              fit: [...pts, ...near.map((x) => x.p)],
              height: 320,
              layers: [
                PolygonLayer(polygons: [
                  for (final f in _fields)
                    for (final p in f.allParts) Polygon(points: p.outer, color: Colors.green.withValues(alpha: .2), borderColor: Colors.white, borderStrokeWidth: 1.5),
                ]),
                MarkerLayer(markers: [
                  for (final x in sp)
                    Marker(point: x.p, width: 26, height: 26, child: const Text('🔥', style: TextStyle(fontSize: 20))),
                ]),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              sp.isEmpty
                  ? 'Очагов в радиусе 50 км от полей не обнаружено'
                  : 'Очагов: ${sp.length}, из них ближе ${s.fireRadiusKm.round()} км к полям: ${near.length}',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            for (final x in sp.take(40))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Text('🔥', style: TextStyle(fontSize: x.distKm <= s.fireRadiusKm ? 26 : 18)),
                title: Text(x.distKm == 0
                    ? 'На поле «${x.field}»'
                    : (x.field == null ? 'Далеко от полей' : '${x.distKm.toStringAsFixed(1)} км до «${x.field}»')),
                subtitle: Text('${dmy(x.time)} ${x.time.hour.toString().padLeft(2, '0')}:${x.time.minute.toString().padLeft(2, '0')}'
                    ' · ${x.source} · ${x.frp.toStringAsFixed(0)} МВт'),
                trailing: IconButton(
                  icon: const Icon(Icons.map_outlined),
                  onPressed: () => launchUrl(
                    Uri.parse('https://www.google.com/maps/search/?api=1&query=${x.p.latitude},${x.p.longitude}'),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
              ),
          ],
          Text(
            'Данные NASA FIRMS (VIIRS 375 м, MODIS 1 км), обновление несколько раз в сутки. Точка — центр пикселя, '
            'где спутник увидел огонь: это может быть палы, сжигание стерни, факел или пожар.',
            style: TextStyle(color: a.muted, fontSize: 11),
          ),
        ]),
      ),
    );
  }
}

