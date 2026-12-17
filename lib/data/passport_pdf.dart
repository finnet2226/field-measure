import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:latlong2/latlong.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../agro/agro_store.dart';
import '../agro/economics.dart';
import '../agro/rotation_engine.dart';
import 'storage.dart';
import 'units.dart';

/// Паспорт поля в PDF: схема контура, площадь, координаты, кадастр, история культур,
/// работы, урожай, NDVI и экономика сезона.

String _d(DateTime d) => '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';

pw.Widget _kv(String k, String v) => pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
      child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.SizedBox(width: 170, child: pw.Text(k, style: const pw.TextStyle(color: PdfColors.grey700))),
        pw.Expanded(child: pw.Text(v)),
      ]),
    );

pw.Widget _h(String t) => pw.Padding(
      padding: const pw.EdgeInsets.only(top: 12, bottom: 4),
      child: pw.Text(t, style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold, color: PdfColor.fromInt(0xFF214537))),
    );

/// Схема поля: контур, вырезы, части, стрелка севера и масштабная линейка.
pw.Widget _scheme(FieldRecord f, AgroData d) {
  final rings = [for (final p in f.allParts) p.outer];
  final holes = [for (final p in f.allParts) ...p.holes];
  final strips = <List<LatLng>>[];
  final all = rings.expand((r) => r).toList();
  if (all.isEmpty) return pw.SizedBox();
  final lat0 = all.map((p) => p.latitude).reduce((a, b) => a + b) / all.length;
  final kx = 111320 * math.cos(lat0 * math.pi / 180), ky = 111320.0;
  var minX = double.infinity, minY = double.infinity, maxX = -double.infinity, maxY = -double.infinity;
  for (final p in all) {
    final x = p.longitude * kx, y = p.latitude * ky;
    minX = math.min(minX, x);
    maxX = math.max(maxX, x);
    minY = math.min(minY, y);
    maxY = math.max(maxY, y);
  }
  const w = 500.0, h = 300.0, pad = 18.0;
  final sx = (w - 2 * pad) / math.max(1, maxX - minX), sy = (h - 2 * pad) / math.max(1, maxY - minY);
  final s = math.min(sx, sy);
  final ox = (w - (maxX - minX) * s) / 2, oy = (h - (maxY - minY) * s) / 2;
  PdfPoint pt(LatLng p) => PdfPoint(ox + (p.longitude * kx - minX) * s, oy + (p.latitude * ky - minY) * s);
  // масштабная линейка: круглое число метров ~ 1/4 ширины
  final rawM = (w / 4) / s;
  final pow10 = math.pow(10, (math.log(rawM) / math.ln10).floor()).toDouble();
  final barM = [1.0, 2.0, 5.0, 10.0].map((k) => k * pow10).lastWhere((v) => v <= rawM, orElse: () => pow10);
  return pw.Container(
    decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey400)),
    child: pw.Stack(children: [
      pw.CustomPaint(
        size: const PdfPoint(w, h),
        painter: (PdfGraphics g, PdfPoint size) {
          void path(List<LatLng> r) {
            if (r.length < 2) return;
            final a = pt(r.first);
            g.moveTo(a.x, a.y);
            for (final p in r.skip(1)) {
              final b = pt(p);
              g.lineTo(b.x, b.y);
            }
            g.closePath();
          }

          g.setFillColor(PdfColor.fromInt(0xFFD6EED3));
          for (final r in rings) {
            path(r);
          }
          g.fillPath();
          g.setFillColor(PdfColors.white);
          for (final r in holes) {
            path(r);
          }
          g.fillPath();
          g.setStrokeColor(PdfColor.fromInt(0xFF214537));
          g.setLineWidth(1.6);
          for (final r in [...rings, ...holes, ...strips]) {
            path(r);
            g.strokePath();
          }
          // стрелка севера
          g.setFillColor(PdfColors.black);
          g.moveTo(w - 20, h - 12);
          g.lineTo(w - 26, h - 30);
          g.lineTo(w - 14, h - 30);
          g.closePath();
          g.fillPath();
          // масштаб
          g.setStrokeColor(PdfColors.black);
          g.setLineWidth(2);
          g.moveTo(12, 12);
          g.lineTo(12 + barM * s, 12);
          g.strokePath();
        },
      ),
      pw.Positioned(right: 14, top: 2, child: pw.Text('С', style: pw.TextStyle(fontWeight: pw.FontWeight.bold))),
      pw.Positioned(
        left: 12,
        bottom: 16,
        child: pw.Text(barM >= 1000 ? '${(barM / 1000).toStringAsFixed(barM % 1000 == 0 ? 0 : 1)} км' : '${barM.round()} м',
            style: const pw.TextStyle(fontSize: 9)),
      ),
    ]),
  );
}

/// Линия NDVI за сезон.
pw.Widget _ndviChart(List<NdviPoint> pts) {
  final ok = pts.where((p) => p.cloud < 20 && !p.mean.isNaN).toList();
  if (ok.length < 2) return pw.Text('Недостаточно безоблачных снимков');
  const w = 500.0, h = 120.0;
  final t0 = ok.first.date.millisecondsSinceEpoch.toDouble(), t1 = ok.last.date.millisecondsSinceEpoch.toDouble();
  PdfPoint pt(NdviPoint p) => PdfPoint(30 + (w - 40) * (p.date.millisecondsSinceEpoch - t0) / math.max(1, t1 - t0), 10 + (h - 20) * p.mean.clamp(0.0, 1.0));
  return pw.Stack(children: [
    pw.CustomPaint(
      size: const PdfPoint(w, h),
      painter: (PdfGraphics g, PdfPoint size) {
        g.setStrokeColor(PdfColors.grey300);
        g.setLineWidth(0.5);
        for (var k = 0; k <= 4; k++) {
          final y = 10 + (h - 20) * k / 4;
          g.moveTo(30, y);
          g.lineTo(w - 10, y);
          g.strokePath();
        }
        g.setStrokeColor(PdfColor.fromInt(0xFF2E7D32));
        g.setLineWidth(1.8);
        final a = pt(ok.first);
        g.moveTo(a.x, a.y);
        for (final p in ok.skip(1)) {
          final b = pt(p);
          g.lineTo(b.x, b.y);
        }
        g.strokePath();
      },
    ),
    for (var k = 0; k <= 4; k++)
      pw.Positioned(
        left: 0,
        bottom: 10 + (h - 20) * k / 4 - 4,
        child: pw.Text((k / 4).toStringAsFixed(2), style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey600)),
      ),
  ]);
}

Future<Uint8List> fieldPassportPdf(FieldRecord f, List<FieldRecord> all, AppSettings s) async {
  final font = pw.Font.ttf(await rootBundle.load('assets/fonts/DejaVuSans.ttf'));
  final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/DejaVuSans-Bold.ttf'));
  final d = await AgroStore.load();
  final doc = pw.Document(
    theme: pw.ThemeData.withFont(base: font, bold: bold),
    title: 'Паспорт поля ${f.name}',
    author: 'Замер полей',
  );
  final ha = f.area / 10000;
  final c = f.center;
  final hist = historyOf(f, all, d);
  final years = hist.byYear.keys.toList()..sort();
  final works = d.worksFor(f);
  final harvest = d.harvests[f.id];
  final ndvi = d.ndvi[f.id] ?? const <NdviPoint>[];
  final cad = d.cadWatch[f.id];
  final econ = fieldEconomics(f, d);
  final strips = all.where((x) => x.parentId == f.id && !x.isSown).toList();
  final sown = all.where((x) => x.parentId == f.id && x.isSown).firstOrNull;
  // прошлые урожаи этого поля
  final pastYields = <(String, String, double)>[];
  for (final r in all.where((x) => x.lineage == f.lineage && x.id != f.id)) {
    final y = d.harvests[r.id]?.yieldCha(r.area / 10000);
    if (y != null) pastYields.add((r.season, r.crop, y));
  }
  pastYields.sort((a, b) => a.$1.compareTo(b.$1));

  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.fromLTRB(36, 30, 36, 30),
    header: (ctx) => pw.Container(
      padding: const pw.EdgeInsets.only(bottom: 6),
      decoration: const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: PdfColor.fromInt(0xFFC9A227), width: 2))),
      child: pw.Row(children: [
        pw.Expanded(
          child: pw.Text('ПАСПОРТ ПОЛЯ «${f.name}»',
              style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold, color: PdfColor.fromInt(0xFF214537))),
        ),
        pw.Text('сезон ${f.season}', style: const pw.TextStyle(color: PdfColors.grey700)),
      ]),
    ),
    footer: (ctx) => pw.Row(children: [
      pw.Text('Сформировано ${_d(DateTime.now())} · «Замер полей» · Разработано К(Ф)Х Осёнов',
          style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
      pw.Spacer(),
      pw.Text('стр. ${ctx.pageNumber} из ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
    ]),
    build: (ctx) => [
      pw.SizedBox(height: 8),
      _scheme(f, d),
      _h('Общие сведения'),
      _kv('Площадь (эллипсоид WGS-84)', '${ha.toStringAsFixed(2)} га'),
      if (f.holesArea > 0) _kv('Вырезы (не обрабатывается)', '${(f.holesArea / 10000).toStringAsFixed(2)} га'),
      _kv('Периметр', fmtLength(f.perimeter, s.lengthUnit)),
      if (f.parts.isNotEmpty) _kv('Частей', '${f.allParts.length}'),
      _kv('Центр поля', '${c.latitude.toStringAsFixed(6)}, ${c.longitude.toStringAsFixed(6)}'),
      if (f.group.isNotEmpty) _kv('Группа', f.group),
      _kv('Культура сезона', f.crop.isEmpty ? '—' : f.crop),
      if (sown != null) ...[
        _kv('Фактически посеяно', '${(sown.area / 10000).toStringAsFixed(2)} га (${ha > 0 ? (sown.area / 10000 / ha * 100).toStringAsFixed(0) : '—'}% границ поля)'),
        _kv('Не засеяно', '${((ha - sown.area / 10000).clamp(0, double.infinity)).toStringAsFixed(2)} га'),
      ],
      if (strips.isNotEmpty)
        _kv('Загонки', '${strips.length} шт., ${(strips.fold<double>(0, (a, x) => a + x.area) / 10000).toStringAsFixed(2)} га'),
      if (f.note.isNotEmpty) _kv('Заметка', f.note),
      if (cad != null) ...[
        _h('Кадастр'),
        _kv('Источник', '${cad['source'] ?? ''}'),
        if ('${cad['cad']}'.isNotEmpty) _kv('Кадастровый номер', '${cad['cad']}'),
        if (((cad['area'] ?? 0) as num) > 0)
          _kv('Площадь участка по контуру', '${(((cad['area'] ?? 0) as num) / 10000).toStringAsFixed(2)} га'),
        for (final e in ((cad['fields'] as Map?) ?? {}).entries.take(10)) _kv('${e.key}', '${e.value}'),
        _kv('Сведения на дату', '${cad['checked'] ?? ''}'.split('T').first),
      ],
      if (years.isNotEmpty) ...[
        _h('История культур'),
        pw.TableHelper.fromTextArray(
          headers: ['Сезон', 'Культура', 'Урожайность, ц/га', 'Источник'],
          data: [
            for (final y in years)
              [
                '$y',
                hist.byYear[y] ?? '',
                pastYields.where((p) => p.$1 == '$y').map((p) => p.$3.toStringAsFixed(1)).firstOrNull ?? '',
                hist.source[y] ?? '',
              ]
          ],
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
          cellStyle: const pw.TextStyle(fontSize: 9),
          headerDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFE9F0D4)),
        ),
      ],
      if (works.isNotEmpty) ...[
        _h('Работы сезона'),
        pw.TableHelper.fromTextArray(
          headers: ['Дата', 'Работа', 'Препарат / материал', 'Норма', 'Площадь, га', 'Техника'],
          data: [
            for (final w in works.reversed)
              [
                _d(w.date),
                w.operation.isEmpty ? (workKindNames[w.kind] ?? '') : w.operation,
                w.product,
                w.rate == null ? '' : '${w.rate} ${w.rateUnit}',
                w.areaHa.toStringAsFixed(1),
                w.machine,
              ]
          ],
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8),
          cellStyle: const pw.TextStyle(fontSize: 8),
          headerDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFE9F0D4)),
        ),
      ],
      if (harvest != null) ...[
        _h('Урожай'),
        _kv('Урожайность', harvest.yieldCha(ha) == null ? '—' : '${harvest.yieldCha(ha)!.toStringAsFixed(1)} ц/га'),
        _kv('Валовой сбор', '${harvest.grossT(ha).toStringAsFixed(2)} т'),
        if (harvest.harvestedHa(ha) != null)
          _kv('Убрано', '${harvest.harvestedHa(ha)!.toStringAsFixed(2)} из ${ha.toStringAsFixed(2)} га · ${harvest.mode.title.toLowerCase()}'),
        if (harvest.mode == HarvestMode.loads && harvest.loads.isNotEmpty)
          _kv('Рейсов', '${harvest.loads.length}, зачётный вес ${(harvest.creditKg / 1000).toStringAsFixed(3)} т'),
      ],
      if (ndvi.isNotEmpty) ...[
        _h('Состояние посевов (NDVI, Sentinel-2)'),
        _ndviChart(ndvi),
        pw.SizedBox(height: 4),
        pw.Text(
          'Пик сезона: ${ndvi.where((p) => p.cloud < 20).isEmpty ? '—' : ndvi.where((p) => p.cloud < 20).map((p) => p.mean).reduce(math.max).toStringAsFixed(2)}',
          style: const pw.TextStyle(fontSize: 9),
        ),
      ],
      if (econ.cost > 0 || econ.revenue > 0) ...[
        _h('Экономика сезона'),
        for (final e in econ.byCat.entries) _kv(e.key, money(e.value, s.currency)),
        _kv('Затраты всего', '${money(econ.cost, s.currency)} (${money(econ.costHa, s.currency)}/га)'),
        if (econ.revenue > 0) _kv('Выручка', money(econ.revenue, s.currency)),
        if (econ.revenue > 0) _kv('Маржа', '${money(econ.margin, s.currency)} (${money(econ.marginHa, s.currency)}/га)'),
      ],
      _h('Координаты поворотных точек (WGS-84)'),
      pw.TableHelper.fromTextArray(
        headers: ['№', 'Широта', 'Долгота'],
        data: [
          for (var i = 0; i < f.points.length; i++)
            ['${i + 1}', f.points[i].latitude.toStringAsFixed(6), f.points[i].longitude.toStringAsFixed(6)]
        ],
        headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8),
        cellStyle: const pw.TextStyle(fontSize: 8),
        headerDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFE9F0D4)),
      ),
    ],
  ));
  return doc.save();
}
