import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Папки приложения.
///
/// Телефон: данные — в папке документов приложения (как раньше).
/// Windows/ПК: данные — в AppData (папка «Документы» может быть перенесена в OneDrive,
/// отсутствовать или быть недоступной), файлы для пользователя — в «Документы\FieldMeasure»
/// с запасным вариантом «Загрузки» или AppData.
class AppDirs {
  static Directory? _data;

  static bool get _desktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  /// Папка данных: fields.json, agro.json, треки. Всегда существует.
  static Future<Directory> data() async {
    final c = _data;
    if (c != null) return c;
    if (!_desktop) {
      final d = await getApplicationDocumentsDirectory();
      await d.create(recursive: true);
      return _data = d;
    }
    final d = await getApplicationSupportDirectory();
    await d.create(recursive: true);
    await _migrate(d);
    return _data = d;
  }

  /// Перенос данных прежних версий для ПК из «Документов» (один раз, если там что-то есть).
  static Future<void> _migrate(Directory to) async {
    final s = Platform.pathSeparator;
    if (await File('${to.path}${s}fields.json').exists()) return;
    try {
      final from = await getApplicationDocumentsDirectory();
      for (final n in ['fields.json', 'fields.json.bak', 'agro.json', 'agro.json.bak']) {
        final f = File('${from.path}$s$n');
        if (await f.exists()) await f.copy('${to.path}$s$n');
      }
      final tr = Directory('${from.path}${s}tracks');
      if (await tr.exists()) {
        final dst = Directory('${to.path}${s}tracks');
        await dst.create(recursive: true);
        await for (final e in tr.list()) {
          if (e is File) await e.copy('${dst.path}$s${e.uri.pathSegments.last}');
        }
      }
    } catch (_) {
      // «Документов» нет или нет доступа — переносить нечего
    }
  }

  /// Папка для файлов, которые пользователь откроет сам (экспорт, резервные копии на ПК).
  static Future<Directory> userFiles() async {
    final s = Platform.pathSeparator;
    Future<Directory?> tryDir(Future<Directory?> Function() base) async {
      try {
        final b = await base();
        if (b == null) return null;
        final d = Directory('${b.path}${s}FieldMeasure');
        await d.create(recursive: true);
        // проверка записи
        final probe = File('${d.path}$s.probe');
        await probe.writeAsString('1', flush: true);
        await probe.delete();
        return d;
      } catch (_) {
        return null;
      }
    }

    return await tryDir(getApplicationDocumentsDirectory) ??
        await tryDir(getDownloadsDirectory) ??
        (await tryDir(getApplicationSupportDirectory))!;
  }
}
