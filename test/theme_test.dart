import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:field_measure/ui/theme.dart';

/// Контраст по WCAG: 4.5 — минимум для обычного текста.
double contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

void main() {
  test('Текст темы читается на карточках и фоне во всех темах', () {
    for (final (name, a, bg) in themePalettes()) {
      // полупрозрачная карточка — смешиваем с фоном экрана
      final panel = Color.alphaBlend(a.panel, bg);
      for (final (role, c) in [
        ('muted', a.muted),
        ('gold', a.gold),
        ('good', a.good),
        ('bad', a.bad),
        ('warn', a.warn),
        ('accent', a.accent),
      ]) {
        expect(contrast(c, panel), greaterThanOrEqualTo(4.5), reason: '$name: $role на карточке');
        expect(contrast(c, bg), greaterThanOrEqualTo(4.5), reason: '$name: $role на фоне');
      }
      final mp = Color.alphaBlend(a.mapPanel, Colors.grey);
      expect(contrast(a.onMapPanel, mp), greaterThanOrEqualTo(4.5), reason: '$name: панели на карте');
    }
  });
}
