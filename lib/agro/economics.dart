import '../data/storage.dart';
import 'agro_store.dart';

/// Себестоимость и маржа поля за сезон: материалы и работы из журнала, аренда, прочие затраты,
/// выручка по урожаю и цене культуры.

class CostLine {
  final String cat; // Семена, Удобрения, СЗР, Работы, Аренда, Прочее
  final String name;
  final double sum;
  CostLine(this.cat, this.name, this.sum);
}

class FieldEcon {
  final FieldRecord f;
  final double ha;
  final List<CostLine> costs;
  final double grossT; // валовой сбор, т
  final double? yieldCha;
  final double revenue;
  final Set<String> missing; // чего не хватает для расчёта (цены)
  FieldEcon(this.f, this.ha, this.costs, this.grossT, this.yieldCha, this.revenue, this.missing);

  double get cost => costs.fold<double>(0, (a, c) => a + c.sum);
  double get margin => revenue - cost;
  double get costHa => ha <= 0 ? 0 : cost / ha;
  double get marginHa => ha <= 0 ? 0 : margin / ha;

  /// Себестоимость тонны продукции.
  double? get costPerT => grossT > 0 ? cost / grossT : null;

  Map<String, double> get byCat {
    final m = <String, double>{};
    for (final c in costs) {
      m[c.cat] = (m[c.cat] ?? 0) + c.sum;
    }
    return m;
  }
}

String costCat(WorkKind k) => switch (k) {
      WorkKind.sowing => 'Семена',
      WorkKind.fertilizer => 'Удобрения',
      WorkKind.spraying => 'СЗР',
      _ => 'Материалы',
    };

/// Количество материала в единицах цены (кг, л или шт.) по норме и площади.
/// т/га и ц/га переводятся в кг.
double materialAmount(WorkEntry w) {
  final r = w.rate ?? 0;
  final k = switch (w.rateUnit) {
    'т/га' => 1000.0,
    'ц/га' => 100.0,
    _ => 1.0,
  };
  return r * k * w.areaHa;
}

/// Единица, за которую задаётся цена материала.
String priceUnit(String rateUnit) => switch (rateUnit) {
      'л/га' => 'л',
      'шт/га' => 'шт',
      'млн шт/га' => 'млн шт',
      _ => 'кг',
    };

FieldEcon fieldEconomics(FieldRecord f, AgroData d) {
  final ha = f.area / 10000;
  final costs = <CostLine>[];
  final missing = <String>{};
  for (final w in d.worksFor(f)) {
    final prod = w.product.trim();
    if (prod.isNotEmpty && (w.rate ?? 0) > 0) {
      final price = d.prices[prod];
      if (price == null) {
        missing.add('цена «$prod»');
      } else {
        costs.add(CostLine(costCat(w.kind), prod, materialAmount(w) * price));
      }
    }
    final op = d.opCosts[w.kind.name];
    if (op != null && op > 0) {
      costs.add(CostLine('Работы', w.operation.isEmpty ? workKindNames[w.kind]! : w.operation, op * w.areaHa));
    }
  }
  if (d.leasePerHa > 0) costs.add(CostLine('Аренда', 'Аренда земли', d.leasePerHa * ha));
  for (final e in d.extraCosts[f.id] ?? const <Map<String, dynamic>>[]) {
    final s = (e['sum'] as num?)?.toDouble() ?? 0;
    if (s != 0) costs.add(CostLine('Прочее', '${e['name'] ?? 'Прочее'}', s));
  }
  final h = d.harvests[f.id];
  final gross = h?.grossT(ha) ?? 0;
  final y = h?.yieldCha(ha);
  var revenue = 0.0;
  if (gross > 0) {
    final p = d.cropPrices[f.crop];
    if (p == null) {
      missing.add('цена культуры «${f.crop.isEmpty ? 'не указана' : f.crop}»');
    } else {
      revenue = gross * p;
    }
  } else {
    missing.add('урожай');
  }
  return FieldEcon(f, ha, costs, gross, y, revenue, missing);
}

String money(double v, String cur) {
  final neg = v < 0;
  final s = v.abs().round().toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(' ');
    b.write(s[i]);
  }
  return '${neg ? '−' : ''}$b $cur';
}
