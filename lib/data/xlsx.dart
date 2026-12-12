import 'dart:convert';

import 'package:archive/archive.dart';

import '../agro/agro_store.dart';
import 'storage.dart';

/// Минимальная книга Excel (.xlsx) без сторонних пакетов: лист «Поля» и лист «Журнал работ».

String _x(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]'), '');

String _col(int i) {
  var n = i + 1, s = '';
  while (n > 0) {
    final m = (n - 1) % 26;
    s = String.fromCharCode(65 + m) + s;
    n = (n - 1) ~/ 26;
  }
  return s;
}

/// Значение ячейки: num — число, String — текст, null — пусто.
String _sheet(List<String> head, List<List<Object?>> rows, List<double> widths) {
  final b = StringBuffer()
    ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
    ..write('<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">')
    ..write('<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>')
    ..write('<cols>');
  for (var i = 0; i < widths.length; i++) {
    b.write('<col min="${i + 1}" max="${i + 1}" width="${widths[i]}" customWidth="1"/>');
  }
  b.write('</cols><sheetData>');
  void row(int r, List<Object?> cells, {bool header = false}) {
    b.write('<row r="$r">');
    for (var i = 0; i < cells.length; i++) {
      final v = cells[i];
      final ref = '${_col(i)}$r';
      final st = header ? ' s="1"' : (v is double ? ' s="2"' : '');
      if (v == null) continue;
      if (v is num) {
        b.write('<c r="$ref"$st><v>${v is double ? (v.isFinite ? v.toStringAsFixed(4) : '0') : v}</v></c>');
      } else {
        b.write('<c r="$ref" t="inlineStr"$st><is><t xml:space="preserve">${_x('$v')}</t></is></c>');
      }
    }
    b.write('</row>');
  }

  row(1, head, header: true);
  for (var i = 0; i < rows.length; i++) {
    row(i + 2, rows[i]);
  }
  b.write('</sheetData>');
  if (rows.isNotEmpty) b.write('<autoFilter ref="A1:${_col(head.length - 1)}${rows.length + 1}"/>');
  b.write('</worksheet>');
  return b.toString();
}

const _styles = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
    '<numFmts count="1"><numFmt numFmtId="164" formatCode="0.00"/></numFmts>'
    '<fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts>'
    '<fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>'
    '<fill><patternFill patternType="solid"><fgColor rgb="FFE9F0D4"/><bgColor indexed="64"/></patternFill></fill></fills>'
    '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
    '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
    '<cellXfs count="3"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
    '<xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/>'
    '<xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/></cellXfs>'
    '<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>'
    '</styleSheet>';

String _d(DateTime d) => '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';

Future<List<int>> fieldsXlsx(List<FieldRecord> fields) async {
  final agro = await AgroStore.load();
  final head = [
    'Название', 'Тип', 'Группа', 'Сезон', 'Культура', 'Площадь, га', 'Брутто, га', 'Вырезы, га', 'Периметр/длина, м',
    'Частей', 'Широта центра', 'Долгота центра', 'Урожайность, ц/га', 'Валовой сбор, т', 'Рейсов', 'Работ в журнале',
    'Архив', 'Заметка', 'Создано', 'Изменено',
  ];
  final rows = <List<Object?>>[];
  for (final f in fields) {
    final ha = f.area / 10000;
    final h = agro.harvests[f.id];
    final y = h?.yieldCha(ha);
    rows.add([
      f.name,
      switch (f.type) { MeasureType.area => 'поле', MeasureType.distance => 'линия', MeasureType.poi => 'точка' },
      f.group,
      f.season,
      f.crop,
      f.type == MeasureType.area ? ha : null,
      f.type == MeasureType.area ? f.grossArea / 10000 : null,
      f.type == MeasureType.area ? f.holesArea / 10000 : null,
      f.type == MeasureType.poi ? null : f.perimeter,
      f.allParts.length,
      f.center.latitude,
      f.center.longitude,
      y,
      h == null ? null : h.grossT(ha),
      h?.loads.length,
      agro.worksFor(f).length,
      f.archived ? 'да' : '',
      f.note,
      _d(f.created),
      _d(f.updated),
    ]);
  }
  final ids = fields.map((f) => f.id).toSet();
  final lines = fields.map((f) => '${f.lineage}|${f.season}').toSet();
  final works = agro.works.where((w) => ids.contains(w.fieldId) || lines.contains('${w.lineage}|${w.season}')).toList()
    ..sort((a, b) => a.date.compareTo(b.date));
  final byId = {for (final f in fields) f.id: f};
  final wHead = ['Дата', 'Поле', 'Сезон', 'Вид работы', 'Операция', 'Препарат/материал', 'Норма', 'Ед.', 'Площадь, га',
      'Расход всего', 'Техника', 'Механизатор', 'Источник', 'Заметка'];
  final wRows = <List<Object?>>[
    for (final w in works)
      [
        _d(w.date),
        byId[w.fieldId]?.name ?? '',
        w.season,
        workKindNames[w.kind],
        w.operation,
        w.product,
        w.rate,
        w.rateUnit,
        w.areaHa,
        w.total,
        w.machine,
        w.operator,
        w.source == 'fort' ? 'Fort Monitor' : '',
        w.note,
      ]
  ];

  return buildXlsx([
    ('Поля', head, rows, [28, 8, 16, 8, 18, 12, 12, 11, 14, 8, 13, 13, 14, 14, 8, 10, 7, 30, 11, 11]),
    ('Журнал работ', wHead, wRows, [11, 24, 8, 20, 20, 26, 9, 8, 11, 12, 18, 18, 12, 30]),
  ]);
}

/// Книга Excel из нескольких листов: (имя, заголовки, строки, ширины колонок).
List<int> buildXlsx(List<(String, List<String>, List<List<Object?>>, List<double>)> sheets) {
  final n = sheets.length;
  final files = <String, String>{
    '[Content_Types].xml': '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '${[for (var i = 1; i <= n; i++) '<Override PartName="/xl/worksheets/sheet$i.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'].join()}'
        '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
        '</Types>',
    '_rels/.rels': '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
        '</Relationships>',
    'xl/workbook.xml': '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>'
        '${[for (var i = 1; i <= n; i++) '<sheet name="${_x(sheets[i - 1].$1)}" sheetId="$i" r:id="rId$i"/>'].join()}'
        '</sheets></workbook>',
    'xl/_rels/workbook.xml.rels': '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '${[for (var i = 1; i <= n; i++) '<Relationship Id="rId$i" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet$i.xml"/>'].join()}'
        '<Relationship Id="rId${n + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
        '</Relationships>',
    'xl/styles.xml': _styles,
    for (var i = 1; i <= n; i++) 'xl/worksheets/sheet$i.xml': _sheet(sheets[i - 1].$2, sheets[i - 1].$3, sheets[i - 1].$4),
  };
  final arch = Archive();
  for (final e in files.entries) {
    final data = utf8.encode(e.value);
    arch.addFile(ArchiveFile(e.key, data.length, data));
  }
  return ZipEncoder().encode(arch) ?? <int>[];
}
