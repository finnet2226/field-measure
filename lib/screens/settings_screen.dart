import 'package:flutter/material.dart';

import '../data/backup.dart';
import '../data/storage.dart';
import '../data/units.dart';
import '../map/tiles.dart';

class SettingsScreen extends StatefulWidget {
  final AppSettings settings;
  const SettingsScreen({super.key, required this.settings});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _district;
  late final TextEditingController _season;
  String _cacheInfo = '…';

  static const _epsgOptions = <int, String>{
    0: 'Авто (UTM-зона по долготе)',
    3857: 'EPSG:3857 (Web Mercator)',
    32639: 'EPSG:32639 — UTM 39N (запад)',
    32640: 'EPSG:32640 — UTM 40N',
    32641: 'EPSG:32641 — UTM 41N',
    32642: 'EPSG:32642 — UTM 42N',
    32643: 'EPSG:32643 — UTM 43N',
    32644: 'EPSG:32644 — UTM 44N',
    32645: 'EPSG:32645 — UTM 45N (восток)',
  };

  AppSettings get s => widget.settings;

  @override
  void initState() {
    super.initState();
    _district = TextEditingController(text: s.gov4cDistrict == 0 ? '' : '${s.gov4cDistrict}');
    _season = TextEditingController(text: s.currentSeason);
    _loadCache();
    if (!_epsgOptions.containsKey(s.gov4cEpsg)) s.gov4cEpsg = 0;
  }

  Future<void> _loadCache() async {
    final (size, n) = await TileCache.stats();
    if (mounted) setState(() => _cacheInfo = '${(size / 1048576).toStringAsFixed(1)} МБ, тайлов: $n');
  }

  void _toast(String m) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 6)));

  Future<void> _backup() async {
    await _save(close: false);
    try {
      final path = await createBackup(s);
      if (path != null) _toast('Копия сохранена: $path');
    } catch (e) {
      _toast('Ошибка: $e');
    }
  }

  Future<void> _restore() async {
    final mode = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Восстановить из копии'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'merge'),
            child: const Text('Объединить с текущими замерами'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'replace'),
            child: const Text('Заменить все замеры (текущие будут удалены)'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'replace_all'),
            child: const Text('Заменить замеры и настройки'),
          ),
        ],
      ),
    );
    if (mode == null) return;
    try {
      final r = await restoreBackup(s, replace: mode != 'merge', withSettings: mode == 'replace_all');
      if (r == null) return;
      setState(() {
        _district.text = s.gov4cDistrict == 0 ? '' : '${s.gov4cDistrict}';
        _season.text = s.currentSeason;
      });
      _toast('Восстановлено замеров: ${r.fields}${r.settingsRestored ? ', настройки тоже' : ''}');
    } catch (e) {
      _toast('Ошибка: ${e.toString().replaceFirst('Exception: ', '')}');
    }
  }

  Future<void> _save({bool close = true}) async {
    s.gov4cDistrict = int.tryParse(_district.text.trim()) ?? 0;
    if (_season.text.trim().isNotEmpty) s.currentSeason = _season.text.trim();
    await s.save();
    if (close && mounted) Navigator.pop(context);
  }

  Future<void> _editLayer([int? index]) async {
    final l = index == null
        ? CustomLayer(name: '', wms: false, url: '')
        : CustomLayer.fromJson(s.customLayers[index].toJson());
    final name = TextEditingController(text: l.name);
    final url = TextEditingController(text: l.url);
    final layers = TextEditingController(text: l.layers);
    var wms = l.wms;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(index == null ? 'Новый слой' : 'Слой'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: name, decoration: const InputDecoration(labelText: 'Название')),
              const SizedBox(height: 8),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('XYZ тайлы')),
                  ButtonSegment(value: true, label: Text('WMS')),
                ],
                selected: {wms},
                onSelectionChanged: (v) => set(() => wms = v.first),
              ),
              TextField(
                controller: url,
                decoration: InputDecoration(
                  labelText: 'Адрес',
                  helperText: wms
                      ? 'Например https://server/geoserver/wms'
                      : 'Например https://server/{z}/{x}/{y}.png',
                  helperMaxLines: 2,
                ),
              ),
              if (wms)
                TextField(
                  controller: layers,
                  decoration: const InputDecoration(labelText: 'Слои (через запятую)'),
                ),
            ]),
          ),
          actions: [
            if (index != null)
              TextButton(
                onPressed: () {
                  setState(() {
                    s.customLayers.removeAt(index);
                    if (s.activeCustomLayer >= s.customLayers.length) s.activeCustomLayer = -1;
                  });
                  Navigator.pop(ctx, false);
                },
                child: const Text('Удалить'),
              ),
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('OK')),
          ],
        ),
      ),
    );
    if (ok == true && url.text.trim().isNotEmpty) {
      l
        ..name = name.text.trim().isEmpty ? 'Слой' : name.text.trim()
        ..url = url.text.trim()
        ..layers = layers.text.trim()
        ..wms = wms;
      setState(() {
        if (index == null) {
          s.customLayers.add(l);
        } else {
          s.customLayers[index] = l;
        }
      });
    }
    await _save(close: false);
  }

  Widget _title(String t) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 8),
        child: Text(t, style: Theme.of(context).textTheme.titleMedium),
      );

  @override
  Widget build(BuildContext context) {
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _save(close: false);
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Настройки'),
          actions: [IconButton(icon: const Icon(Icons.check), onPressed: _save)],
        ),
        body: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 32), children: [
          _title('Единицы измерения'),
          DropdownButtonFormField<String>(
            // ignore: deprecated_member_use
            value: s.areaUnit,
            decoration: const InputDecoration(labelText: 'Площадь', border: OutlineInputBorder()),
            items: areaUnits.map((u) => DropdownMenuItem(value: u.id, child: Text(u.label))).toList(),
            onChanged: (v) => setState(() => s.areaUnit = v ?? 'auto'),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            // ignore: deprecated_member_use
            value: s.lengthUnit,
            decoration: const InputDecoration(labelText: 'Длина', border: OutlineInputBorder()),
            items: lengthUnits.map((u) => DropdownMenuItem(value: u.id, child: Text(u.label))).toList(),
            onChanged: (v) => setState(() => s.lengthUnit = v ?? 'auto'),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<int>(
            // ignore: deprecated_member_use
            value: s.coordFormat,
            decoration: const InputDecoration(labelText: 'Формат координат', border: OutlineInputBorder()),
            items: const [
              DropdownMenuItem(value: 0, child: Text('Градусы (51.123456, 71.123456)')),
              DropdownMenuItem(value: 1, child: Text('Г°М′С″')),
              DropdownMenuItem(value: 2, child: Text('UTM')),
            ],
            onChanged: (v) => setState(() => s.coordFormat = v ?? 0),
          ),

          _title('Оформление'),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 0, label: Text('Как в системе'), icon: Icon(Icons.brightness_auto)),
              ButtonSegment(value: 1, label: Text('Светлая'), icon: Icon(Icons.light_mode)),
              ButtonSegment(value: 2, label: Text('Тёмная'), icon: Icon(Icons.dark_mode)),
            ],
            selected: {s.themeMode},
            onSelectionChanged: (v) {
              setState(() => s.themeMode = v.first);
              s.save();
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Крупный интерфейс'),
            subtitle: const Text('Большие кнопки и шрифт — для работы в перчатках и в технике'),
            value: s.largeUi,
            onChanged: (v) {
              setState(() => s.largeUi = v);
              s.save();
            },
          ),

          _title('Сезоны'),
          TextField(
            controller: _season,
            decoration: const InputDecoration(
              labelText: 'Текущий сезон',
              helperText: 'Новые замеры получают этот сезон. Например 2026 или «Весна 2026»',
              border: OutlineInputBorder(),
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('На карте только текущий сезон'),
            value: s.mapCurrentSeasonOnly,
            onChanged: (v) => setState(() => s.mapCurrentSeasonOnly = v),
          ),

          _title('GPS-замер'),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Усреднение точки «Точка здесь»'),
            subtitle: Text(s.gpsAveraging
                ? 'Копить замеры ${s.gpsAvgSeconds} с и брать взвешенное среднее — точнее на углах'
                : 'Выключено: берётся один текущий замер'),
            value: s.gpsAveraging,
            onChanged: (v) => setState(() => s.gpsAveraging = v),
          ),
          if (s.gpsAveraging)
            Slider(
              value: s.gpsAvgSeconds.toDouble(),
              min: 3,
              max: 60,
              divisions: 57,
              label: '${s.gpsAvgSeconds} с',
              onChanged: (v) => setState(() => s.gpsAvgSeconds = v.round()),
            ),
          Text('Не записывать точки с погрешностью хуже ±${s.gpsMinAccuracy.toStringAsFixed(0)} м'),
          Slider(
            value: s.gpsMinAccuracy,
            min: 3,
            max: 50,
            divisions: 47,
            label: '±${s.gpsMinAccuracy.toStringAsFixed(0)} м',
            onChanged: (v) => setState(() => s.gpsMinAccuracy = v),
          ),
          Text('Минимальный шаг между точками: ${s.gpsMinStep.toStringAsFixed(0)} м'),
          Slider(
            value: s.gpsMinStep,
            min: 1,
            max: 30,
            divisions: 29,
            label: '${s.gpsMinStep.toStringAsFixed(0)} м',
            onChanged: (v) => setState(() => s.gpsMinStep = v),
          ),

          _title('Карта'),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Умный маркер (прицел в центре)'),
            subtitle: const Text('Точки ставятся кнопкой в центр экрана, а не касанием'),
            value: s.smartMarker,
            onChanged: (v) => setState(() => s.smartMarker = v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Длины сторон на карте'),
            value: s.showEdgeLengths,
            onChanged: (v) => setState(() => s.showEdgeLengths = v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Показывать сохранённые замеры'),
            value: s.showSavedOnMap,
            onChanged: (v) => setState(() => s.showSavedOnMap = v),
          ),

          _title('Свои слои (дрон-снимки, WMS, тайлы)'),
          for (var i = 0; i < s.customLayers.length; i++)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.layers_outlined),
              title: Text(s.customLayers[i].name),
              subtitle: Text(s.customLayers[i].url, maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () => _editLayer(i),
            ),
          OutlinedButton.icon(
            onPressed: () => _editLayer(),
            icon: const Icon(Icons.add),
            label: const Text('Добавить слой'),
          ),

          _title('Офлайн-карты'),
          Text('Кэш тайлов: $_cacheInfo'),
          const Text('Скачать район: кнопка «Слои» на карте → «Скачать видимый район».',
              style: TextStyle(fontSize: 12)),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.delete_sweep),
              label: const Text('Очистить кэш карт'),
              onPressed: () async {
                await TileCache.clear();
                await _loadCache();
              },
            ),
          ),

          _title('Резервная копия'),
          const Text('Все замеры, фото и настройки в одном ZIP-файле. На телефоне его можно сразу '
              'отправить в Google Диск, Telegram или на почту.', style: TextStyle(fontSize: 13)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.tonalIcon(
              onPressed: _backup,
              icon: const Icon(Icons.backup),
              label: const Text('Создать копию'),
            ),
            OutlinedButton.icon(
              onPressed: _restore,
              icon: const Icon(Icons.restore),
              label: const Text('Восстановить'),
            ),
          ]),

          _title('Кадастр Казахстана (ЕГКН, map.gov4c.kz)'),
          const Text(
            'Сервер ЕГКН отдаёт участки только одного района за раз. '
            'Укажите district_id своего района.\n\n'
            'Как узнать: откройте map.gov4c.kz/egkn на компьютере, выберите область и район, '
            'нажмите F12 → вкладка Network → в любом запросе к /geoserver/egkn/wms найдите '
            'параметр viewparams=district_id:XXX. Там же видно CRS=EPSG:326XX — его можно '
            'выбрать ниже, если авто-режим даёт сдвиг.',
            style: TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _district,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'district_id', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<int>(
            // ignore: deprecated_member_use
            value: s.gov4cEpsg,
            decoration: const InputDecoration(
                labelText: 'Система координат запросов', border: OutlineInputBorder()),
            items: _epsgOptions.entries
                .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                .toList(),
            onChanged: (v) => setState(() => s.gov4cEpsg = v ?? 0),
          ),

          _title('Кадастр России (НСПД)'),
          const Text(
            'Настройка не требуется. Портал nspd.gov.ru часто блокирует запросы '
            'из-за пределов РФ и через VPN — тогда слой будет пустым, а «Инфо» вернёт ошибку 403.',
            style: TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 24),
          FilledButton(onPressed: _save, child: const Text('Сохранить')),
        ]),
      ),
    );
  }
}
