import 'package:flutter/material.dart';

import 'data/storage.dart';
import 'map/tiles.dart';
import 'screens/map_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await TileCache.init();
  final settings = await AppSettings.load();
  runApp(FieldMeasureApp(settings: settings));
}

class FieldMeasureApp extends StatelessWidget {
  final AppSettings settings;
  const FieldMeasureApp({super.key, required this.settings});

  ThemeData _theme(Brightness b) {
    final large = settings.largeUi;
    return ThemeData(
      colorSchemeSeed: const Color(0xFF2E7D32),
      brightness: b,
      useMaterial3: true,
      visualDensity: large ? const VisualDensity(horizontal: 1, vertical: 1) : VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      iconTheme: IconThemeData(size: large ? 30 : 24),
      floatingActionButtonTheme: large
          ? const FloatingActionButtonThemeData(sizeConstraints: BoxConstraints.tightFor(width: 68, height: 68))
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: AppSettings.appearance,
      builder: (context, _, __) => MaterialApp(
        title: 'Замер полей + Кадастр',
        debugShowCheckedModeBanner: false,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        themeMode: const [ThemeMode.system, ThemeMode.light, ThemeMode.dark][settings.themeMode.clamp(0, 2)],
        builder: (context, child) {
          if (!settings.largeUi) return child!;
          final mq = MediaQuery.of(context);
          return MediaQuery(
            data: mq.copyWith(textScaler: TextScaler.linear(mq.textScaler.scale(1) * 1.25)),
            child: child!,
          );
        },
        home: MapScreen(settings: settings),
      ),
    );
  }
}
