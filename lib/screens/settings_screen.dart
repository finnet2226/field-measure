import 'package:flutter/material.dart';

import '../data/storage.dart';

class SettingsScreen extends StatefulWidget {
  final AppSettings settings;
  const SettingsScreen({super.key, required this.settings});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _district;
  late int _epsg;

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

  @override
  void initState() {
    super.initState();
    final s = widget.settings;
    _district = TextEditingController(text: s.gov4cDistrict == 0 ? '' : '${s.gov4cDistrict}');
    _epsg = _epsgOptions.containsKey(s.gov4cEpsg) ? s.gov4cEpsg : 0;
  }

  Future<void> _save() async {
    final s = widget.settings;
    s.gov4cDistrict = int.tryParse(_district.text.trim()) ?? 0;
    s.gov4cEpsg = _epsg;
    await s.save();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Настройки'),
        actions: [IconButton(icon: const Icon(Icons.check), onPressed: _save)],
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('Кадастр Казахстана (ЕГКН, map.gov4c.kz)',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        const Text(
          'Сервер ЕГКН отдаёт участки только по одному району за раз. '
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
          decoration: const InputDecoration(
            labelText: 'district_id',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<int>(
          // ignore: deprecated_member_use
          value: _epsg,
          decoration: const InputDecoration(
            labelText: 'Система координат запросов',
            border: OutlineInputBorder(),
          ),
          items: _epsgOptions.entries
              .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
              .toList(),
          onChanged: (v) => setState(() => _epsg = v ?? 0),
        ),
        const SizedBox(height: 24),
        Text('Кадастр России (НСПД)', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        const Text(
          'Настройка не требуется. Учтите: портал nspd.gov.ru часто блокирует запросы '
          'из-за пределов РФ и через VPN — тогда слой будет пустым, а «Инфо» вернёт ошибку 403.',
          style: TextStyle(fontSize: 13),
        ),
        const SizedBox(height: 24),
        FilledButton(onPressed: _save, child: const Text('Сохранить')),
      ]),
    );
  }
}
