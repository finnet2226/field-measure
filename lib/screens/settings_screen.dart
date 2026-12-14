import 'dart:async';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../app_bus.dart';
import '../data/app_log.dart';
import '../data/backup.dart';
import '../data/updater.dart';
import '../data/secure.dart';
import '../data/storage.dart';
import '../data/units.dart';
import '../fort/fort_client.dart';
import '../fort/fort_service.dart';
import '../geo/compass.dart';
import '../gps/position.dart';
import '../map/tiles.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import '../geo/coords.dart';
import '../version.dart';
import 'gps_average_dialog.dart';
import 'lock_screen.dart';
import 'services_settings.dart';
import 'trash_screen.dart';
import 'update_screen.dart';

/// Настройки: список разделов → страница раздела. Всё сохраняется сразу.
class SettingsScreen extends StatelessWidget {
  final AppSettings settings;
  const SettingsScreen({super.key, required this.settings});

  @override
  Widget build(BuildContext context) {
    final s = settings;
    Widget item(IconData icon, String title, String sub, Widget Function() page) => AgroBox(
          padding: EdgeInsets.zero,
          margin: const EdgeInsets.only(bottom: 10),
          child: ListTile(
            leading: IconBadge(icon),
            title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(sub),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => page())),
          ),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('Настройки')),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(14), children: [
          item(Icons.palette, 'Оформление', 'Тема, крупный интерфейс, карточка замера', () => _Page('Оформление', s, _appearance)),
          item(Icons.satellite_alt, 'Спутники', 'Источник снимков, ключ Copernicus, пожары NASA FIRMS',
              () => SatSettingsPage(settings: s)),
          item(Icons.cloud, 'Облако', s.cloudLogin.isEmpty ? 'Резервные копии и отчёты на Яндекс Диск, Mail.ru, Nextcloud' : s.cloudUrl,
              () => CloudSettingsPage(settings: s)),
          item(Icons.eco, 'Агро', s.agroTab ? 'Вкладка включена: журнал, урожай, NDVI, севооборот, погода' : 'Вкладка скрыта',
              () => _Page('Агро', s, _agro)),
          item(Icons.straighten, 'Единицы и координаты', 'га, сотки, акры; градусы, UTM', () => _Page('Единицы и координаты', s, _units)),
          item(Icons.map_outlined, 'Карта', 'Умный маркер, привязка, подписи, мини-карта', () => _Page('Карта', s, _map)),
          item(Icons.tune, 'Калибровка', 'Поправка GPS, смещение снимков и кадастра, компас', () => _CalibPage(settings: s)),
          item(Icons.explore, 'Компас', 'Поворот карты, калибровка', () => _CompassPage(settings: s)),
          item(Icons.satellite_alt, 'GPS и приёмник', 'Bluetooth / Wi-Fi RTK, усреднение, сигнал', () => _Page('GPS и приёмник', s, _gps)),
          item(Icons.agriculture, 'Агроуказатель', s.agroGuide ? 'Включён · ширина ${s.implementWidth.toStringAsFixed(1)} м' : 'Выключен',
              () => _Page('Агроуказатель', s, _guide)),
          item(Icons.local_shipping, 'Fort Monitor',
              s.fortEnabled ? 'Включён · техники: ${s.fortVehicles.length}' : 'Выключен · мониторинг техники',
              () => _FortPage(settings: s)),
          item(Icons.calendar_month, 'Сезоны', 'Текущий: ${s.currentSeason}', () => _Page('Сезоны', s, _seasons)),
          item(Icons.account_balance, 'Кадастр', 'НСПД (РФ), ЕГКН (РК), поиск и сравнение', () => _Page('Кадастр', s, _cadastre)),
          item(Icons.layers_outlined, 'Свои слои карты', 'Снимки с дрона, WMS, XYZ', () => _Page('Свои слои карты', s, _layers)),
          item(Icons.download_for_offline, 'Офлайн-карты', 'Кэш тайлов', () => _Page('Офлайн-карты', s, _offline)),
          item(Icons.lock_outline, 'Защита', s.lockEnabled ? 'PIN включён' : 'PIN, отпечаток, шифрование', () => _Page('Защита', s, _security)),
          item(Icons.bug_report_outlined, 'Отчёт об ошибке', 'Собрать журнал работы и отправить разработчику', () => _ReportPage(settings: s)),
          item(Icons.system_update, 'Обновление', 'Новая версия с GitHub: проверить, скачать, установить',
              () => UpdatePage(settings: s)),
          item(Icons.backup, 'Резервная копия и корзина', 'Сохранить и восстановить все данные', () => _Page('Резервная копия', s, _backup)),
          const SizedBox(height: 12),
          Center(
            child: Column(children: [
              ClipRRect(borderRadius: BorderRadius.circular(16), child: Image.asset('assets/logo_round.png', width: 72)),
              const SizedBox(height: 6),
              Text('Замер полей · версия ${Updater.pretty(appVersion)}', style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text('Разработано К(Ф)Х Осёнов', style: TextStyle(color: Agro.of(context).muted)),
            ]),
          ),
        ]),
      ),
    );
  }
}

typedef _Builder = List<Widget> Function(BuildContext context, AppSettings s, void Function(VoidCallback) set);

class _Page extends StatefulWidget {
  final String title;
  final AppSettings s;
  final _Builder builder;
  const _Page(this.title, this.s, this.builder);

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> with SafeSetState {
  void _set(VoidCallback f) {
    setState(f);
    widget.s.save();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: ListView(padding: const EdgeInsets.fromLTRB(14, 6, 14, 32), children: widget.builder(context, widget.s, _set)),
      );
}

Widget _switch(String title, String? sub, bool v, ValueChanged<bool> f) => SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: sub == null ? null : Text(sub),
      value: v,
      onChanged: f,
    );

Widget _hint(String t) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Text(t, style: const TextStyle(fontSize: 13)),
    );

// ---------------- Оформление ----------------
List<Widget> _appearance(BuildContext c, AppSettings s, void Function(VoidCallback) set) => [
      const SectionHeader('Тема', icon: Icons.palette),
      for (final (i, title, sub, icon) in [
        (0, 'Как в системе', 'Светлая днём, тёмная ночью', Icons.brightness_auto),
        (1, 'Поле (светлая)', 'Белые карточки, зелёная шапка — как в «Автовесах» на телефоне', Icons.light_mode),
        (2, 'Стекло (тёмная)', 'Полупрозрачные панели на фоне поля — как в «Автовесах» на ПК', Icons.dark_mode),
        (3, 'Солнце', 'Максимальная контрастность для яркого солнца', Icons.wb_sunny),
        (4, 'Ночь', 'Тёмная, тёплые приглушённые цвета и притемнённая карта — не слепит в кабине', Icons.nightlight),
        (5, 'По солнцу', 'Днём «Поле», после заката «Ночь» — по времени восхода и заката в районе ваших полей', Icons.brightness_6),
      ])
        RadioListTile<int>(
          contentPadding: EdgeInsets.zero,
          value: i,
          groupValue: s.themeMode,
          secondary: Icon(icon),
          title: Text(title),
          subtitle: Text(sub),
          onChanged: (v) => set(() => s.themeMode = v ?? 0),
        ),
      const SectionHeader('Размер шрифта', icon: Icons.format_size),
      Row(children: [
        const Text('А', style: TextStyle(fontSize: 13)),
        Expanded(
          child: Slider(
            value: s.textScale.clamp(0.8, 1.6).toDouble(),
            min: 0.8,
            max: 1.6,
            divisions: 16,
            label: '${(s.textScale * 100).round()} %',
            onChanged: (v) => set(() => s.textScale = (v * 20).round() / 20),
          ),
        ),
        const Text('А', style: TextStyle(fontSize: 24)),
      ]),
      Text('Пример текста: Поле 1 · 125,4 га · пшеница яровая',
          textScaler: TextScaler.linear(s.textScale.clamp(0.8, 1.6).toDouble())),
      const SectionHeader('Удобство', icon: Icons.touch_app),
      _switch('Режим «Кабина»', 'Крупные кнопки и точки контура, увеличенный шрифт — для работы в тракторе и в перчатках',
          s.cabMode, (v) => set(() => s.cabMode = v)),
      _switch('Крупный интерфейс', 'Большие кнопки и шрифт — для работы в перчатках и в технике', s.largeUi,
          (v) => set(() => s.largeUi = v)),
      _switch('Режим «одна рука»', 'Поиск и все кнопки карты — внизу экрана, под большим пальцем', s.oneHand,
          (v) => set(() => s.oneHand = v)),
      _switch('Плавающая карточка замера', 'Выключите — карточка прилипнет к низу экрана', s.floatingCard,
          (v) => set(() => s.floatingCard = v)),
      _switch('Вибрация', 'При добавлении точки, привязке и замыкании контура', s.haptics, (v) => set(() => s.haptics = v)),
    ];

// ---------------- Агро ----------------
List<Widget> _agro(BuildContext c, AppSettings s, void Function(VoidCallback) set) => [
      _hint('Агрономические разделы собраны на отдельной вкладке «Агро» и не мешают работе с картой. '
          'Ненужное можно скрыть.'),
      _switch('Вкладка «Агро»', 'Показывать вкладку внизу экрана', s.agroTab, (v) => set(() => s.agroTab = v)),
      if (s.agroTab) ...[
        const SectionHeader('Разделы', icon: Icons.view_module),
        _switch('Журнал работ', 'Посев, обработки, удобрения, СЗР, уборка по каждому полю', s.agroJournal,
            (v) => set(() => s.agroJournal = v)),
        _switch('Урожайность', 'По зачётному весу рейсов или вручную', s.agroYield, (v) => set(() => s.agroYield = v)),
        _switch('Состояние посевов', 'Фазы развития по сумме температур, влага в почве, прогноз урожая', s.agroCrop,
            (v) => set(() => s.agroCrop = v)),
        _switch('Спутник NDVI', 'Снимки Sentinel-2, зоны продуктивности, карты-задания', s.agroNdvi,
            (v) => set(() => s.agroNdvi = v)),
        _switch('Севооборот', 'План, оценка предшественников, рекомендации', s.agroRotation,
            (v) => set(() => s.agroRotation = v)),
        _switch('Погода', 'Прогноз, окна опрыскивания, сумма температур, опасная погода', s.agroWeather,
            (v) => set(() => s.agroWeather = v)),
        _switch('Экономика', 'Себестоимость, выручка и маржа полей и культур', s.agroEcon, (v) => set(() => s.agroEcon = v)),
        _switch('Калькулятор', 'Семена, удобрения по д.в., баковые смеси', s.agroCalc, (v) => set(() => s.agroCalc = v)),
        _switch('Пожары', 'Очаги NASA FIRMS рядом с полями', s.agroFires, (v) => set(() => s.agroFires = v)),
        if (s.agroNdvi) ...[
          const SectionHeader('Снимки', icon: Icons.satellite_alt),
          Text('Брать снимки с облачностью до ${s.ndviCloudMax}%'),
          Slider(
            value: s.ndviCloudMax.toDouble(),
            min: 10,
            max: 80,
            divisions: 14,
            label: '${s.ndviCloudMax}%',
            onChanged: (v) => set(() => s.ndviCloudMax = v.round()),
          ),
          _hint('Облачность сцены — по всему снимку 100×100 км; над самим полем облака дополнительно '
              'проверяются по маске, облачные даты скрываются из графика.'),
        ],
      ],
    ];

// ---------------- Единицы ----------------
List<Widget> _units(BuildContext c, AppSettings s, void Function(VoidCallback) set) => [
      const SectionHeader('Площадь', icon: Icons.crop_square),
      Wrap(spacing: 8, runSpacing: 6, children: [
        for (final u in areaUnits)
          ChoiceChip(label: Text(u.label), selected: s.areaUnit == u.id, onSelected: (_) => set(() => s.areaUnit = u.id)),
      ]),
      const SectionHeader('Длина', icon: Icons.straighten),
      Wrap(spacing: 8, runSpacing: 6, children: [
        for (final u in lengthUnits)
          ChoiceChip(label: Text(u.label), selected: s.lengthUnit == u.id, onSelected: (_) => set(() => s.lengthUnit = u.id)),
      ]),
      const SectionHeader('Координаты', icon: Icons.pin_drop),
      for (final (i, t) in [(0, 'Градусы: 51.123456, 71.123456'), (1, 'Градусы, минуты, секунды'), (2, 'UTM (метры)')])
        RadioListTile<int>(
          contentPadding: EdgeInsets.zero,
          value: i,
          groupValue: s.coordFormat,
          title: Text(t),
          onChanged: (v) => set(() => s.coordFormat = v ?? 0),
        ),
    ];

// ---------------- Карта ----------------
List<Widget> _map(BuildContext c, AppSettings s, void Function(VoidCallback) set) => [
      const SectionHeader('Рисование', icon: Icons.edit_outlined),
      _switch('Умный маркер', 'Прицел в центре экрана, точка ставится кнопкой — палец не закрывает место', s.smartMarker,
          (v) => set(() => s.smartMarker = v)),
      _switch('Привязка к вершинам соседних полей', 'Точка «прилипает» к углу соседнего поля — без щелей и наложений',
          s.snapping, (v) => set(() => s.snapping = v)),
      if (s.snapping) ...[
        Text('Радиус привязки: ${s.snapPx.round()} пикс.'),
        Slider(value: s.snapPx, min: 8, max: 40, divisions: 16, onChanged: (v) => set(() => s.snapPx = v)),
      ],
      _switch('Длины сторон при рисовании', null, s.showEdgeLengths, (v) => set(() => s.showEdgeLengths = v)),
      const SectionHeader('Отображение', icon: Icons.visibility_outlined),
      _switch('Показывать сохранённые замеры', null, s.showSavedOnMap, (v) => set(() => s.showSavedOnMap = v)),
      _switch('Подписи площади на полях', null, s.showAreaLabels, (v) => set(() => s.showAreaLabels = v)),
      _switch('Легенда культур', null, s.showLegend, (v) => set(() => s.showLegend = v)),
      _switch('Мини-карта в углу', 'Обзор окрестностей при большом приближении', s.miniMap, (v) => set(() => s.miniMap = v)),
    ];

// ---------------- GPS ----------------
List<Widget> _gps(BuildContext c, AppSettings s, void Function(VoidCallback) set) => [
      const SectionHeader('Источник координат', icon: Icons.satellite_alt),
      for (final (i, t, sub) in [
        (0, 'GPS телефона', 'Точность обычно 3–10 м'),
        (1, 'Bluetooth-приёмник (NMEA)', 'GPS/RTK-приёмник, сопряжённый с телефоном'),
        (2, 'Приёмник по Wi-Fi (TCP)', 'Приёмник или приложение, отдающее NMEA по сети'),
      ])
        RadioListTile<int>(
          contentPadding: EdgeInsets.zero,
          value: i,
          groupValue: s.gpsSource,
          title: Text(t),
          subtitle: Text(sub),
          onChanged: (v) {
            set(() => s.gpsSource = v ?? 0);
            PositionService.instance.reconfigure();
          },
        ),
      if (s.gpsSource == 1) _BtPicker(settings: s, onChanged: () => set(() {})),
      if (s.gpsSource == 2) ...[
        TextFormField(
          initialValue: s.tcpHost,
          decoration: const InputDecoration(labelText: 'Адрес (IP)'),
          onChanged: (v) => set(() => s.tcpHost = v.trim()),
        ),
        const SizedBox(height: 8),
        TextFormField(
          initialValue: '${s.tcpPort}',
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Порт'),
          onChanged: (v) => set(() => s.tcpPort = int.tryParse(v) ?? s.tcpPort),
        ),
      ],
      if (s.gpsSource != 0) _GpsTest(),
      const SectionHeader('Точность', icon: Icons.gps_fixed),
      Text('Не записывать точки с погрешностью хуже ±${s.gpsMinAccuracy.toStringAsFixed(0)} м'),
      Slider(value: s.gpsMinAccuracy, min: 1, max: 50, divisions: 49, onChanged: (v) => set(() => s.gpsMinAccuracy = v)),
      Text('Минимальный шаг между точками трека: ${s.gpsMinStep.toStringAsFixed(0)} м'),
      Slider(value: s.gpsMinStep, min: 1, max: 30, divisions: 29, onChanged: (v) => set(() => s.gpsMinStep = v)),
      _switch('Усреднение «Точка здесь»', s.gpsAveraging ? 'Копить замеры ${s.gpsAvgSeconds} с — точнее на углах поля' : 'Выключено: один замер',
          s.gpsAveraging, (v) => set(() => s.gpsAveraging = v)),
      if (s.gpsAveraging)
        Slider(
          value: s.gpsAvgSeconds.toDouble(),
          min: 3,
          max: 60,
          divisions: 57,
          label: '${s.gpsAvgSeconds} с',
          onChanged: (v) => set(() => s.gpsAvgSeconds = v.round()),
        ),
      const SectionHeader('Запись трека', icon: Icons.route),
      _switch('Звуковой сигнал при плохой точности', 'Каждые 5 с, пока погрешность хуже порога', s.gpsBeep,
          (v) => set(() => s.gpsBeep = v)),
      _switch('Автопауза на остановках', 'Не писать точки, пока стоите на месте', s.autoPause, (v) => set(() => s.autoPause = v)),
      _switch('Экономия батареи', 'Обновление раз в 3 с, реже двигать карту — для долгих обходов', s.batterySaver,
          (v) {
        set(() => s.batterySaver = v);
        PositionService.instance.reconfigure();
      }),
      _hint('Смещение трека (идёте вдоль забора в стороне от границы) задаётся кнопкой ⇄ в режиме GPS на карте.'),
    ];

class _BtPicker extends StatefulWidget {
  final AppSettings settings;
  final VoidCallback onChanged;
  const _BtPicker({required this.settings, required this.onChanged});

  @override
  State<_BtPicker> createState() => _BtPickerState();
}

class _BtPickerState extends State<_BtPicker> with SafeSetState {
  List<Map<String, String>>? _devs;

  Future<void> _load() async {
    final ok = await NativeBridge.btPermission();
    if (!ok) {
      if (mounted) toast(context, 'Разрешите доступ к Bluetooth и нажмите ещё раз');
      return;
    }
    final d = await NativeBridge.btPaired();
    if (mounted) setState(() => _devs = d);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    return AgroBox(
      title: s.btAddress.isEmpty ? 'Приёмник не выбран' : s.btName,
      icon: Icons.bluetooth,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Сначала сопрягите приёмник в настройках Bluetooth телефона, затем выберите его здесь.',
            style: TextStyle(fontSize: 13)),
        const SizedBox(height: 8),
        OutlinedButton.icon(onPressed: _load, icon: const Icon(Icons.refresh), label: const Text('Показать сопряжённые')),
        if (_devs != null && _devs!.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('Сопряжённых устройств нет')),
        for (final d in _devs ?? <Map<String, String>>[])
          RadioListTile<String>(
            contentPadding: EdgeInsets.zero,
            value: d['address'] ?? '',
            groupValue: s.btAddress,
            title: Text(d['name'] ?? ''),
            subtitle: Text(d['address'] ?? ''),
            onChanged: (v) {
              s.btAddress = v ?? '';
              s.btName = d['name'] ?? '';
              s.save();
              PositionService.instance.reconfigure();
              widget.onChanged();
              setState(() {});
            },
          ),
      ]),
    );
  }
}

class _GpsTest extends StatefulWidget {
  @override
  State<_GpsTest> createState() => _GpsTestState();
}

class _GpsTestState extends State<_GpsTest> with SafeSetState {
  StreamSubscription<GpsFix>? _sub;
  GpsFix? _f;
  String? _err;

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _toggle() {
    if (_sub != null) {
      _sub!.cancel();
      setState(() => _sub = null);
      return;
    }
    setState(() {
      _err = null;
      _sub = PositionService.instance.stream().listen((f) => setState(() => _f = f), onError: (e) => setState(() => _err = '$e'));
    });
  }

  @override
  Widget build(BuildContext context) {
    final f = _f;
    return AgroBox(
      title: 'Проверка приёмника',
      icon: Icons.network_check,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        OutlinedButton(onPressed: _toggle, child: Text(_sub == null ? 'Подключиться' : 'Отключиться')),
        if (_err != null) Text(_err!, style: const TextStyle(color: Colors.red)),
        if (f != null) ...[
          InfoRow('Решение', f.qualityName),
          InfoRow('Точность', '±${f.accuracy.toStringAsFixed(f.accuracy < 1 ? 2 : 1)} м'),
          InfoRow('Спутников', '${f.sats}'),
          InfoRow('Координаты', '${f.lat.toStringAsFixed(7)}, ${f.lon.toStringAsFixed(7)}'),
        ],
      ]),
    );
  }
}

// ---------------- Агроуказатель ----------------
List<Widget> _guide(BuildContext c, AppSettings s, void Function(VoidCallback) set) => [
      _switch('Агроуказатель', 'Параллельное вождение по линиям AB и учёт обработанной площади. Появится в «Инструментах»',
          s.agroGuide, (v) => set(() => s.agroGuide = v)),
      if (s.agroGuide) ...[
        const SectionHeader('Агрегат', icon: Icons.agriculture),
        TextFormField(
          initialValue: s.implementWidth.toStringAsFixed(1),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Ширина захвата', suffixText: 'м'),
          onChanged: (v) => set(() => s.implementWidth = double.tryParse(v.replaceAll(',', '.')) ?? s.implementWidth),
        ),
        _hint('Для точности ±10–30 см нужен RTK-приёмник (раздел «GPS и приёмник»). С GPS телефона погрешность 3–5 м.'),
      ],
    ];

// ---------------- Сезоны ----------------
List<Widget> _seasons(BuildContext c, AppSettings s, void Function(VoidCallback) set) => [
      TextFormField(
        initialValue: s.currentSeason,
        decoration: const InputDecoration(labelText: 'Текущий сезон', helperText: 'Например 2026 или «Весна 2026»'),
        onChanged: (v) {
          if (v.trim().isNotEmpty) set(() => s.currentSeason = v.trim());
        },
      ),
      const SizedBox(height: 8),
      _switch('На карте только текущий сезон', null, s.mapCurrentSeasonOnly, (v) => set(() => s.mapCurrentSeasonOnly = v)),
      _hint('Новые замеры получают текущий сезон. Чтобы перенести поля в следующий год: «Замеры» → выделить → '
          '«Копировать в новый сезон». Культуры по годам — в «Инструменты» → «Севооборот».'),
    ];

// ---------------- Кадастр ----------------
const _epsgOptions = <int, String>{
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

List<Widget> _cadastre(BuildContext c, AppSettings s, void Function(VoidCallback) set) => [
      const SectionHeader('Функции', icon: Icons.account_balance),
      _switch('Поиск участка по кадастровому номеру', 'Кнопка 🔍 с глобусом на карте (НСПД, Россия)', s.cadastreSearch,
          (v) => set(() => s.cadastreSearch = v)),
      _switch('Сравнение поля с кадастром', 'Расхождение замера и участка в га и %', s.cadastreCompare,
          (v) => set(() => s.cadastreCompare = v)),
      const SectionHeader('Казахстан — ЕГКН', icon: Icons.flag),
      _hint('Сервер ЕГКН отдаёт участки одного района. Как узнать district_id: на компьютере откройте map.gov4c.kz/egkn, '
          'выберите район, нажмите F12 → Network → в запросе /geoserver/egkn/wms найдите viewparams=district_id:XXX.'),
      TextFormField(
        initialValue: s.gov4cDistrict == 0 ? '' : '${s.gov4cDistrict}',
        keyboardType: TextInputType.number,
        decoration: const InputDecoration(labelText: 'district_id района'),
        onChanged: (v) => set(() => s.gov4cDistrict = int.tryParse(v.trim()) ?? 0),
      ),
      const SizedBox(height: 10),
      DropdownButtonFormField<int>(
        // ignore: deprecated_member_use
        value: _epsgOptions.containsKey(s.gov4cEpsg) ? s.gov4cEpsg : 0,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Система координат запросов'),
        items: _epsgOptions.entries.map((e) => DropdownMenuItem(value: e.key, child: Text(e.value))).toList(),
        onChanged: (v) => set(() => s.gov4cEpsg = v ?? 0),
      ),
      const SectionHeader('Россия — НСПД', icon: Icons.flag_outlined),
      _hint('Настройка не нужна. Портал nspd.gov.ru часто закрыт для запросов из-за пределов РФ и через VPN — '
          'тогда слой пуст, а поиск вернёт ошибку 403.'),
    ];

// ---------------- Свои слои ----------------
List<Widget> _layers(BuildContext c, AppSettings s, void Function(VoidCallback) set) {
  Future<void> edit([int? index]) async {
    final l = index == null ? CustomLayer(name: '', wms: false, url: '') : CustomLayer.fromJson(s.customLayers[index].toJson());
    final name = TextEditingController(text: l.name);
    final url = TextEditingController(text: l.url);
    final layers = TextEditingController(text: l.layers);
    var wms = l.wms;
    final res = await showDialog<String>(
      context: c,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, st) => AlertDialog(
          title: Text(index == null ? 'Новый слой' : 'Слой'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: name, decoration: const InputDecoration(labelText: 'Название')),
              const SizedBox(height: 8),
              SegmentedButton<bool>(
                segments: const [ButtonSegment(value: false, label: Text('XYZ')), ButtonSegment(value: true, label: Text('WMS'))],
                selected: {wms},
                onSelectionChanged: (v) => st(() => wms = v.first),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: url,
                decoration: InputDecoration(
                  labelText: 'Адрес',
                  helperText: wms ? 'https://server/geoserver/wms' : 'https://server/{z}/{x}/{y}.png',
                ),
              ),
              if (wms) TextField(controller: layers, decoration: const InputDecoration(labelText: 'Слои (через запятую)')),
            ]),
          ),
          actions: [
            if (index != null) TextButton(onPressed: () => Navigator.pop(ctx, 'del'), child: const Text('Удалить')),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(ctx, 'ok'), child: const Text('OK')),
          ],
        ),
      ),
    );
    if (res == 'del' && index != null) {
      set(() {
        s.customLayers.removeAt(index);
        if (s.activeCustomLayer >= s.customLayers.length) s.activeCustomLayer = -1;
      });
    } else if (res == 'ok' && url.text.trim().isNotEmpty) {
      l
        ..name = name.text.trim().isEmpty ? 'Слой' : name.text.trim()
        ..url = url.text.trim()
        ..layers = layers.text.trim()
        ..wms = wms;
      set(() {
        if (index == null) {
          s.customLayers.add(l);
        } else {
          s.customLayers[index] = l;
        }
      });
    }
  }

  return [
    _hint('Свои подложки и наложения: ортофотоплан с дрона, опубликованный через WMS/XYZ, региональные ГИС. '
        'Включается в «Слоях» на карте.'),
    for (var i = 0; i < s.customLayers.length; i++)
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.layers_outlined),
        title: Text(s.customLayers[i].name),
        subtitle: Text(s.customLayers[i].url, maxLines: 1, overflow: TextOverflow.ellipsis),
        onTap: () => edit(i),
      ),
    const SizedBox(height: 8),
    OutlinedButton.icon(onPressed: () => edit(), icon: const Icon(Icons.add), label: const Text('Добавить слой')),
  ];
}

// ---------------- Офлайн ----------------
List<Widget> _offline(BuildContext c, AppSettings s, void Function(VoidCallback) set) => [
      _hint('Все просмотренные участки карты сохраняются на телефоне и видны без интернета. '
          'Чтобы заранее скачать район: карта → «Слои» → «Скачать видимый район».'),
      FutureBuilder<(int, int)>(
        future: TileCache.stats(),
        builder: (_, snap) => InfoRow('Размер кэша',
            snap.hasData ? '${(snap.data!.$1 / 1048576).toStringAsFixed(1)} МБ, тайлов ${snap.data!.$2}' : '…'),
      ),
      const SizedBox(height: 10),
      OutlinedButton.icon(
        onPressed: () async {
          await TileCache.clear();
          set(() {});
        },
        icon: const Icon(Icons.delete_sweep),
        label: const Text('Очистить кэш карт'),
      ),
    ];

// ---------------- Защита ----------------
List<Widget> _security(BuildContext c, AppSettings s, void Function(VoidCallback) set) => [
      _switch('Вход по PIN-коду', 'Код запрашивается при каждом запуске', s.lockEnabled, (v) async {
        if (v) {
          final pin = await askNewPin(c);
          if (pin == null) return;
          await Secure.setPin(pin);
          set(() => s.lockEnabled = true);
        } else {
          await Secure.clearPin();
          set(() {
            s.lockEnabled = false;
            s.biometric = false;
          });
        }
      }),
      if (s.lockEnabled) ...[
        _switch('Вход по отпечатку пальца', 'Если телефон поддерживает', s.biometric, (v) async {
          if (v && !await Secure.biometricAvailable()) {
            if (c.mounted) toast(c, 'На телефоне не настроен отпечаток');
            return;
          }
          set(() => s.biometric = v);
        }),
        OutlinedButton.icon(
          onPressed: () async {
            final pin = await askNewPin(c);
            if (pin == null) return;
            await Secure.setPin(pin);
            if (c.mounted) toast(c, 'PIN изменён');
          },
          icon: const Icon(Icons.password),
          label: const Text('Сменить PIN'),
        ),
      ],
      const SectionHeader('Данные', icon: Icons.enhanced_encryption),
      _switch('Шифровать замеры (AES-256)', 'Ключ хранится в защищённом хранилище Android. Фото не шифруются',
          s.encryptData, (v) async {
        set(() => s.encryptData = v);
        FieldStore.encrypt = v;
        final all = await FieldStore.loadAll();
        await FieldStore.saveAll(all);
        if (c.mounted) toast(c, v ? 'Замеры зашифрованы' : 'Шифрование выключено');
      }),
    ];

// ---------------- Резервная копия ----------------
List<Widget> _backup(BuildContext c, AppSettings s, void Function(VoidCallback) set) => [
      _hint('Все замеры, фото и настройки — в одном ZIP-файле. На телефоне его можно сразу отправить '
          'в Google Диск, Telegram или на почту.'),
      FilledButton.icon(
        onPressed: () async {
          try {
            final p = await createBackup(s);
            if (p != null && c.mounted) toast(c, 'Копия сохранена: $p');
          } catch (e) {
            if (c.mounted) toast(c, 'Ошибка: $e');
          }
        },
        icon: const Icon(Icons.backup),
        label: const Text('Создать резервную копию'),
      ),
      const SizedBox(height: 10),
      OutlinedButton.icon(
        onPressed: () async {
          final mode = await showDialog<String>(
            context: c,
            builder: (ctx) => SimpleDialog(title: const Text('Восстановить из копии'), children: [
              SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'merge'), child: const Text('Добавить к текущим замерам')),
              SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'replace'), child: const Text('Заменить все замеры')),
              SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'all'), child: const Text('Заменить замеры и настройки')),
            ]),
          );
          if (mode == null) return;
          try {
            final r = await restoreBackup(s, replace: mode != 'merge', withSettings: mode == 'all');
            if (r == null) return;
            AppBus.changed();
            set(() {});
            if (c.mounted) toast(c, 'Восстановлено замеров: ${r.fields}');
          } catch (e) {
            if (c.mounted) toast(c, e.toString().replaceFirst('Exception: ', ''));
          }
        },
        icon: const Icon(Icons.restore),
        label: const Text('Восстановить'),
      ),
      const SectionHeader('Корзина', icon: Icons.delete_outline),
      _hint('Удалённые замеры хранятся 30 дней — их можно вернуть.'),
      OutlinedButton.icon(
        onPressed: () => Navigator.push(c, MaterialPageRoute(builder: (_) => TrashScreen(settings: s))),
        icon: const Icon(Icons.delete_outline),
        label: const Text('Открыть корзину'),
      ),
    ];

// ---------------- Компас ----------------
class _CompassPage extends StatefulWidget {
  final AppSettings settings;
  const _CompassPage({required this.settings});

  @override
  State<_CompassPage> createState() => _CompassPageState();
}

class _CompassPageState extends State<_CompassPage> with SafeSetState {
  final _c = CompassService();
  StreamSubscription<double>? _sub;
  double? _raw;

  @override
  void initState() {
    super.initState();
    _c.start();
    _sub = _c.stream.listen((h) => setState(() => _raw = h));
  }

  @override
  void dispose() {
    _sub?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final shown = _raw == null ? null : (_raw! + s.compassOffset + 360) % 360;
    return Scaffold(
      appBar: AppBar(title: const Text('Компас')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Использовать компас'),
          subtitle: const Text('Поворот карты по направлению и стрелка навигации'),
          value: s.compassEnabled,
          onChanged: (v) {
            setState(() => s.compassEnabled = v);
            s.save();
          },
        ),
        AgroBox(
          title: 'Калибровка',
          icon: Icons.tune,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Center(
              child: Text(shown == null ? 'Нет данных датчика' : '${shown.toStringAsFixed(0)}°',
                  style: Theme.of(context).textTheme.displaySmall),
            ),
            const SizedBox(height: 8),
            const Text('1. Покрутите телефон «восьмёркой» в воздухе 3–4 раза — это калибрует магнитометр.\n'
                '2. Направьте телефон на известный ориентир (например, вдоль дороги с известным азимутом) '
                'и подвиньте поправку, чтобы показание совпало.\n'
                '3. Для истинного севера добавьте магнитное склонение: Казахстан ≈ +5…+10°, '
                'центр России ≈ +10…+12°.', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 8),
            Text('Поправка: ${s.compassOffset >= 0 ? '+' : ''}${s.compassOffset.toStringAsFixed(0)}°'),
            Slider(
              value: s.compassOffset,
              min: -30,
              max: 30,
              divisions: 60,
              onChanged: (v) => setState(() => s.compassOffset = v),
              onChangeEnd: (_) => s.save(),
            ),
            TextButton(
              onPressed: () {
                setState(() => s.compassOffset = 0);
                s.save();
              },
              child: const Text('Сбросить поправку'),
            ),
          ]),
        ),
        Text('На карте: кнопка со стрелкой справа вверху — нажмите, чтобы карта поворачивалась по компасу; '
            'ещё раз — север снова вверху.', style: TextStyle(color: Agro.of(context).muted)),
      ]),
    );
  }
}


// ---------------- Fort Monitor ----------------
class _FortPage extends StatefulWidget {
  final AppSettings settings;
  const _FortPage({required this.settings});

  @override
  State<_FortPage> createState() => _FortPageState();
}

class _FortPageState extends State<_FortPage> with SafeSetState {
  late final _url = TextEditingController(text: widget.settings.fortUrl);
  late final _login = TextEditingController(text: widget.settings.fortLogin);
  final _pass = TextEditingController();
  bool _hasPass = false;
  bool _busy = false;
  String? _result;
  String? _log;
  List<FortObject>? _objects;

  AppSettings get s => widget.settings;

  @override
  void initState() {
    super.initState();
    Secure.read(FortService.passwordKey).then((p) {
      if (mounted) setState(() => _hasPass = (p ?? '').isNotEmpty);
    });
  }

  Future<void> _save() async {
    try {
      s.fortUrl = fortServer(_url.text);
    } catch (_) {
      s.fortUrl = _url.text.trim();
    }
    s.fortLogin = _login.text.trim();
    if (_pass.text.isNotEmpty) {
      await Secure.write(FortService.passwordKey, _pass.text);
      _hasPass = true;
      _pass.clear();
    }
    await s.save();
    FortService.instance.reconfigure();
    if (mounted) setState(() {});
  }

  Future<void> _check() async {
    await _save();
    setState(() {
      _busy = true;
      _result = null;
      _log = null;
    });
    final log = <String>[];
    final lines = <String>[];
    try {
      final pass = await Secure.read(FortService.passwordKey) ?? '';
      final c = FortClient(url: s.fortUrl, login: s.fortLogin, password: pass, utc: s.fortUtc, log: log);
      await c.connect();
      lines.add('✔ Вход выполнен');
      final objs = await c.objects();
      _objects = objs;
      lines.add('Техники в учётной записи: ${objs.length}');
      try {
        final z = await c.zones();
        lines.add('Геозон: ${z.length}');
      } catch (e) {
        lines.add('Геозоны: $e');
      }
      if (objs.isNotEmpty) {
        final st = await c.state(objs.first.id);
        lines.add('${objs.first.name}: ${st.p == null ? 'нет координат' : '${st.p!.latitude.toStringAsFixed(5)}, ${st.p!.longitude.toStringAsFixed(5)}'}'
            '${st.speed != null ? ', ${st.speed!.toStringAsFixed(0)} км/ч' : ''}');
      }
      c.close();
    } catch (e) {
      lines.add('✖ $e');
    }
    final pass = await Secure.read(FortService.passwordKey) ?? '';
    var text = log.join('\n\n');
    if (pass.length > 3) text = text.replaceAll(pass, '***');
    if (mounted) {
      setState(() {
        _busy = false;
        _result = lines.join('\n');
        _log = text;
      });
    }
  }

  Future<void> _pickVehicles() async {
    if (_objects == null) {
      await _check();
      if (_objects == null || !mounted) return;
    }
    final chosen = {for (final v in s.fortVehicles) v.id};
    final res = await showDialog<Set<String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text('Техника (${_objects!.length})'),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(shrinkWrap: true, children: [
              for (final o in _objects!)
                CheckboxListTile(
                  value: chosen.contains(o.id),
                  title: Text(o.name),
                  onChanged: (v) => set(() => v == true ? chosen.add(o.id) : chosen.remove(o.id)),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => set(() => chosen.addAll(_objects!.map((e) => e.id))), child: const Text('Все')),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(ctx, chosen), child: const Text('OK')),
          ],
        ),
      ),
    );
    if (res == null) return;
    final old = {for (final v in s.fortVehicles) v.id: v};
    var k = 0;
    s.fortVehicles = [
      for (final o in _objects!)
        if (res.contains(o.id)) old[o.id] ?? FortVehicle(o.id, o.name, fortColors[(s.fortVehicles.length + k++) % fortColors.length]),
    ];
    await _save();
  }

  void _set(VoidCallback f) {
    setState(f);
    s.save();
    FortService.instance.reconfigure();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Fort Monitor')),
      body: ListView(padding: const EdgeInsets.fromLTRB(14, 6, 14, 32), children: [
        _switch('Интеграция с Fort Monitor', 'Техника на карте, треки, стоянки, геозоны. Только чтение данных', s.fortEnabled,
            (v) => _set(() => s.fortEnabled = v)),
        if (s.fortEnabled) ...[
          const SectionHeader('Подключение', icon: Icons.link),
          TextField(
            controller: _url,
            decoration: const InputDecoration(labelText: 'Адрес сервера', helperText: 'Можно вставить ссылку из браузера'),
            onEditingComplete: _save,
          ),
          const SizedBox(height: 10),
          TextField(controller: _login, decoration: const InputDecoration(labelText: 'Логин'), onEditingComplete: _save),
          const SizedBox(height: 10),
          TextField(
            controller: _pass,
            obscureText: true,
            decoration: InputDecoration(
              labelText: 'Пароль',
              helperText: _hasPass ? 'Пароль сохранён в защищённом хранилище. Введите новый, чтобы заменить' : null,
            ),
            onEditingComplete: _save,
          ),
          _switch('Время сервера в UTC', 'Выключите, если треки сдвинуты на несколько часов', s.fortUtc,
              (v) => _set(() => s.fortUtc = v)),
          const SizedBox(height: 6),
          FilledButton.icon(
            onPressed: _busy ? null : _check,
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.network_check),
            label: const Text('Сохранить и проверить связь'),
          ),
          if (_result != null)
            AgroBox(
              margin: const EdgeInsets.only(top: 10),
              title: 'Результат',
              icon: Icons.fact_check,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                SelectableText(_result!),
                if ((_log ?? '').isNotEmpty)
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text('Ответы сервера (для диагностики)'),
                    children: [SelectableText(_log!, style: const TextStyle(fontSize: 11, fontFamily: 'monospace'))],
                  ),
              ]),
            ),
          const SectionHeader('Техника', icon: Icons.local_shipping),
          for (final v in s.fortVehicles)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: GestureDetector(
                onTap: () => _set(() => v.color = fortColors[(fortColors.indexOf(v.color) + 1) % fortColors.length]),
                child: CircleAvatar(backgroundColor: Color(v.color), child: const Icon(Icons.local_shipping, color: Colors.white, size: 20)),
              ),
              title: Text(v.name),
              subtitle: const Text('Нажмите на значок — сменить цвет'),
            ),
          OutlinedButton.icon(
            onPressed: _busy ? null : _pickVehicles,
            icon: const Icon(Icons.checklist),
            label: Text(s.fortVehicles.isEmpty ? 'Выбрать технику' : 'Изменить список техники'),
          ),
          const SectionHeader('Карта', icon: Icons.map_outlined),
          _switch('Показывать технику на карте', 'Положение и скорость, обновляются автоматически', s.fortShowOnMap,
              (v) => _set(() => s.fortShowOnMap = v)),
          if (s.fortShowOnMap) ...[
            Text('Обновлять каждые ${s.fortRefreshSec} с'),
            Slider(
              value: s.fortRefreshSec.toDouble(),
              min: 15,
              max: 300,
              divisions: 19,
              label: '${s.fortRefreshSec} с',
              onChanged: (v) => setState(() => s.fortRefreshSec = v.round()),
              onChangeEnd: (_) => _set(() {}),
            ),
          ],
          _switch('Показывать геозоны Fort Monitor', null, s.fortShowZones, (v) => _set(() => s.fortShowZones = v)),
          const SectionHeader('Уведомления', icon: Icons.notifications_active),
          _switch('Уведомлять о технике', 'Пока приложение открыто или свёрнуто: выезд с поля, долгая стоянка', s.fortAlerts,
              (v) async {
            _set(() => s.fortAlerts = v);
            if (v) await NativeBridge.notifyPermission();
          }),
          if (s.fortAlerts) ...[
            _switch('Выезд с поля и переезд на другое поле', null, s.fortAlertLeave, (v) => _set(() => s.fortAlertLeave = v)),
            Text(s.fortAlertStopMin == 0 ? 'Долгая стоянка: не следить' : 'Стоянка дольше ${s.fortAlertStopMin} мин'),
            Slider(
              value: s.fortAlertStopMin.toDouble(),
              min: 0,
              max: 120,
              divisions: 24,
              label: s.fortAlertStopMin == 0 ? 'выкл' : '${s.fortAlertStopMin} мин',
              onChanged: (v) => setState(() => s.fortAlertStopMin = v.round()),
              onChangeEnd: (_) => _set(() {}),
            ),
            _hint('Проверка идёт с периодом обновления техники. Границы полей берутся из замеров текущего сезона.'),
          ],
          const SectionHeader('Треки', icon: Icons.route),
          Text('Стоянка — остановка дольше ${s.fortStopMinutes} мин'),
          Slider(
            value: s.fortStopMinutes.toDouble(),
            min: 1,
            max: 60,
            divisions: 59,
            label: '${s.fortStopMinutes} мин',
            onChanged: (v) => setState(() => s.fortStopMinutes = v.round()),
            onChangeEnd: (_) => _set(() {}),
          ),
          _hint('Треки по датам и расчёт обработанной площади: «Инструменты» → «Fort Monitor» '
              'или нажмите на технику на карте.'),
        ],
      ]),
    );
  }
}


// ---------------- Калибровка ----------------
class _CalibPage extends StatefulWidget {
  final AppSettings settings;
  const _CalibPage({required this.settings});

  @override
  State<_CalibPage> createState() => _CalibPageState();
}

class _CalibPageState extends State<_CalibPage> with SafeSetState {
  AppSettings get s => widget.settings;
  late final _e = TextEditingController(text: s.gpsCalibE.toStringAsFixed(2));
  late final _n = TextEditingController(text: s.gpsCalibN.toStringAsFixed(2));

  String _m(double v) => '${v >= 0 ? '+' : '−'}${v.abs().toStringAsFixed(2)} м';

  Future<void> _save() async {
    await s.save();
    setState(() {
      _e.text = s.gpsCalibE.toStringAsFixed(2);
      _n.text = s.gpsCalibN.toStringAsFixed(2);
    });
  }

  /// Выбор эталонной точки: ввод координат, метка или центр карты.
  Future<LatLng?> _pickKnown() async {
    final how = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(title: const Text('Где эталонная точка?'), children: [
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, 'coords'),
          child: const ListTile(
              leading: Icon(Icons.pin_drop),
              title: Text('Ввести координаты'),
              subtitle: Text('Межевой знак, пункт ГГС, угол из акта')),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, 'poi'),
          child: const ListTile(leading: Icon(Icons.place_outlined), title: Text('Выбрать сохранённую метку')),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, 'center'),
          child: ListTile(
              leading: const Icon(Icons.center_focus_strong),
              title: const Text('Центр карты сейчас'),
              subtitle: Text(fmtCoord(AppBus.mapCenter, 0))),
        ),
      ]),
    );
    if (!mounted || how == null) return null;
    switch (how) {
      case 'center':
        return AppBus.mapCenter;
      case 'poi':
        final pois = (await FieldStore.load()).where((e) => e.type == MeasureType.poi).toList();
        if (!mounted) return null;
        if (pois.isEmpty) {
          toast(context, 'Сохранённых меток нет');
          return null;
        }
        final r = await showDialog<FieldRecord>(
          context: context,
          builder: (ctx) => SimpleDialog(title: const Text('Метка'), children: [
            for (final p in pois)
              SimpleDialogOption(onPressed: () => Navigator.pop(ctx, p), child: Text('${p.name} · ${fmtCoord(p.points.first, 0)}')),
          ]),
        );
        return r?.points.first;
      default:
        final c = TextEditingController();
        final txt = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Координаты точки (WGS84)'),
            content: TextField(
              controller: c,
              autofocus: true,
              decoration: const InputDecoration(hintText: '51.123456, 71.123456'),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
              FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
            ],
          ),
        );
        final ll = txt == null ? null : parseLatLng(txt);
        if (txt != null && ll == null && mounted) toast(context, 'Не удалось разобрать координаты');
        return ll;
    }
  }

  Future<void> _calibrate() async {
    final known = await _pickKnown();
    if (known == null || !mounted) return;
    final err = await PositionService.instance.ensurePermission();
    if (err != null) {
      if (mounted) toast(context, err);
      return;
    }
    if (!mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Встаньте точно на точку'),
        content: const Text('Держите телефон (или антенну приёмника) ровно над эталонной точкой и не двигайтесь '
            '30 секунд — приложение усреднит координаты.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Начать')),
        ],
      ),
    );
    if (go != true || !mounted) return;
    // меряем без текущей поправки
    final was = s.gpsCalibOn;
    s.gpsCalibOn = false;
    final r = await GpsAverageDialog.show(context, 30, 50);
    s.gpsCalibOn = was;
    if (r == null || !mounted) return;
    const d = Distance();
    final north = d(LatLng(r.point.latitude, known.longitude), known) * (known.latitude >= r.point.latitude ? 1 : -1);
    final east = d(LatLng(known.latitude, r.point.longitude), known) * (known.longitude >= r.point.longitude ? 1 : -1);
    final total = d(r.point, known);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Результат калибровки'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          InfoRow('Ошибка GPS', '${total.toStringAsFixed(2)} м'),
          InfoRow('Поправка на восток', _m(east)),
          InfoRow('Поправка на север', _m(north)),
          InfoRow('Точность замера', '±${r.accuracy.toStringAsFixed(2)} м (${r.samples} зам.)'),
          if (total > 30)
            Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Расхождение больше 30 м — проверьте, правильно ли выбрана точка.',
                  style: TextStyle(color: Agro.of(context).warn)),
            ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Не применять')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Применить')),
        ],
      ),
    );
    if (ok != true) return;
    s
      ..gpsCalibE = east
      ..gpsCalibN = north
      ..gpsCalibOn = true;
    await _save();
    if (mounted) toast(context, 'Поправка GPS применена');
  }

  String _layerName(String k) {
    if (k.startsWith('base')) {
      final i = int.tryParse(k.substring(4)) ?? 0;
      return 'Подложка: ${i >= 0 && i < _baseNames.length ? _baseNames[i] : k}';
    }
    if (k.startsWith('cad1')) return 'Кадастр НСПД';
    if (k.startsWith('cad2')) return 'Кадастр ЕГКН ${k.contains('_') ? '(район ${k.split('_').last})' : ''}';
    if (k.startsWith('custom')) {
      final i = int.tryParse(k.substring(6)) ?? -1;
      return 'Свой слой: ${i >= 0 && i < s.customLayers.length ? s.customLayers[i].name : k}';
    }
    return k;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Калибровка')),
      body: ListView(padding: const EdgeInsets.fromLTRB(14, 6, 14, 32), children: [
        const SectionHeader('Поправка GPS', icon: Icons.gps_fixed),
        _hint('Если GPS стабильно смещён (часто у приёмников без RTK и в старых системах координат), '
            'встаньте на точку с известными координатами — приложение вычислит поправку и будет '
            'применять её ко всем координатам: телефона, Bluetooth- и Wi-Fi-приёмника.'),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Применять поправку'),
          subtitle: Text('Восток ${_m(s.gpsCalibE)}, север ${_m(s.gpsCalibN)}'),
          value: s.gpsCalibOn,
          onChanged: (v) {
            s.gpsCalibOn = v;
            _save();
          },
        ),
        FilledButton.icon(
          onPressed: _calibrate,
          icon: const Icon(Icons.my_location),
          label: const Text('Калибровать по известной точке'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () {
            Navigator.popUntil(context, (r) => r.isFirst);
            AppBus.tab.value = 0;
            AppBus.calibrateGps.value++;
          },
          icon: const Icon(Icons.open_with),
          label: const Text('Перетащить точку GPS на карте'),
        ),
        _hint('Встаньте на заметный ориентир (угол поля, столб, перекрёсток) и перетащите свою точку на него на снимке. '
            'Сначала откалибруйте сам снимок — иначе поправка подстроится под его ошибку.'),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _e,
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              decoration: const InputDecoration(labelText: 'Восток, м'),
              onSubmitted: (v) {
                s.gpsCalibE = double.tryParse(v.replaceAll(',', '.')) ?? s.gpsCalibE;
                _save();
              },
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _n,
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              decoration: const InputDecoration(labelText: 'Север, м'),
              onSubmitted: (v) {
                s.gpsCalibN = double.tryParse(v.replaceAll(',', '.')) ?? s.gpsCalibN;
                _save();
              },
            ),
          ),
        ]),
        TextButton(
          onPressed: () {
            s
              ..gpsCalibE = 0
              ..gpsCalibN = 0
              ..gpsCalibOn = false;
            _save();
          },
          child: const Text('Сбросить поправку GPS'),
        ),
        const SectionHeader('Положение снимков и кадастра', icon: Icons.open_with),
        _hint('Спутниковые снимки и кадастровые слои часто сдвинуты на 1–10 м. Совместите снимок с вашими '
            'GPS-точками или полями — сдвиг запомнится отдельно для каждой подложки и кадастра.'),
        FilledButton.icon(
          onPressed: () {
            Navigator.popUntil(context, (r) => r.isFirst);
            AppBus.tab.value = 0;
            AppBus.calibrateLayers.value++;
          },
          icon: const Icon(Icons.map_outlined),
          label: const Text('Калибровать на карте'),
        ),
        const SizedBox(height: 6),
        if (s.layerOffsets.isEmpty) _hint('Пока ни один слой не сдвинут.'),
        for (final e in s.layerOffsets.entries.toList())
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.layers_outlined),
            title: Text(_layerName(e.key)),
            subtitle: Text('Восток ${_m(e.value[0])}, север ${_m(e.value[1])}'),
            trailing: IconButton(
              tooltip: 'Сбросить',
              icon: const Icon(Icons.restart_alt),
              onPressed: () {
                s.layerOffsets.remove(e.key);
                _save();
              },
            ),
          ),
        const SectionHeader('Компас', icon: Icons.explore),
        OutlinedButton.icon(
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => _CompassPage(settings: s))),
          icon: const Icon(Icons.explore),
          label: const Text('Калибровка компаса'),
        ),
      ]),
    );
  }
}

const _baseNames = [
  'Схема OSM', 'Спутник Esri', 'Гибрид Esri', 'Рельеф', 'Яндекс схема', 'Яндекс спутник',
  'Яндекс гибрид', '2ГИС', 'Google спутник', 'Google гибрид', 'Bing спутник',
];

/// Отчёт об ошибке: журнал работы программы без паролей и ключей.
class _ReportPage extends StatelessWidget {
  final AppSettings settings;
  const _ReportPage({required this.settings});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Отчёт об ошибке')),
        body: AgroBackground(
          child: ListView(padding: const EdgeInsets.all(14), children: [
            AgroBox(
              title: 'Что попадёт в отчёт',
              icon: Icons.bug_report_outlined,
              child: Text('Ваше описание, версия программы и системы, число записей, основные настройки '
                  '(без паролей, ключей и токенов) и последние 300 событий и ошибок программы.\n\n'
                  'На телефоне отчёт откроется в «Поделиться» — отправьте его в WhatsApp, Telegram или почтой. '
                  'На компьютере файл сохранится в «Документы\\FieldMeasure», а текст скопируется в буфер обмена.',
                  style: TextStyle(color: Agro.of(context).muted)),
            ),
            FilledButton.icon(
              onPressed: () => AppLog.sendReport(context, settings),
              icon: const Icon(Icons.send),
              label: const Text('Собрать отчёт'),
            ),
          ]),
        ),
      );
}
