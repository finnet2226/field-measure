import 'screens/farm_updates.dart';
import 'dart:async';

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import 'app_bus.dart';
import 'agro/fires.dart';
import 'agro/weather_alerts.dart';
import 'cadastre/cad_watch.dart';
import 'data/app_log.dart';
import 'data/cloud.dart';
import 'data/device_state.dart';
import 'data/farm_bridge.dart';
import 'data/sync.dart';
import 'data/secure.dart';
import 'data/storage.dart';
import 'fort/fort_service.dart';
import 'gps/position.dart';
import 'map/tiles.dart';
import 'screens/agro/agro_screen.dart';
import 'screens/agro/field_card_screen.dart';
import 'screens/fields_screen.dart';
import 'screens/onboarding_screen.dart';
import 'screens/lock_screen.dart';
import 'screens/map_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/tools_screen.dart';
import 'screens/update_screen.dart';
import 'ui/file_drop.dart';
import 'ui/sun.dart';
import 'ui/theme.dart';
import 'ui/window_state.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  AppLog.install();
  await WindowState.instance.init();
  await TileCache.init();
  final settings = await AppSettings.load();
  if (settings.deviceName.trim().isNotEmpty) FieldStore.device = settings.deviceName.trim();
  PositionService.instance.settings = settings;
  FortService.instance.settings = settings;
  FortService.instance.reconfigure();
  AppBus.dataChanged.addListener(FortService.instance.fieldsChanged);
  final locked = settings.lockEnabled && await Secure.hasPin();
  runApp(FieldMeasureApp(settings: settings, locked: locked));
  // контроль кадастра — в фоне, через 15 с после запуска
  Future.delayed(const Duration(seconds: 15), () => autoCheckCadastre(settings).catchError((_) {}));
  // опасная погода, пожары, облачная копия — через 25 с после запуска и затем каждые 3 часа
  // фоновые задачи учитывают сеть и зарядку (Настройки → Облако → Фоновые задачи)
  Future<void> background() async {
    final (online, unmetered) = await DeviceState.net();
    if (!online) return;
    final charging = await DeviceState.charging();
    final heavyOk = (!settings.bgWifiOnly || unmetered) && (!settings.bgChargingOnly || charging);
    // предупреждения важны: по настройке идут и по мобильной сети
    final alertsOk = heavyOk || settings.bgAlertsAnyNet;
    if (alertsOk) {
      try {
        final fields = (await FieldStore.load())
            .where((f) => f.type == MeasureType.area && !f.isStrip && !f.archived && f.season == settings.currentSeason)
            .toList();
        await checkWeatherAlerts(settings, fields).catchError((_) => 0);
        await checkFires(settings, fields).catchError((_) => 0);
      } catch (e) {
        AppLog.add('bg', '$e');
      }
    }
    if (heavyOk) await Cloud.autoBackup(settings);
  }

  SyncService.instance.init(settings);
  FarmUpdates.start();
  FarmBridge.start(); // «Открыть в Замер поля» из «Учёта хозяйства» (Windows)

  Future.delayed(const Duration(seconds: 25), background);
  Timer.periodic(const Duration(hours: 3), (_) => background());
}

class FieldMeasureApp extends StatefulWidget {
  final AppSettings settings;
  final bool locked;
  const FieldMeasureApp({super.key, required this.settings, required this.locked});

  @override
  State<FieldMeasureApp> createState() => _FieldMeasureAppState();
}

class _FieldMeasureAppState extends State<FieldMeasureApp> {
  late bool _locked = widget.locked;
  bool _splash = true;
  Timer? _sunTimer;
  bool _day = true;

  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _splash = false);
    });
    _day = _isDay();
    _initSunPlace();
    // тема «по солнцу»: проверка раз в 5 минут, перестройка только при смене дня и ночи
    _sunTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      final d = _isDay();
      if (d != _day && mounted) setState(() => _day = d);
    });
  }

  @override
  void dispose() {
    _sunTimer?.cancel();
    super.dispose();
  }

  bool _isDay() {
    final s = widget.settings;
    final hasPlace = s.sunLat != 0 || s.sunLon != 0;
    if (!hasPlace) {
      final h = DateTime.now().hour;
      return h >= 7 && h < 19;
    }
    return isDaylight(DateTime.now(), s.sunLat, s.sunLon);
  }

  /// Место для расчёта восхода и заката — центр полей (без запроса GPS).
  Future<void> _initSunPlace() async {
    final s = widget.settings;
    try {
      final f = (await FieldStore.load()).where((e) => e.points.isNotEmpty && !e.archived).toList();
      if (f.isEmpty) return;
      final c = f.first.center;
      if ((c.latitude - s.sunLat).abs() > 0.5 || (c.longitude - s.sunLon).abs() > 0.5) {
        s.sunLat = c.latitude;
        s.sunLon = c.longitude;
        await s.save();
      }
      final d = _isDay();
      if (d != _day && mounted) setState(() => _day = d);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    return ValueListenableBuilder<int>(
      valueListenable: AppSettings.appearance,
      builder: (context, _, __) {
        final large = s.largeUi || s.cabMode;
        final light = buildTheme(s.themeMode == 3 ? AgroStyle.sun : AgroStyle.field, large: large);
        final dark = (s.themeMode == 4 || s.themeMode == 5) ? buildNightTheme(large: large) : buildTheme(AgroStyle.glass, large: large);
        final mode = switch (s.themeMode) {
          1 || 3 => ThemeMode.light,
          2 || 4 => ThemeMode.dark,
          5 => _day ? ThemeMode.light : ThemeMode.dark,
          _ => ThemeMode.system,
        };
        return MaterialApp(
          title: 'Замер полей',
          debugShowCheckedModeBanner: false,
          theme: light,
          darkTheme: dark,
          themeMode: mode,
          themeAnimationDuration: const Duration(milliseconds: 180),
          builder: (context, child) {
            final k = s.textScale.clamp(0.8, 1.6).toDouble() * (s.cabMode ? 1.25 : (s.largeUi ? 1.2 : 1.0));
            if ((k - 1).abs() < 0.01) return child!;
            final mq = MediaQuery.of(context);
            return MediaQuery(
              data: mq.copyWith(textScaler: TextScaler.linear(mq.textScaler.scale(1) * k)),
              child: child!,
            );
          },
          home: AnimatedSwitcher(
            duration: const Duration(milliseconds: 250),
            child: _splash
                ? const SplashScreen(key: ValueKey('splash'))
                : _locked
                    ? LockScreen(key: const ValueKey('lock'), settings: s, onUnlocked: () => setState(() => _locked = false))
                    : !s.onboardingDone
                        ? OnboardingScreen(
                            key: const ValueKey('intro'),
                            onDone: () async {
                              s.onboardingDone = true;
                              await s.save();
                            })
                        : HomeShell(key: const ValueKey('home'), settings: s),
          ),
        );
      },
    );
  }
}

/// Заставка с логотипом.
class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Brand.deep,
        body: Center(
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: .7, end: 1),
            duration: const Duration(milliseconds: 700),
            curve: Curves.easeOutBack,
            builder: (_, v, child) => Opacity(opacity: v.clamp(0, 1).toDouble(), child: Transform.scale(scale: v, child: child)),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ClipRRect(borderRadius: BorderRadius.circular(32), child: Image.asset('assets/logo_round.png', width: 170)),
              const SizedBox(height: 22),
              const Text('ЗАМЕР ПОЛЕЙ',
                  style: TextStyle(color: Colors.white, fontSize: 26, letterSpacing: 6, fontWeight: FontWeight.w800)),
              const SizedBox(height: 6),
              Container(width: 120, height: 4, color: Brand.gold),
              const SizedBox(height: 10),
              const Text('площадь · кадастр · GPS', style: TextStyle(color: Color(0xFFD3ECD2), letterSpacing: 1.5)),
              const SizedBox(height: 40),
              const Text('Разработано К(Ф)Х Осёнов',
                  style: TextStyle(color: Brand.goldLight, fontSize: 14, fontWeight: FontWeight.w600, letterSpacing: .5)),
            ]),
          ),
        ),
      );
}

/// Главный экран: вкладки внизу (телефон) или боковая панель (планшет, ПК).
/// На широком экране «Замеры» открываются рядом с картой: список слева, карта справа.
class HomeShell extends StatefulWidget {
  final AppSettings settings;
  const HomeShell({super.key, required this.settings});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  static const _all = <int, (IconData, IconData, String)>{
    0: (Icons.map_outlined, Icons.map, 'Карта'),
    1: (Icons.grass_outlined, Icons.grass, 'Поля'),
    4: (Icons.eco_outlined, Icons.eco, 'Агро'),
    2: (Icons.handyman_outlined, Icons.handyman, 'Инструменты'),
    3: (Icons.settings_outlined, Icons.settings, 'Настройки'),
  };

  // вкладки строятся при первом открытии — быстрее запуск
  final Set<int> _built = {0};

  AppSettings get settings => widget.settings;

  @override
  void initState() {
    super.initState();
    FarmBridge.openField.addListener(_openRequested);
  }

  @override
  void dispose() {
    FarmBridge.openField.removeListener(_openRequested);
    super.dispose();
  }

  /// «Учёт хозяйства» попросил открыть поле: окно наверх, карточка поля (сезон — самый свежий).
  Future<void> _openRequested() async {
    final lineage = FarmBridge.openField.value;
    if (lineage == null || !mounted) return;
    if (Platform.isWindows) {
      try {
        await windowManager.show();
        await windowManager.focus();
      } catch (_) {}
    }
    final all = (await FieldStore.load()).where((f) => f.lineage == lineage || f.id == lineage).toList()
      ..sort((a, b) => b.season.compareTo(a.season));
    if (all.isEmpty || !mounted) return;
    AppBus.tab.value = 1;
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => FieldCardScreen(settings: settings, field: all.first)));
  }

  Widget _lazy(int i, Widget Function() make) => _built.contains(i) ? make() : const SizedBox.shrink();

  @override
  Widget build(BuildContext context) {
    // порядок на экране: Карта, Замеры, [Агро], Инструменты, Настройки; номер вкладки (AppBus.tab) не меняется
    final order = [0, 1, if (settings.agroTab) 4, 2, 3];
    return ValueListenableBuilder<int>(
      valueListenable: AppBus.tab,
      builder: (context, tab, _) {
        if (!order.contains(tab)) {
          WidgetsBinding.instance.addPostFrameCallback((_) => AppBus.tab.value = 0);
          tab = 0;
        }
        _built.add(tab);
        final sel = order.indexOf(tab);
        final width = MediaQuery.of(context).size.width;
        final wide = width >= 840;
        final split = width >= 1100; // список замеров рядом с картой
        AppBus.split = split;
        final listBeside = split && tab == 1;
        final body = IndexedStack(index: listBeside ? 0 : tab, children: [
          MapScreen(settings: settings),
          split ? const SizedBox.shrink() : _lazy(1, () => FieldsScreen(settings: settings)),
          _lazy(2, () => ToolsScreen(settings: settings)),
          _lazy(3, () => SettingsScreen(settings: settings)),
          settings.agroTab ? _lazy(4, () => AgroScreen(settings: settings)) : const SizedBox.shrink(),
        ]);
        return UpdateWatcher(
          settings: settings,
          child: FileDropZone(
            settings: settings,
            child: PopScope(
            canPop: tab == 0,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) AppBus.tab.value = 0;
            },
            child: wide
                ? Scaffold(
                    body: Row(children: [
                      NavigationRail(
                        selectedIndex: sel,
                        onDestinationSelected: (i) => AppBus.tab.value = order[i],
                        labelType: NavigationRailLabelType.all,
                        leading: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: Image.asset('assets/logo_round.png', width: 44),
                          ),
                        ),
                        destinations: [
                          for (final i in order)
                            NavigationRailDestination(
                              icon: Icon(_all[i]!.$1),
                              selectedIcon: Icon(_all[i]!.$2),
                              label: Text(_all[i]!.$3),
                            ),
                        ],
                      ),
                      const VerticalDivider(width: 1),
                      // список замеров слева (остаётся в памяти, пока открыт)
                      if (split && _built.contains(1))
                        Offstage(
                          offstage: !listBeside,
                          child: SizedBox(width: (width * .32).clamp(360.0, 480.0).toDouble(), child: FieldsScreen(settings: settings)),
                        ),
                      if (listBeside) const VerticalDivider(width: 1),
                      Expanded(child: body),
                    ]),
                  )
                : Scaffold(
                    body: body,
                    bottomNavigationBar: NavigationBar(
                      selectedIndex: sel,
                      onDestinationSelected: (i) => AppBus.tab.value = order[i],
                      animationDuration: const Duration(milliseconds: 250),
                      labelBehavior: order.length > 4
                          ? NavigationDestinationLabelBehavior.onlyShowSelected
                          : NavigationDestinationLabelBehavior.alwaysShow,
                      destinations: [
                        for (final i in order)
                          NavigationDestination(icon: Icon(_all[i]!.$1), selectedIcon: Icon(_all[i]!.$2), label: _all[i]!.$3),
                      ],
                    ),
                  ),
            ),
          ),
        );
      },
    );
  }
}
