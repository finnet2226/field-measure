/// Единицы измерения площади и длины (как в GPS Fields Area Measure).
class AreaUnit {
  final String id;
  final String label;
  final double m2; // сколько м² в одной единице
  const AreaUnit(this.id, this.label, this.m2);
}

class LengthUnit {
  final String id;
  final String label;
  final double m; // сколько метров в одной единице
  const LengthUnit(this.id, this.label, this.m);
}

const areaUnits = <AreaUnit>[
  AreaUnit('auto', 'Авто (м² / га)', 0),
  AreaUnit('m2', 'м²', 1),
  AreaUnit('sotka', 'сотки', 100),
  AreaUnit('ha', 'га', 10000),
  AreaUnit('km2', 'км²', 1e6),
  AreaUnit('ac', 'акры', 4046.8564224),
  AreaUnit('ft2', 'кв. футы', 0.09290304),
  AreaUnit('yd2', 'кв. ярды', 0.83612736),
  AreaUnit('mi2', 'кв. мили', 2589988.110336),
];

const lengthUnits = <LengthUnit>[
  LengthUnit('auto', 'Авто (м / км)', 0),
  LengthUnit('m', 'м', 1),
  LengthUnit('km', 'км', 1000),
  LengthUnit('ft', 'футы', 0.3048),
  LengthUnit('yd', 'ярды', 0.9144),
  LengthUnit('mi', 'мили', 1609.344),
  LengthUnit('nmi', 'морские мили', 1852),
];

AreaUnit areaUnitById(String id) =>
    areaUnits.firstWhere((u) => u.id == id, orElse: () => areaUnits.first);

LengthUnit lengthUnitById(String id) =>
    lengthUnits.firstWhere((u) => u.id == id, orElse: () => lengthUnits.first);

String _num(double v) {
  final a = v.abs();
  if (a >= 1000) return v.toStringAsFixed(0);
  if (a >= 100) return v.toStringAsFixed(1);
  if (a >= 1) return v.toStringAsFixed(2);
  return v.toStringAsFixed(4);
}

String fmtArea(double m2, String unitId) {
  final u = areaUnitById(unitId);
  if (u.id == 'auto') {
    if (m2 < 10000) return '${m2.toStringAsFixed(0)} м² · ${(m2 / 100).toStringAsFixed(2)} сот.';
    return '${(m2 / 10000).toStringAsFixed(3)} га · ${(m2 / 100).toStringAsFixed(1)} сот.';
  }
  return '${_num(m2 / u.m2)} ${u.label}';
}

String fmtLength(double m, String unitId) {
  final u = lengthUnitById(unitId);
  if (u.id == 'auto') {
    return m < 1000 ? '${m.toStringAsFixed(1)} м' : '${(m / 1000).toStringAsFixed(3)} км';
  }
  return '${_num(m / u.m)} ${u.label}';
}
