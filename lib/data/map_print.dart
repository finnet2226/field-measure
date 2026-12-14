import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

/// Печать видимой части карты: снимок экрана карты на листе A4 с заголовком и датой.
Future<void> printMapImage(RenderRepaintBoundary boundary, {required String title, String subtitle = ''}) async {
  final image = await boundary.toImage(pixelRatio: 2.0);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  if (data == null) throw Exception('Не удалось снять изображение карты');
  final png = data.buffer.asUint8List();
  final font = pw.Font.ttf(await rootBundle.load('assets/fonts/DejaVuSans.ttf'));
  final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/DejaVuSans-Bold.ttf'));
  final landscape = image.width > image.height;
  final doc = pw.Document(theme: pw.ThemeData.withFont(base: font, bold: bold));
  final now = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  doc.addPage(pw.Page(
    pageFormat: landscape ? PdfPageFormat.a4.landscape : PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(24),
    build: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Row(children: [
        pw.Expanded(child: pw.Text(title, style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold))),
        pw.Text('${two(now.day)}.${two(now.month)}.${now.year}', style: const pw.TextStyle(fontSize: 10)),
      ]),
      if (subtitle.isNotEmpty) pw.Text(subtitle, style: const pw.TextStyle(fontSize: 10)),
      pw.SizedBox(height: 8),
      pw.Expanded(child: pw.Center(child: pw.Image(pw.MemoryImage(png), fit: pw.BoxFit.contain))),
      pw.SizedBox(height: 6),
      pw.Text('Замер полей · Разработано К(Ф)Х Осёнов', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
    ]),
  ));
  final bytes = await doc.save();
  await Printing.layoutPdf(name: 'Карта_$title.pdf', onLayout: (_) async => Uint8List.fromList(bytes));
}
