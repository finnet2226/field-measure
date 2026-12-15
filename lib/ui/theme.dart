import 'package:flutter/material.dart';

/// Фирменные цвета «Автовесов» (ИП К(Ф)Х Осёнов А.Н.).
/// Смысловые цвета — одинаковые во всех программах комплекса («Автовесы», «Учёт хозяйства», «Замер поля»):
/// зелёный — всё хорошо, жёлтый — внимание, красный — проблема, синий — к сведению.
class SemColors {
  static const ok = Color(0xFF2E9E5B);
  static const warn = Color(0xFFD9A21B);
  static const bad = Color(0xFFD64545);
  static const info = Color(0xFF2F7FD1);
}

class Brand {
  static const deep = Color(0xFF214537); // шапка
  static const green = Color(0xFF2E5A3C); // основная кнопка
  static const lime = Color(0xFF769D13); // рамки, акцент
  static const limeLight = Color(0xFFC9F26B); // акцент тёмной темы
  static const limeMid = Color(0xFF8FD94A);
  static const gold = Color(0xFFEAB819); // золотая полоса
  static const goldLight = Color(0xFFFFD447);
  static const paper = Color(0xFFF4F6EC); // фон светлой темы
  static const line = Color(0xFFDDE3CF);
  static const navSel = Color(0xFFE9F0D4);
  static const text = Color(0xFF1C2A22);
  static const muted = Color(0xFF56655B);
  static const bad = Color(0xFFB3261E);
  static const badLight = Color(0xFFFF8A80);
  static const warn = Color(0xFFFFCC66);
}

/// Режимы оформления.
enum AgroStyle { field, glass, sun }

/// Дополнительные цвета темы, доступные через Theme.of(context).extension<Agro>().
@immutable
class Agro extends ThemeExtension<Agro> {
  final AgroStyle style;
  final Color panel; // фон карточек/панелей
  final Color panelBorder;
  final Color topBar; // полоса сверху карточки
  final Color accent;
  final Color gold;
  final Color muted;
  final Color good;
  final Color bad;
  final Color mapPanel; // фон плавающих панелей на карте
  final Color onMapPanel;
  final Color warn; // предупреждения (текст), читаемый на фоне темы

  const Agro({
    required this.style,
    required this.panel,
    required this.panelBorder,
    required this.topBar,
    required this.accent,
    required this.gold,
    required this.muted,
    required this.good,
    required this.bad,
    required this.mapPanel,
    required this.onMapPanel,
    required this.warn,
  });

  bool get glass => style == AgroStyle.glass;

  static Agro of(BuildContext c) => Theme.of(c).extension<Agro>()!;

  @override
  Agro copyWith() => this;

  @override
  Agro lerp(covariant Agro? other, double t) => t < 0.5 ? this : (other ?? this);
}

ThemeData buildTheme(AgroStyle style, {bool large = false}) {
  final ext = switch (style) {
    AgroStyle.field => const Agro(
        style: AgroStyle.field,
        panel: Colors.white,
        panelBorder: Brand.line,
        topBar: Brand.lime,
        accent: Brand.green,
        gold: Color(0xFF8C6A00), // тёмное золото: текст читается на белом (контраст ≥ 4.5)
        muted: Brand.muted,
        good: Color(0xFF1E7B34),
        bad: Brand.bad,
        mapPanel: Color(0xF2FFFFFF),
        onMapPanel: Brand.text,
        warn: Color(0xFFA35200),
      ),
    AgroStyle.glass => const Agro(
        style: AgroStyle.glass,
        panel: Color(0xB8163F26),
        panelBorder: Color(0x4DDCFFBE),
        topBar: Color(0x80C9F26B),
        accent: Brand.limeLight,
        gold: Brand.goldLight,
        muted: Color(0xFFD3ECD2),
        good: Brand.limeLight,
        bad: Brand.badLight,
        mapPanel: Color(0xE6163F26),
        onMapPanel: Color(0xFFEEF7EC),
        warn: Color(0xFFFFB74D),
      ),
    AgroStyle.sun => const Agro(
        style: AgroStyle.sun,
        panel: Colors.white,
        panelBorder: Colors.black,
        topBar: Colors.black,
        accent: Color(0xFF0B3D1E),
        gold: Color(0xFF6B4F00),
        muted: Color(0xFF222222),
        good: Color(0xFF006B1F),
        bad: Color(0xFFB00000),
        mapPanel: Colors.white,
        onMapPanel: Colors.black,
        warn: Color(0xFF8A4000),
      ),
  };

  final dark = style == AgroStyle.glass;
  final scheme = switch (style) {
    AgroStyle.field => ColorScheme.fromSeed(
        seedColor: Brand.green,
        primary: Brand.green,
        secondary: Brand.lime,
        tertiary: Brand.gold,
        surface: Colors.white,
        error: Brand.bad,
      ),
    AgroStyle.glass => ColorScheme.fromSeed(
        seedColor: Brand.limeMid,
        brightness: Brightness.dark,
        primary: const Color(0xFFA6E36F),
        onPrimary: const Color(0xFF10240F),
        secondary: Brand.limeLight,
        tertiary: Brand.goldLight,
        surface: const Color(0xFF183F27),
        onSurface: const Color(0xFFEEF7EC),
        error: Brand.badLight,
      ),
    AgroStyle.sun => ColorScheme.fromSeed(
        seedColor: Colors.black,
        primary: const Color(0xFF0B3D1E),
        onPrimary: Colors.white,
        secondary: Colors.black,
        tertiary: const Color(0xFFFFD400),
        surface: Colors.white,
        onSurface: Colors.black,
        error: const Color(0xFFB00000),
      ),
  };

  final r = BorderRadius.circular(style == AgroStyle.glass ? 16 : 12);
  final sunBorder = style == AgroStyle.sun ? const BorderSide(color: Colors.black, width: 2) : BorderSide.none;
  final headerBg = switch (style) {
    AgroStyle.field => Brand.green,
    AgroStyle.glass => const Color(0xF0173A25),
    AgroStyle.sun => Colors.black,
  };
  final headerLine = switch (style) {
    AgroStyle.field => Brand.gold,
    AgroStyle.glass => const Color(0x80C9F26B),
    AgroStyle.sun => const Color(0xFFFFD400),
  };

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    brightness: dark ? Brightness.dark : Brightness.light,
    scaffoldBackgroundColor: switch (style) {
      AgroStyle.field => Brand.paper,
      AgroStyle.glass => const Color(0xFF15361F),
      AgroStyle.sun => Colors.white,
    },
    extensions: [ext],
    visualDensity: large ? const VisualDensity(horizontal: 1, vertical: 1) : VisualDensity.standard,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    iconTheme: IconThemeData(size: large ? 28 : 24),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
      TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
    }),
    appBarTheme: AppBarTheme(
      backgroundColor: headerBg,
      foregroundColor: Colors.white,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
          fontSize: large ? 22 : 19, fontWeight: FontWeight.w600, color: Colors.white, letterSpacing: .2),
      shape: Border(bottom: BorderSide(color: headerLine, width: style == AgroStyle.glass ? 1 : 4)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: switch (style) {
        AgroStyle.field => Colors.white,
        AgroStyle.glass => const Color(0xF2112E1B),
        AgroStyle.sun => Colors.white,
      },
      indicatorColor: switch (style) {
        AgroStyle.field => Brand.navSel,
        AgroStyle.glass => const Color(0x47C9F26B),
        AgroStyle.sun => const Color(0xFFFFD400),
      },
      height: large ? 76 : 66,
      labelTextStyle: WidgetStatePropertyAll(TextStyle(
          fontSize: large ? 13 : 12,
          fontWeight: FontWeight.w600,
          color: dark ? const Color(0xFFEEF7EC) : (style == AgroStyle.sun ? Colors.black : Brand.green))),
      iconTheme: WidgetStatePropertyAll(IconThemeData(
          size: large ? 30 : 26,
          color: dark ? const Color(0xFFEEF7EC) : (style == AgroStyle.sun ? Colors.black : Brand.green))),
    ),
    cardTheme: CardThemeData(
      color: ext.panel,
      elevation: 0,
      shape: RoundedRectangleBorder(
          borderRadius: r,
          side: style == AgroStyle.sun ? sunBorder : BorderSide(color: ext.panelBorder)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: dark ? const Color(0xFF1C4A2E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: r, side: style == AgroStyle.sun ? sunBorder : BorderSide.none),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: dark ? const Color(0xFF1A4429) : Colors.white,
      showDragHandle: true,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: dark ? const Color(0xFFA6E36F) : (style == AgroStyle.sun ? Colors.black : Brand.green),
        foregroundColor: dark ? const Color(0xFF10240F) : Colors.white,
        minimumSize: Size(64, large ? 54 : 46),
        textStyle: TextStyle(fontSize: large ? 17 : 15, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: dark ? const Color(0xFFEEF7EC) : (style == AgroStyle.sun ? Colors.black : Brand.green),
        side: BorderSide(
            color: dark ? const Color(0x7ADCFFBE) : (style == AgroStyle.sun ? Colors.black : Brand.lime),
            width: style == AgroStyle.sun ? 2 : 1),
        minimumSize: Size(64, large ? 54 : 46),
        textStyle: TextStyle(fontSize: large ? 16 : 14, fontWeight: FontWeight.w500),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: dark ? Brand.limeLight : (style == AgroStyle.sun ? Colors.black : Brand.green),
        minimumSize: Size(48, large ? 50 : 44),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: dark ? const Color(0xFFA6E36F) : (style == AgroStyle.sun ? Colors.black : Brand.green),
      foregroundColor: dark ? const Color(0xFF10240F) : Colors.white,
      sizeConstraints: large ? const BoxConstraints.tightFor(width: 68, height: 68) : null,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    chipTheme: ChipThemeData(
      selectedColor: dark ? const Color(0x59C9F26B) : (style == AgroStyle.sun ? const Color(0xFFFFD400) : Brand.navSel),
      side: BorderSide(
          color: dark ? const Color(0x7ADCFFBE) : (style == AgroStyle.sun ? Colors.black : Brand.lime),
          width: style == AgroStyle.sun ? 2 : 1),
      labelStyle: TextStyle(fontSize: large ? 15 : 13),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? const Color(0x6B0A1E12) : Colors.white,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(
            color: dark ? const Color(0x7ADCFFBE) : (style == AgroStyle.sun ? Colors.black : const Color(0xFF9AA88F)),
            width: style == AgroStyle.sun ? 2 : 1),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) =>
          s.contains(WidgetState.selected) ? (dark ? const Color(0xFF10240F) : Colors.white) : null),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected)
          ? (dark ? const Color(0xFFA6E36F) : (style == AgroStyle.sun ? Colors.black : Brand.lime))
          : null),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: dark ? Brand.limeLight : (style == AgroStyle.sun ? Colors.black : Brand.green),
    ),
    dividerTheme: DividerThemeData(color: ext.panelBorder),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: style == AgroStyle.sun ? Colors.black : Brand.deep,
      contentTextStyle: const TextStyle(color: Colors.white, fontSize: 15),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    textTheme: style == AgroStyle.sun
        ? Typography.blackMountainView.apply(bodyColor: Colors.black, displayColor: Colors.black, fontSizeFactor: 1.05)
        : null,
  );
}


/// Ночная тема для кабины: тёмный фон, тёплые приглушённые акценты (не слепят в темноте).
ThemeData buildNightTheme({bool large = false}) {
  final t = buildTheme(AgroStyle.glass, large: large);
  const ext = Agro(
    style: AgroStyle.glass,
    panel: Color(0xD90B130E),
    panelBorder: Color(0x40FFB74D),
    topBar: Color(0x80FFB74D),
    accent: Color(0xFFFFB74D),
    gold: Color(0xFFFFCA28),
    muted: Color(0xFFB8AE98),
    good: Color(0xFF9CCC65),
    bad: Color(0xFFEF9A9A),
    mapPanel: Color(0xEB080E0A),
    onMapPanel: Color(0xFFFFE6C8),
    warn: Color(0xFFFFB74D),
  );
  return t.copyWith(
    scaffoldBackgroundColor: const Color(0xFF050A07),
    colorScheme: t.colorScheme.copyWith(
      primary: const Color(0xFFFFB74D),
      onPrimary: const Color(0xFF1F1400),
      secondary: const Color(0xFFFFCA28),
      surface: const Color(0xFF0B140E),
      onSurface: const Color(0xFFFFE6C8),
    ),
    extensions: const [ext],
    appBarTheme: t.appBarTheme.copyWith(
      backgroundColor: const Color(0xFF0A120D),
      shape: const Border(bottom: BorderSide(color: Color(0x80FFB74D), width: 1)),
    ),
    navigationBarTheme: t.navigationBarTheme.copyWith(
      backgroundColor: const Color(0xFF070D09),
      indicatorColor: const Color(0x40FFB74D),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: const Color(0xFFFFB74D),
        foregroundColor: const Color(0xFF1F1400),
        minimumSize: Size(64, large ? 54 : 46),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    floatingActionButtonTheme: t.floatingActionButtonTheme.copyWith(
      backgroundColor: const Color(0xFFFFB74D),
      foregroundColor: const Color(0xFF1F1400),
    ),
  );
}


/// Палитры тем с фоном карточек — для проверки контраста (тест не даёт вернуть «белое на белом»).
List<(String, Agro, Color)> themePalettes() => [
      for (final st in AgroStyle.values) (st.name, buildTheme(st).extension<Agro>()!, buildTheme(st).scaffoldBackgroundColor),
      ('night', buildNightTheme().extension<Agro>()!, buildNightTheme().scaffoldBackgroundColor),
    ];
