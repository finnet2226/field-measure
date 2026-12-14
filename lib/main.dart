import 'dart:async';

import 'package:flutter/material.dart';

import 'app_bus.dart';
import 'agro/fires.dart';
import 'agro/weather_alerts.dart';
import 'cadastre/cad_watch.dart';
import 'data/cloud.dart';
import 'data/secure.dart';
import 'data/storage.dart';
import 'fort/fort_service.dart';
import 'gps/position.dart';
import 'map/tiles.dart';
import 'screens/agro/agro_screen.dart';
import 'screens/fields_screen.dart';
import 'screens/onboarding_screen.dart';
import 'screens/lock_screen.dart';
import 'screens/map_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/tools_screen.dart';
import 'screens/update_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await TileCache.init();
  final settings = await AppSettings.load();
  PositionService.instance.settings = settings;
  FortService.instance.settings = settings;
  FortService.instance.reconfigure();
  AppBus.dataChanged.addListener(FortService.instance.fieldsChanged);
  final locked = settings.lockEnabled && await Secure.hasPin();
  runApp(FieldMeasureApp(settings: settings, locked: locked));
  // контроль кадастра — в фоне, через 15 с после запуска
  Future.delayed(const Duration(seconds: 15), () => autoCheckCadastre(settings).catchError((_) {}));
  // опасная погода, пожары, облачная копия — через 25 с после запуска и затем каждые 3 часа
  Future<void> background() async {
    try {
      final fields = (await FieldStore.load())
          .where((f) => f.type == MeasureType.area && !f.isStrip && !f.archived && f.season == settings.currentSeason)
          .toList();
      await checkWeatherAlerts(settings, fields).catchError((_) => 0);
      await checkFires(settings, fields).catchError((_) => 0);
    } catch (_) {}
    await Cloud.autoBackup(settings);
  }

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

  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(milliseconds: 1100), () {
      if (mounted) setState(() => _splash = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    return ValueListenableBuilder<int>(
      valueListenable: AppSettings.appearance,
      builder: (context, _, __) {
        final large = s.largeUi || s.cabMode;
        final light = buildTheme(s.themeMode == 3 ? AgroStyle.sun : AgroStyle.field, large: large);
        final dark = s.themeMode == 4 ? buildNightTheme(large: large) : buildTheme(AgroStyle.glass, large: large);
        final mode = switch (s.themeMode) {
          1 || 3 => ThemeMode.light,
          2 || 4 => ThemeMode.dark,
          _ => ThemeMode.system,
        };
        return MaterialApp(
          title: 'Замер полей',
          debugShowCheckedModeBanner: false,
          theme: light,
          darkTheme: dark,
          themeMode: mode,
          builder: (context, child) {
            if (!s.largeUi && !s.cabMode) return child!;
            final mq = MediaQuery.of(context);
            return MediaQuery(
              data: mq.copyWith(textScaler: TextScaler.linear(mq.textScaler.scale(1) * (s.cabMode ? 1.25 : 1.2))),
              child: child!,
            );
          },
          home: AnimatedSwitcher(
            duration: const Duration(milliseconds: 450),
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

/// Главный экран: вкладки внизу (телефон) или боковая панель (планшет, широкий экран).
class HomeShell extends StatelessWidget {
  final AppSettings settings;
  const HomeShell({super.key, required this.settings});

  static const _all = <int, (IconData, IconData, String)>{
    0: (Icons.map_outlined, Icons.map, 'Карта'),
    1: (Icons.grass_outlined, Icons.grass, 'Замеры'),
    4: (Icons.eco_outlined, Icons.eco, 'Агро'),
    2: (Icons.handyman_outlined, Icons.handyman, 'Инструменты'),
    3: (Icons.settings_outlined, Icons.settings, 'Настройки'),
  };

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
        final sel = order.indexOf(tab);
        final wide = MediaQuery.of(context).size.width >= 840;
        final body = IndexedStack(index: tab, children: [
          MapScreen(settings: settings),
          FieldsScreen(settings: settings),
          ToolsScreen(settings: settings),
          SettingsScreen(settings: settings),
          settings.agroTab ? AgroScreen(settings: settings) : const SizedBox.shrink(),
        ]);
        return UpdateWatcher(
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
                    Expanded(child: body),
                  ]),
                )
              : Scaffold(
                  body: body,
                  bottomNavigationBar: NavigationBar(
                    selectedIndex: sel,
                    onDestinationSelected: (i) => AppBus.tab.value = order[i],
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
        );
      },
    );
  }
}
