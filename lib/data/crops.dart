/// Справочник культур: цвет, штриховка, семейство и минимальный срок возврата на поле (лет).
class Crop {
  final String name;
  final int color;
  final int hatch; // 1 нет, 2 «/», 3 «\», 4 сетка, 5 вертикаль, 6 горизонталь
  final String family;
  final int returnYears; // через сколько лет можно сеять снова (0 — без ограничений)
  const Crop(this.name, this.color, this.hatch, this.family, this.returnYears);
}

const crops = <Crop>[
  Crop('Пшеница яровая', 0xFFF2C94C, 2, 'Зерновые', 0),
  Crop('Пшеница озимая', 0xFFE0A526, 3, 'Зерновые', 0),
  Crop('Ячмень', 0xFFD9C27A, 5, 'Зерновые', 0),
  Crop('Овёс', 0xFFCFD98C, 6, 'Зерновые', 0),
  Crop('Рожь', 0xFFB8863B, 4, 'Зерновые', 0),
  Crop('Кукуруза', 0xFFF29E38, 2, 'Кукуруза', 1),
  Crop('Подсолнечник', 0xFFFFD60A, 4, 'Подсолнечник', 6),
  Crop('Рапс', 0xFFE6E14C, 3, 'Крестоцветные', 4),
  Crop('Горчица', 0xFFC9C23A, 5, 'Крестоцветные', 4),
  Crop('Лён', 0xFF6FA8DC, 6, 'Лён', 5),
  Crop('Горох', 0xFF8BC34A, 2, 'Бобовые', 4),
  Crop('Нут', 0xFFA4C639, 3, 'Бобовые', 3),
  Crop('Чечевица', 0xFF9CCC65, 4, 'Бобовые', 3),
  Crop('Соя', 0xFF66BB6A, 5, 'Бобовые', 3),
  Crop('Гречиха', 0xFFB5651D, 6, 'Гречиха', 2),
  Crop('Просо', 0xFFDCC48E, 2, 'Зерновые', 0),
  Crop('Сафлор', 0xFFFF8F00, 3, 'Сафлор', 4),
  Crop('Сахарная свёкла', 0xFFAD1457, 4, 'Свёкла', 3),
  Crop('Картофель', 0xFF8D6E63, 5, 'Паслёновые', 3),
  Crop('Многолетние травы', 0xFF2E7D32, 6, 'Травы', 0),
  Crop('Кормовые', 0xFF558B2F, 2, 'Травы', 0),
  Crop('Пар', 0xFF9E9E9E, 1, 'Пар', 0),
];

Crop? cropByName(String name) {
  for (final c in crops) {
    if (c.name.toLowerCase() == name.trim().toLowerCase()) return c;
  }
  return null;
}

const hatchNames = {
  0: 'По культуре',
  1: 'Без штриховки',
  2: 'Косая ╱',
  3: 'Косая ╲',
  4: 'Сетка ╳',
  5: 'Вертикальная │',
  6: 'Горизонтальная ─',
};

/// Предупреждения севооборота: культура по годам (сезон → культура), от старых к новым.
List<String> rotationWarnings(List<MapEntry<String, String>> history) {
  final out = <String>[];
  for (var i = 1; i < history.length; i++) {
    final cur = cropByName(history[i].value);
    if (cur == null || cur.family == 'Пар' || cur.family == 'Травы') continue;
    if (cur.family == 'Зерновые') {
      // зерновые 3 года подряд и больше — предупреждение
      var run = 1;
      for (var k = i - 1; k >= 0; k--) {
        if (cropByName(history[k].value)?.family == 'Зерновые') {
          run++;
        } else {
          break;
        }
      }
      if (run >= 3) out.add('${history[i].key}: зерновые $run-й год подряд');
      continue;
    }
    for (var k = i - 1; k >= 0 && k >= i - cur.returnYears + 1; k--) {
      final prev = cropByName(history[k].value);
      if (prev != null && prev.family == cur.family) {
        out.add('${history[i].key}: ${cur.name} — возврат раньше ${cur.returnYears} лет '
            '(было в ${history[k].key})');
        break;
      }
    }
  }
  return out;
}
