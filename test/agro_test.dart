import 'dart:typed_data';

import 'package:field_measure/agro/agro_store.dart';
import 'package:field_measure/agro/ndvi.dart';
import 'package:field_measure/agro/rotation_engine.dart';
import 'package:field_measure/agro/weather.dart';
import 'package:field_measure/agro/zones.dart';
import 'package:field_measure/data/storage.dart';
import 'package:field_measure/fort/field_work.dart';
import 'package:field_measure/fort/fort_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

FieldHistory h(Map<int, String> m) => FieldHistory(m, {for (final k in m.keys) k: 'поле'});

void main() {
  test('Севооборот: подсолнечник по подсолнечнику — недопустимо', () {
    final r = evaluate('Подсолнечник', 2027, h({2026: 'Подсолнечник', 2025: 'Пшеница яровая'}), []);
    expect(r.score, lessThan(35));
    expect(r.findings.first.sev, Severity.critical);
  });

  test('Севооборот: возврат подсолнечника раньше срока', () {
    final r = evaluate('Подсолнечник', 2027, h({2026: 'Пшеница яровая', 2024: 'Подсолнечник'}), []);
    expect(r.findings.any((f) => f.sev == Severity.critical && f.text.contains('возвращается')), isTrue);
  });

  test('Севооборот: пшеница по пару — отлично', () {
    final r = evaluate('Пшеница яровая', 2027, h({2026: 'Пар', 2025: 'Пшеница яровая', 2024: 'Ячмень'}), []);
    expect(r.score, greaterThanOrEqualTo(75));
  });

  test('Севооборот: рапс после подсолнечника — белая гниль', () {
    final r = evaluate('Рапс', 2027, h({2026: 'Подсолнечник'}), []);
    expect(r.findings.any((f) => f.text.contains('белая гниль')), isTrue);
    expect(r.score, lessThan(55));
  });

  test('Севооборот: последействие имидазолинонов из журнала', () {
    final w = WorkEntry(
      id: '1',
      fieldId: 'f',
      lineage: 'f',
      season: '2026',
      date: DateTime(2026, 6, 5),
      kind: WorkKind.spraying,
      product: 'Пульсар 1 л/га',
    );
    final r = evaluate('Рапс', 2027, h({2026: 'Горох'}), [w]);
    expect(r.findings.any((f) => f.sev == Severity.critical && f.text.contains('Последействие')), isTrue);
    // зерновым это не мешает
    final r2 = evaluate('Пшеница яровая', 2027, h({2026: 'Горох'}), [w]);
    expect(r2.findings.any((f) => f.text.contains('Последействие')), isFalse);
  });

  test('Севооборот: рекомендации отсортированы, первая без критических', () {
    final list = rankCrops(2027, h({2026: 'Пшеница яровая', 2025: 'Пшеница яровая', 2024: 'Подсолнечник'}), []);
    expect(list.first.score, greaterThanOrEqualTo(list.last.score));
    expect(list.first.findings.any((f) => f.sev == Severity.critical), isFalse);
  });

  test('Структура посевов: перебор подсолнечника', () {
    final f = structureCheck({'Подсолнечник': 400, 'Пшеница яровая': 600});
    expect(f.any((x) => x.text.contains('Подсолнечник')), isTrue);
  });

  test('Зоны: три класса и нормы', () {
    const w = 30, hh = 30;
    final v = Float32List(w * hh);
    for (var y = 0; y < hh; y++) {
      for (var x = 0; x < w; x++) {
        v[y * w + x] = x < 10 ? 0.2 : (x < 20 ? 0.5 : 0.8);
      }
    }
    final r = NdviRaster(w, hh, v, 71.0, 51.0, 71.01, 51.01);
    final z = buildZones(r, 3);
    expect(z.k, 3);
    expect(z.meanNdvi[0], closeTo(0.2, 0.05));
    expect(z.meanNdvi[2], closeTo(0.8, 0.05));
    final total = z.areaM2.fold<double>(0, (a, b) => a + b);
    expect(total, greaterThan(0));
    final rates = zoneRates(3, 100, 20, 0);
    expect(rates[0], closeTo(120, 1e-9)); // слабой зоне больше
    expect(rates[2], closeTo(80, 1e-9));
    expect(prescriptionShp(z, rates, 'кг/га').length, greaterThan(100));
    expect(prescriptionIsoxml(z, rates, 'Поле', [const LatLng(51, 71), const LatLng(51, 71.01), const LatLng(51.01, 71.01)], false).length,
        greaterThan(100));
  });

  test('Урожайность по зачётному весу', () {
    final hv = Harvest(fieldId: 'f', lineage: 'f', season: '2026', loads: [
      HarvestLoad(date: DateTime(2026, 9, 1), netKg: 21000, creditKg: 20000),
      HarvestLoad(date: DateTime(2026, 9, 2), netKg: 10000),
    ]);
    // (20000 + 10000) кг / 100 = 300 ц на 10 га = 30 ц/га
    expect(hv.yieldCha(10), closeTo(30, 1e-9));
    hv.manualYield = 25;
    expect(hv.yieldCha(10), 25);
  });

  test('Опрыскивание: ветер и дождь', () {
    final t = DateTime(2026, 6, 1, 8);
    final hours = [
      WeatherHour(t, 18, 60, 0, 2.5, 4, 1),
      WeatherHour(t.add(const Duration(hours: 1)), 18, 60, 0, 8, 12, 1),
      WeatherHour(t.add(const Duration(hours: 2)), 18, 60, 2, 2, 3, 61),
    ];
    expect(sprayRating(hours, 0).$1, 2); // дождь в ближайшие часы
    expect(sprayRating(hours, 1).$1, 2); // сильный ветер
  });

  test('Fort: покрытие поля проходами', () {
    // поле 200×200 м, проходы через 10 м при захвате 10 м
    const lat0 = 51.0, lon0 = 71.0;
    final dLat = 200 / 111320, dLon = 200 / (111320 * 0.6293);
    final field = FieldRecord(
      id: 'f',
      name: 'Поле',
      points: [
        const LatLng(lat0, lon0),
        LatLng(lat0, lon0 + dLon),
        LatLng(lat0 + dLat, lon0 + dLon),
        LatLng(lat0 + dLat, lon0),
      ],
      created: DateTime(2026),
    );
    final pts = <FortPoint>[];
    var t = DateTime(2026, 5, 1, 8);
    for (var k = 0; k < 20; k++) {
      final lat = lat0 + (5 + k * 10) / 111320;
      for (var i = 0; i <= 20; i++) {
        final x = k.isEven ? i : 20 - i;
        pts.add(FortPoint(t, LatLng(lat, lon0 + dLon * x / 20), 8));
        t = t.add(const Duration(seconds: 3));
      }
    }
    final res = computeFieldWork(pts, [field], 10);
    expect(res.length, 1);
    expect(res.first.pct, greaterThan(85));
  });
}
