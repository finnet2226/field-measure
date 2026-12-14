import 'package:flutter/material.dart';

import '../app_bus.dart';
import '../data/storage.dart';
import '../ui/widgets.dart';
import 'agro_guide_screen.dart';
import 'cadastre_screens.dart';
import 'cad_watch_screen.dart';
import 'fort_screen.dart';
import 'fort_time_screen.dart';
import 'navigate_screen.dart';
import 'overlaps_screen.dart';
import 'rotation_screen.dart';
import 'slope_screen.dart';
import 'tracker_screen.dart';
import 'trash_screen.dart';

/// Вкладка «Инструменты»: всё, что не рисование на карте.
class ToolsScreen extends StatelessWidget {
  final AppSettings settings;
  const ToolsScreen({super.key, required this.settings});

  @override
  Widget build(BuildContext context) {
    final s = settings;
    void open(Widget w) => Navigator.push(context, MaterialPageRoute(builder: (_) => w));
    final width = MediaQuery.of(context).size.width;
    final cols = width > 900 ? 4 : (width > 560 ? 3 : 2);

    Widget grid(List<Widget> tiles) => GridView.count(
          crossAxisCount: cols,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: s.largeUi ? .9 : 1.05,
          children: tiles,
        );

    return Scaffold(
      appBar: AppBar(title: const Text('Инструменты')),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(14), children: [
          const SectionHeader('В поле', icon: Icons.agriculture),
          grid([
            if (s.agroGuide)
              ToolTile(
                icon: Icons.alt_route,
                title: 'Агроуказатель',
                subtitle: 'Параллельное вождение AB и учёт обработанной площади',
                onTap: () => open(AgroGuideScreen(settings: s)),
              ),
            if (s.fortEnabled)
              ToolTile(
                icon: Icons.local_shipping,
                title: 'Fort Monitor',
                subtitle: 'Техника онлайн, треки, обработанная площадь',
                onTap: () => open(FortScreen(settings: s)),
              ),
            if (s.fortEnabled)
              ToolTile(
                icon: Icons.schedule,
                title: 'Время техники',
                subtitle: 'Работа, переезды, простои, табель в Excel',
                onTap: () => open(FortTimeScreen(settings: s)),
              ),
            ToolTile(
              icon: Icons.route,
              title: 'Треки техники',
              subtitle: 'Фоновая запись пробега и отчёт по дням',
              onTap: () => open(TrackerScreen(settings: s)),
            ),
            ToolTile(
              icon: Icons.explore,
              title: 'Компас',
              subtitle: 'Направление, координаты, скорость',
              onTap: () => open(NavigateScreen(settings: s)),
            ),
          ]),
          const SectionHeader('Поля', icon: Icons.grass),
          grid([
            if (!s.agroTab || !s.agroRotation)
              ToolTile(
                icon: Icons.autorenew,
                title: 'Севооборот',
                subtitle: 'План, оценка предшественников, рекомендации',
                onTap: () => open(RotationScreen(settings: s)),
              ),
            ToolTile(
              icon: Icons.terrain,
              title: 'Уклоны и склоны',
              subtitle: 'Карта уклонов и экспозиции поля, перепад высот',
              onTap: () => open(SlopeScreen(settings: s)),
            ),
            ToolTile(
              icon: Icons.layers_outlined,
              title: 'Наложения полей',
              subtitle: 'Где поля заходят друг на друга',
              onTap: () => open(OverlapsScreen(settings: s)),
            ),
            ToolTile(
              icon: Icons.delete_outline,
              title: 'Корзина',
              subtitle: 'Удалённые замеры за 30 дней',
              onTap: () => open(TrashScreen(settings: s)),
            ),
          ]),
          ...[
            const SectionHeader('Кадастр', icon: Icons.account_balance),
            grid([
              if (s.cadastreSearch)
              ToolTile(
                icon: Icons.travel_explore,
                title: 'Участок по номеру',
                subtitle: 'Поиск в НСПД, контур, сравнение с полем',
                onTap: () async {
                  final saved = await FieldStore.load();
                  if (!context.mounted) return;
                  open(CadastreSearchScreen(settings: s, saved: saved));
                },
              ),
              ToolTile(
                icon: Icons.verified_user,
                title: 'Контроль кадастра',
                subtitle: 'Уведомления об изменениях участков под полями',
                onTap: () => open(CadWatchScreen(settings: s)),
              ),
            ]),
          ],
          const SizedBox(height: 10),
          AgroBox(
            title: 'Подсказка',
            icon: Icons.lightbulb_outline,
            child: const Text(
              'Загонки, поворотная полоса, профиль высот, навигация к полю и разрезание — '
              'в карточке поля: «Замеры» → нажмите на поле → ⋮ → «Карточка».',
              style: TextStyle(fontSize: 13),
            ),
            onTap: () => AppBus.tab.value = 1,
          ),
        ]),
      ),
    );
  }
}
