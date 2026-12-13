import 'package:flutter/material.dart';

import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Короткое обучение при первом запуске.
class OnboardingScreen extends StatefulWidget {
  final Future<void> Function() onDone;
  const OnboardingScreen({super.key, required this.onDone});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _Page {
  final IconData icon;
  final String title;
  final List<String> lines;
  const _Page(this.icon, this.title, this.lines);
}

const _pages = [
  _Page(Icons.agriculture, 'Замер полей', [
    'Площадь, периметр и расстояния — пальцем по спутниковому снимку или обходом по GPS.',
    'Кадастр Казахстана (ЕГКН) и России (НСПД) прямо на карте.',
    'Работает без интернета: скачайте снимки района заранее.',
  ]),
  _Page(Icons.touch_app, 'Карта', [
    'Режимы вверху: просмотр, рисование, GPS-обход, метки.',
    'Точку контура можно перетащить, долго нажать и тянуть, или выбрать и подвинуть стрелками.',
    'Нажмите на поле — откроется карточка: точки, разрезание, навигация, кадастр.',
    'Слои (подложка, кадастр, калибровка снимка) — кнопка слоёв справа вверху.',
  ]),
  _Page(Icons.grass, 'Замеры и сезоны', [
    'Все поля — во вкладке «Замеры»: группы, сезоны, архив, объединение и экспорт (KML, SHP, DXF, Excel).',
    'Скопируйте поля в новый сезон — история культур сохранится для севооборота.',
  ]),
  _Page(Icons.eco, 'Агро', [
    'Журнал работ, урожайность по зачётному весу, спутник NDVI с картами-заданиями, севооборот с рекомендациями и погода.',
    'Ненужные разделы и саму вкладку можно скрыть в Настройки → Агро.',
  ]),
  _Page(Icons.tune, 'Точность', [
    'Настройки → Калибровка: поправка GPS по известной точке или перетаскиванием на карте и сдвиг снимков/кадастра.',
    'Для работы в тракторе включите режим «Кабина»: крупные кнопки и ночная тема.',
  ]),
];

class _OnboardingScreenState extends State<OnboardingScreen> with SafeSetState {
  final _pc = PageController();
  int _i = 0;

  @override
  Widget build(BuildContext context) {
    final last = _i == _pages.length - 1;
    return Scaffold(
      backgroundColor: Brand.deep,
      body: SafeArea(
        child: Column(children: [
          Align(
            alignment: Alignment.topRight,
            child: TextButton(
              onPressed: widget.onDone,
              child: const Text('Пропустить', style: TextStyle(color: Brand.goldLight)),
            ),
          ),
          Expanded(
            child: PageView(
              controller: _pc,
              onPageChanged: (i) => setState(() => _i = i),
              children: [
                for (final p in _pages)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 28),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Container(
                        padding: const EdgeInsets.all(22),
                        decoration: BoxDecoration(color: Colors.white.withValues(alpha: .08), shape: BoxShape.circle),
                        child: Icon(p.icon, size: 72, color: Brand.goldLight),
                      ),
                      const SizedBox(height: 24),
                      Text(p.title,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 6),
                      Container(width: 80, height: 4, color: Brand.gold),
                      const SizedBox(height: 18),
                      for (final l in p.lines)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            const Padding(
                              padding: EdgeInsets.only(top: 6, right: 10),
                              child: Icon(Icons.circle, size: 7, color: Brand.limeLight),
                            ),
                            Expanded(
                              child: Text(l, style: const TextStyle(color: Color(0xFFE3F1E0), fontSize: 16, height: 1.35)),
                            ),
                          ]),
                        ),
                    ]),
                  ),
              ],
            ),
          ),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var k = 0; k < _pages.length; k++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                margin: const EdgeInsets.all(4),
                width: k == _i ? 22 : 8,
                height: 8,
                decoration: BoxDecoration(
                  color: k == _i ? Brand.gold : Colors.white38,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
          ]),
          Padding(
            padding: const EdgeInsets.all(20),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Brand.gold, foregroundColor: Brand.deep),
                onPressed: last
                    ? widget.onDone
                    : () => _pc.nextPage(duration: const Duration(milliseconds: 300), curve: Curves.easeOut),
                child: Text(last ? 'Начать работу' : 'Далее'),
              ),
            ),
          ),
          const Text('Разработано К(Ф)Х Осёнов', style: TextStyle(color: Brand.goldLight, fontSize: 12)),
          const SizedBox(height: 10),
        ]),
      ),
    );
  }
}
