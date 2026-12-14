import 'package:flutter/material.dart';

import 'theme.dart';

/// Фон страницы: в «стеклянной» теме — фото поля с затемнением, иначе — цвет темы.
class AgroBackground extends StatelessWidget {
  final Widget child;
  const AgroBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    // «Солнце» — без фото: максимальный контраст на улице
    if (a.style == AgroStyle.sun) return child;
    return Stack(fit: StackFit.expand, children: [
      Image.asset('assets/bg.jpg', fit: BoxFit.cover, gaplessPlayback: true),
      // светлая тема: фото едва заметно, текст на нём не теряется
      Container(color: a.glass ? const Color(0x9E0A1E12) : Brand.paper.withValues(alpha: .93)),
      child,
    ]);
  }
}

/// Карточка-«коробка» как в «Автовесах»: белая/стеклянная, с полосой сверху.
class AgroBox extends StatelessWidget {
  final Widget child;
  final String? title;
  final IconData? icon;
  final Widget? trailing;
  final EdgeInsets padding;
  final EdgeInsets margin;
  final Color? topColor;
  final VoidCallback? onTap;

  const AgroBox({
    super.key,
    required this.child,
    this.title,
    this.icon,
    this.trailing,
    this.padding = const EdgeInsets.fromLTRB(14, 12, 14, 14),
    this.margin = const EdgeInsets.only(bottom: 12),
    this.topColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    final r = BorderRadius.circular(a.glass ? 16 : 12);
    final sun = a.style == AgroStyle.sun;
    final content = Padding(
      padding: padding,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        if (title != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(children: [
              if (icon != null) ...[
                IconBadge(icon!),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Text(title!,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
              ),
              if (trailing != null) trailing!,
            ]),
          ),
        child,
      ]),
    );
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: a.panel,
        borderRadius: r,
        border: Border.all(color: a.panelBorder, width: sun ? 2 : 1),
        boxShadow: a.glass ? const [BoxShadow(color: Color(0x47144620), blurRadius: 30, offset: Offset(0, 10))] : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Container(height: sun ? 4 : 3, color: topColor ?? a.topBar),
        onTap == null ? content : InkWell(onTap: onTap, child: content),
      ]),
    );
  }
}

/// Квадратный значок в рамке (как .kicon).
class IconBadge extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final double size;
  const IconBadge(this.icon, {super.key, this.color, this.size = 36});

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    final c = color ?? a.accent;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: c.withValues(alpha: .14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.withValues(alpha: .35)),
      ),
      child: Icon(icon, size: size * .55, color: c),
    );
  }
}

/// Плитка инструмента в сетке «Инструменты».
class ToolTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Color? color;
  const ToolTile({super.key, required this.icon, required this.title, required this.subtitle, required this.onTap, this.color});

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    return Material(
      color: a.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(a.glass ? 16 : 12),
        side: BorderSide(color: a.panelBorder, width: a.style == AgroStyle.sun ? 2 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            IconBadge(icon, color: color, size: 40),
            const SizedBox(height: 10),
            Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15), maxLines: 2),
            const SizedBox(height: 4),
            Expanded(
              child: Text(subtitle,
                  style: TextStyle(fontSize: 12, color: a.muted), maxLines: 3, overflow: TextOverflow.ellipsis),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Строка «название — значение».
class InfoRow extends StatelessWidget {
  final String label;
  final String value;
  final Color? color;
  const InfoRow(this.label, this.value, {super.key, this.color});

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: Text(label, style: TextStyle(color: a.muted))),
        const SizedBox(width: 12),
        Flexible(
          child: Text(value,
              textAlign: TextAlign.right, style: TextStyle(fontWeight: FontWeight.w600, color: color)),
        ),
      ]),
    );
  }
}

/// Заголовок раздела настроек.
class SectionHeader extends StatelessWidget {
  final String text;
  final IconData? icon;
  const SectionHeader(this.text, {super.key, this.icon});

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Row(children: [
        if (icon != null) ...[Icon(icon, size: 20, color: a.accent), const SizedBox(width: 8)],
        Text(text.toUpperCase(),
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, letterSpacing: 1.1, color: a.accent)),
        const SizedBox(width: 10),
        Expanded(child: Container(height: 2, color: a.gold.withValues(alpha: .6))),
      ]),
    );
  }
}

/// Анимированная смена текста (значения площади и т. п.).
class AnimatedValue extends StatelessWidget {
  final String text;
  final TextStyle? style;
  const AnimatedValue(this.text, {super.key, this.style});

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        transitionBuilder: (c, anim) => FadeTransition(
          opacity: anim,
          child: SlideTransition(
            position: Tween(begin: const Offset(0, .25), end: Offset.zero).animate(anim),
            child: c,
          ),
        ),
        child: Text(text, key: ValueKey(text), style: style),
      );
}

void toast(BuildContext context, String m, {int seconds = 4}) {
  final s = ScaffoldMessenger.maybeOf(context);
  if (s == null) return;
  s
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m), duration: Duration(seconds: seconds)));
}


/// Защита от обновления закрытого экрана: setState после долгой загрузки
/// (сеть, файлы) молча пропускается, если пользователь уже ушёл с экрана.
mixin SafeSetState<T extends StatefulWidget> on State<T> {
  @override
  void setState(VoidCallback fn) {
    if (mounted) super.setState(fn);
  }
}

/// Пустой экран: значок, пояснение и кнопка — что сделать дальше.
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? text;
  final String? action;
  final VoidCallback? onAction;
  final String? secondary;
  final VoidCallback? onSecondary;

  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.text,
    this.action,
    this.onAction,
    this.secondary,
    this.onSecondary,
  });

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(color: a.accent.withValues(alpha: .1), shape: BoxShape.circle),
              child: Icon(icon, size: 48, color: a.accent),
            ),
            const SizedBox(height: 14),
            Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            if (text != null) ...[
              const SizedBox(height: 6),
              Text(text!, textAlign: TextAlign.center, style: TextStyle(color: a.muted)),
            ],
            if (action != null) ...[
              const SizedBox(height: 18),
              FilledButton.icon(onPressed: onAction, icon: const Icon(Icons.add), label: Text(action!)),
            ],
            if (secondary != null) TextButton(onPressed: onSecondary, child: Text(secondary!)),
          ]),
        ),
      ),
    );
  }
}

