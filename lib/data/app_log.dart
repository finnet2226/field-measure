import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../version.dart';
import 'app_dirs.dart';
import 'storage.dart';

/// Журнал работы приложения (последние 300 событий и ошибок) — для отчёта об ошибке.
class AppLog {
  static final List<String> _lines = [];

  static void add(String tag, String text) {
    final t = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    // пароли и ключи в журнал не попадают
    final safe = text
        .replaceAll(RegExp(r'(password|pass|token|secret|key|Authorization)[=:]\s*\S+', caseSensitive: false), r'$1=***')
        .replaceAll(RegExp(r'Bearer\s+\S+'), 'Bearer ***');
    _lines.add('${two(t.hour)}:${two(t.minute)}:${two(t.second)} [$tag] $safe');
    if (_lines.length > 300) _lines.removeRange(0, _lines.length - 300);
  }

  /// Перехват всех необработанных ошибок.
  static void install() {
    final prev = FlutterError.onError;
    FlutterError.onError = (d) {
      add('flutter', '${d.exceptionAsString()}\n${d.stack.toString().split('\n').take(8).join('\n')}');
      prev?.call(d);
    };
    final prevP = WidgetsBinding.instance.platformDispatcher.onError;
    WidgetsBinding.instance.platformDispatcher.onError = (e, st) {
      add('error', '$e\n${st.toString().split('\n').take(8).join('\n')}');
      return prevP?.call(e, st) ?? false;
    };
    add('start', 'Запуск $appVersion · ${Platform.operatingSystem} ${Platform.operatingSystemVersion}');
  }

  static Future<String> report(AppSettings s, String userText) async {
    final b = StringBuffer()
      ..writeln('Отчёт об ошибке «Замер полей»')
      ..writeln('Версия: $appVersion')
      ..writeln('Система: ${Platform.operatingSystem} ${Platform.operatingSystemVersion}')
      ..writeln('Время: ${DateTime.now().toIso8601String()}')
      ..writeln();
    if (userText.trim().isNotEmpty) {
      b
        ..writeln('Что случилось:')
        ..writeln(userText.trim())
        ..writeln();
    }
    try {
      final all = await FieldStore.loadAll();
      b.writeln('Записей: ${all.length}, в корзине: ${all.where((e) => e.deleted).length}');
    } catch (e) {
      b.writeln('Записи не читаются: $e');
    }
    b
      ..writeln('Тема: ${s.themeMode}, шрифт: ${s.textScale}, кабина: ${s.cabMode}, одна рука: ${s.oneHand}')
      ..writeln('Подложка: ${s.baseMap}, кадастр: ${s.cadastre.name}')
      ..writeln('Облако: ${s.cloudLogin.isEmpty ? 'нет' : Uri.tryParse(s.cloudUrl)?.host}, синхронизация: ${s.syncEnabled}')
      ..writeln('Fort Monitor: ${s.fortEnabled}, агро: ${s.agroTab}')
      ..writeln()
      ..writeln('Журнал:');
    for (final l in _lines) {
      b.writeln(l);
    }
    return b.toString();
  }

  /// Собрать отчёт и отправить (телефон) или сохранить файлом (ПК).
  static Future<void> sendReport(BuildContext context, AppSettings s) async {
    final c = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Отчёт об ошибке'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Опишите, что делали и что пошло не так. К отчёту добавится журнал работы программы '
              '(без паролей и ключей).'),
          const SizedBox(height: 8),
          TextField(controller: c, minLines: 3, maxLines: 6, decoration: const InputDecoration(hintText: 'Например: нажал «Сохранить» — поле пропало')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Собрать')),
        ],
      ),
    );
    if (ok != true) return;
    final text = await report(s, c.text);
    final stamp = DateTime.now().toIso8601String().substring(0, 16).replaceAll(':', '-');
    final name = 'FieldMeasure_report_$stamp.txt';
    if (Platform.isAndroid || Platform.isIOS) {
      final f = File('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}$name');
      await f.writeAsString(text);
      await Share.shareXFiles([XFile(f.path, mimeType: 'text/plain')], text: 'Отчёт об ошибке «Замер полей»');
    } else {
      final dir = await AppDirs.userFiles();
      final f = File('${dir.path}${Platform.pathSeparator}$name');
      await f.writeAsString(text);
      await Clipboard.setData(ClipboardData(text: text));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          duration: const Duration(seconds: 8),
          content: Text('Отчёт сохранён: ${f.path}. Текст скопирован — можно вставить в сообщение.'),
        ));
      }
    }
  }
}
