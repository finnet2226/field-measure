import 'package:flutter/material.dart';

import 'app_bus.dart';
import 'data/secure.dart';
import 'data/storage.dart';
import 'fort/fort_service.dart';
import 'gps/position.dart';
import 'map/tiles.dart';
import 'screens/fields_screen.dart';
import 'screens/lock_screen.dart';
import 'screens/map_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/tools_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await TileCache.init();
  final settings = await AppSettings.load();
  PositionService.instance.settings = settings;
  FortService.instance.settings = settings;
  FortService.instance.reconfigure();
  final locked = settings.lockEnabled && await Secure.hasPin();
  runApp(FieldMeasureApp(settings: settings, locked: locked));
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
        final light = buildTheme(s.themeMode == 3 ? AgroStyle.sun : AgroStyle.field, large: s.largeUi);
        final dark = buildTheme(AgroStyle.glass, large: s.largeUi);
        final mode = switch (s.themeMode) {
          1 || 3 => ThemeMode.light,
          2 => ThemeMode.dark,
          _ => ThemeMode.system,
        };
        return MaterialApp(
          title: 'Замер полей',
          debugShowCheckedModeBanner: false,
          theme: light,
          darkTheme: dark,
          themeMode: mode,
          builder: (context, child) {
            if (!s.largeUi) return child!;
            final mq = MediaQuery.of(context);
            return MediaQuery(
              data: mq.copyWith(textScaler: TextScaler.linear(mq.textScaler.scale(1) * 1.2)),
              child: child!,
            );
          },
          home: AnimatedSwitcher(
            duration: const Duration(milliseconds: 450),
            child: _splash
                ? const SplashScreen(key: ValueKey('splash'))
                : _locked
                    ? LockScreen(key: const ValueKey('lock'), settings: s, onUnlocked: () => setState(() => _locked = false))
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

/// Главный экран с нижними вкладками.
class HomeShell extends StatelessWidget {
  final AppSettings settings;
  const HomeShell({super.key, required this.settings});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: AppBus.tab,
      builder: (context, tab, _) => PopScope(
        canPop: tab == 0,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) AppBus.tab.value = 0;
        },
        child: Scaffold(
          body: IndexedStack(index: tab, children: [
            MapScreen(settings: settings),
            FieldsScreen(settings: settings),
            ToolsScreen(settings: settings),
            SettingsScreen(settings: settings),
          ]),
          bottomNavigationBar: NavigationBar(
            selectedIndex: tab,
            onDestinationSelected: (i) => AppBus.tab.value = i,
            labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
            destinations: const [
              NavigationDestination(icon: Icon(Icons.map_outlined), selectedIcon: Icon(Icons.map), label: 'Карта'),
              NavigationDestination(icon: Icon(Icons.grass_outlined), selectedIcon: Icon(Icons.grass), label: 'Замеры'),
              NavigationDestination(icon: Icon(Icons.handyman_outlined), selectedIcon: Icon(Icons.handyman), label: 'Инструменты'),
              NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Настройки'),
            ],
          ),
        ),
      ),
    );
  }
}
