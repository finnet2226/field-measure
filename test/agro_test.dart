import 'dart:typed_data';

import 'package:field_measure/agro/agro_store.dart';
import 'package:field_measure/agro/crop_model.dart';
import 'package:field_measure/agro/economics.dart';
import 'package:field_measure/cadastre/cad_watch.dart';
import 'package:field_measure/fort/time_report.dart';
import 'package:field_measure/geo/roads.dart';
import 'package:field_measure/agro/ndvi.dart';
import 'package:field_measure/agro/rotation_engine.dart';
import 'package:field_measure/agro/weather.dart';
import 'package:field_measure/agro/zones.dart';
import 'package:field_measure/data/storage.dart';
import 'package:field_measure/data/updater.dart';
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
    hv
      ..manualYield = 25
      ..mode = HarvestMode.manual;
    expect(hv.yieldCha(10), 25);
  });

  test('Урожайность по факту: валовой сбор с убранной площади', () {
    final hv = Harvest(fieldId: 'f', lineage: 'f', season: '2026', areaHa: 40, grossKg: 96000);
    expect(hv.mode, HarvestMode.fact);
    // 96 000 кг / 100 = 960 ц на 40 га = 24 ц/га (поле 100 га, убрано 40)
    expect(hv.yieldCha(100), closeTo(24, 1e-9));
    expect(hv.grossT(100), closeTo(96, 1e-9));
    expect(hv.leftHa(100), closeTo(60, 1e-9));
    expect(hv.forecastFieldT(100), closeTo(240, 1e-9));
    // без убранной площади урожайность не считается
    expect(Harvest(fieldId: 'f', lineage: 'f', season: '2026', grossKg: 5000).yieldCha(100), isNull);
    // рейсы с площадью: 30 т с 12 га = 25 ц/га
    final r = Harvest(fieldId: 'f', lineage: 'f', season: '2026', loads: [
      HarvestLoad(date: DateTime(2026, 9, 1), creditKg: 18000, areaHa: 7),
      HarvestLoad(date: DateTime(2026, 9, 2), creditKg: 12000, areaHa: 5),
    ]);
    expect(r.mode, HarvestMode.loads);
    expect(r.yieldCha(100), closeTo(25, 1e-9));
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

  test('Фенология и влага: пшеница, тёплый сухой месяц', () {
    final sow = DateTime(2026, 5, 10);
    final days = [for (var i = 0; i < 40; i++) DayWx(sow.add(Duration(days: i)), 18, i % 10 == 0 ? 12 : 0, 4.5, false)];
    final st = cropStatus(crop: 'Пшеница яровая', sowing: sow, days: days, tawMm: 150, startMm: 120);
    // 40 дней × 13° = 520 °C → выход в трубку
    expect(st.phase!.gdd, closeTo(520, 1));
    expect(st.pheno!.phases[st.phase!.index].name, 'Выход в трубку');
    expect(st.nowMm, lessThan(120)); // испаряемость больше осадков
    expect(st.nowMm, greaterThanOrEqualTo(0));
  });

  test('Прогноз урожая: своя регрессия и региональная', () {
    final own = [(0.5, 18.0), (0.6, 22.0), (0.7, 26.0), (0.8, 30.0)];
    final f = forecastYield('Пшеница яровая', 0.65, own)!;
    expect(f.value, closeTo(24, 0.5));
    final g = forecastYield('Пшеница яровая', 0.85, [])!;
    expect(g.value, closeTo(40, 1));
    expect(forecastYield('Пшеница яровая', double.nan, []), isNull);
  });

  test('Дороги: маршрут по двум соединённым линиям', () {
    // Г-образная дорога: на восток 1 км, затем на север 1 км; поле у конца
    const a = LatLng(51.0, 71.0);
    final b = LatLng(51.0, 71.0 + 1000 / (111320 * 0.6293));
    final c = LatLng(51.0 + 1000 / 111320, b.longitude);
    final g = buildRoadGraph([
      [a, b],
      [LatLng(b.latitude + 5 / 111320, b.longitude), c], // конец рядом (5 м) — перекрёсток
    ]);
    final fieldPts = [
      LatLng(c.latitude + 20 / 111320, c.longitude - 0.001),
      LatLng(c.latitude + 20 / 111320, c.longitude + 0.001),
      LatLng(c.latitude + 300 / 111320, c.longitude + 0.001),
      LatLng(c.latitude + 300 / 111320, c.longitude - 0.001),
    ];
    final r = routeTo(g, a, fieldPts)!;
    expect(r.roadM, closeTo(2000, 30));
    expect(r.endOffM, closeTo(20, 3));
  });

  test('Время техники: работа на поле и переезд', () {
    const lat0 = 51.0, lon0 = 71.0;
    final field = FieldRecord(
      id: 'f',
      name: 'Поле 1',
      points: const [LatLng(lat0, lon0), LatLng(lat0, lon0 + 0.01), LatLng(lat0 + 0.01, lon0 + 0.01), LatLng(lat0 + 0.01, lon0)],
      created: DateTime(2026),
    );
    final pts = <FortPoint>[];
    var t = DateTime(2026, 6, 1, 8);
    // 30 мин переезд вне поля, 60 мин работа в поле, 20 мин стоянка в поле
    for (var i = 0; i < 30; i++) {
      pts.add(FortPoint(t, LatLng(lat0 - 0.01, lon0 + i * 0.0003), 20));
      t = t.add(const Duration(minutes: 1));
    }
    for (var i = 0; i < 60; i++) {
      pts.add(FortPoint(t, LatLng(lat0 + 0.005, lon0 + 0.001 + i * 0.0001), 10));
      t = t.add(const Duration(minutes: 1));
    }
    for (var i = 0; i < 20; i++) {
      pts.add(FortPoint(t, const LatLng(lat0 + 0.005, lon0 + 0.007), 0));
      t = t.add(const Duration(minutes: 1));
    }
    final d = computeDayTime(DateTime(2026, 6, 1), pts, [field]);
    expect(d.transfer.inMinutes, closeTo(30, 2));
    expect(d.work.inMinutes, closeTo(60, 2));
    expect(d.stopField.inMinutes, closeTo(19, 2));
    expect(d.byField['Поле 1']!.inMinutes, closeTo(60, 2));
  });

  test('Кадастр: отличия снимков', () {
    final old = {
      'cad': '01:02:0003001:15',
      'area': 1000000.0,
      'sig': '10:123',
      'fields': {'Категория земель': 'Земли с/х назначения', 'Дата обновления': '2025-01-01'},
    };
    final same = {...old, 'fields': {'Категория земель': 'Земли с/х назначения', 'Дата обновления': '2026-01-01'}};
    expect(diffSnapshots(old, same), isEmpty);
    final changed = {...old, 'area': 900000.0, 'fields': {'Категория земель': 'Земли населённых пунктов'}};
    final d = diffSnapshots(old, changed);
    expect(d.any((x) => x.startsWith('Площадь')), isTrue);
    expect(d.any((x) => x.contains('Категория')), isTrue);
    expect(diffSnapshots(old, null), isNotEmpty);
  });

  test('Загонка помнит своё поле', () {
    final z = FieldRecord(id: 'z1', name: 'Поле — загонка 1', points: const [LatLng(51, 71)], created: DateTime(2026), parentId: 'f1');
    final c = z.copy();
    expect(c.parentId, 'f1');
    expect(c.isStrip, isTrue);
    expect(FieldRecord(id: 'f1', name: 'Поле', points: const [], created: DateTime(2026)).copy().isStrip, isFalse);
  });

  test('Экономика поля: материалы, работы, аренда, выручка', () {
    final f = FieldRecord(
      id: 'e1',
      name: 'Поле',
      points: const [LatLng(51.0, 71.0), LatLng(51.0, 71.0143), LatLng(51.009, 71.0143), LatLng(51.009, 71.0)],
      created: DateTime(2026),
      season: '2026',
      crop: 'Пшеница яровая',
    );
    final ha = f.area / 10000;
    final d = AgroData()
      ..works = [
        WorkEntry(id: 'w1', fieldId: 'e1', lineage: 'e1', season: '2026', date: DateTime(2026, 5, 10),
            kind: WorkKind.sowing, product: 'Семена Астана', rate: 0.15, rateUnit: 'т/га', areaHa: ha),
      ]
      ..prices = {'Семена Астана': 200}
      ..opCosts = {'sowing': 5000}
      ..leasePerHa = 3000
      ..cropPrices = {'Пшеница яровая': 100000}
      ..harvests = {
        'e1': Harvest(fieldId: 'e1', lineage: 'e1', season: '2026', manualYield: 20),
      };
    final e = fieldEconomics(f, d);
    // семена 150 кг/га × 200 = 30 000/га; посев 5 000/га; аренда 3 000/га
    expect(e.costHa, closeTo(38000, 50));
    // 20 ц/га = 2 т/га × 100 000 = 200 000/га
    expect(e.revenue / ha, closeTo(200000, 100));
    expect(e.missing, isEmpty);
    expect(money(1234567, '₽'), '1 234 567 ₽');
  });

  test('Площадь пересчитывается при изменении контура', () {
    final f = FieldRecord(
      id: 'a1',
      name: 'Поле',
      points: [const LatLng(51.0, 71.0), const LatLng(51.0, 71.01), const LatLng(51.01, 71.01), const LatLng(51.01, 71.0)],
      created: DateTime(2026),
    );
    final a1 = f.area;
    expect(f.area, a1); // из кэша
    f.points = [const LatLng(51.0, 71.0), const LatLng(51.0, 71.02), const LatLng(51.01, 71.02), const LatLng(51.01, 71.0)];
    expect(f.area, closeTo(a1 * 2, a1 * 0.01));
    f.points.add(const LatLng(51.005, 70.99)); // изменение того же списка
    expect(f.area, greaterThan(a1 * 2));
  });

  test('Скрытие и данные для разъединения сохраняются', () {
    final a = FieldRecord(id: 'a', name: 'А', points: const [LatLng(51, 71), LatLng(51, 71.01), LatLng(51.01, 71.01)], created: DateTime(2026));
    final b = FieldRecord(id: 'b', name: 'Б', points: const [LatLng(52, 71), LatLng(52, 71.01), LatLng(52.01, 71.01)], created: DateTime(2026));
    final m = FieldRecord(
      id: 'm',
      name: 'А (объединено)',
      points: a.points,
      created: DateTime(2026),
      hidden: true,
      mergedFrom: [a.toJson(), b.toJson()],
    );
    final r = FieldRecord.fromJson(m.toJson());
    expect(r.hidden, isTrue);
    expect(r.canUnmerge, isTrue);
    expect(FieldRecord.fromJson(r.mergedFrom[1]).name, 'Б');
    expect(FieldRecord.fromJson(a.toJson()).hidden, isFalse);
  });

  test('Сравнение версий сборок', () {
    expect(Updater.compare('4.7.1-b1553292', '4.7.0'), greaterThan(0));
    expect(Updater.compare('4.7.1-b1553300', '4.7.1-b1553292'), greaterThan(0));
    expect(Updater.compare('4.7.1-b1553292', '4.7.1-b1553292'), 0);
    expect(Updater.compare('4.10.0', '4.9.9-b9999999'), greaterThan(0));
    expect(Updater.pretty('4.7.1-b1553292'), '4.7.1 (сборка 1553292)');
  });
}
