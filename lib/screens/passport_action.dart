import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'dart:typed_data';
import 'package:share_plus/share_plus.dart';

import '../data/cloud.dart';
import '../data/passport_pdf.dart';
import '../data/storage.dart';
import '../ui/widgets.dart';

/// Сформировать паспорт поля в PDF и отправить: «Поделиться» или в облако.
Future<void> passportAction(BuildContext context, FieldRecord f, AppSettings s) async {
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(const SnackBar(content: Text('Формирую паспорт поля…'), duration: Duration(seconds: 2)));
  List<int> bytes;
  try {
    final all = (await FieldStore.load()).where((x) => x.type == MeasureType.area).toList();
    bytes = await fieldPassportPdf(f, all, s);
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Не удалось сформировать PDF: $e')));
    return;
  }
  final safe = f.name.replaceAll(RegExp(r'[^\w\-а-яА-ЯёЁ ]'), '_');
  final name = 'Паспорт_${safe}_${f.season}.pdf';
  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(bytes);
  if (!context.mounted) return;
  final cloudReady = s.cloudLogin.isNotEmpty;
  final act = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(title: Text(name), subtitle: Text('${(bytes.length / 1024).toStringAsFixed(0)} КБ')),
        ListTile(
          leading: const Icon(Icons.print),
          title: const Text('Печать'),
          subtitle: const Text('На принтер или в PDF через системный диалог печати'),
          onTap: () => Navigator.pop(ctx, 'print'),
        ),
        ListTile(
          leading: const Icon(Icons.share_outlined),
          title: const Text('Поделиться / сохранить'),
          subtitle: const Text('WhatsApp, Telegram, почта, Google Диск, файлы'),
          onTap: () => Navigator.pop(ctx, 'share'),
        ),
        ListTile(
          leading: const Icon(Icons.cloud_upload),
          title: const Text('В облако'),
          subtitle: Text(cloudReady ? s.cloudUrl : 'Настройте облако: Настройки → Облако'),
          enabled: cloudReady,
          onTap: () => Navigator.pop(ctx, 'cloud'),
        ),
      ]),
    ),
  );
  if (act == 'print') {
    try {
      await Printing.layoutPdf(name: name, onLayout: (_) async => Uint8List.fromList(bytes));
    } catch (e) {
      if (context.mounted) toast(context, 'Печать недоступна: $e');
    }
  } else if (act == 'share') {
    await Share.shareXFiles([XFile(file.path, mimeType: 'application/pdf')], text: 'Паспорт поля «${f.name}»');
  } else if (act == 'cloud') {
    try {
      await Cloud.upload(s, name, bytes);
      if (context.mounted) toast(context, 'Паспорт отправлен в облако');
    } catch (e) {
      if (context.mounted) toast(context, 'Облако: $e');
    }
  }
}
