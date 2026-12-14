import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path_provider/path_provider.dart';

/// Дисковый кэш спутниковых картинок и растров: повторное открытие поля — без загрузки из сети.
/// Ключ включает поле, дату его изменения, дату снимка и индекс, поэтому правка контура даёт новую картинку.
class ImgCache {
  static const _maxBytes = 200 * 1024 * 1024; // 200 МБ
  static Directory? _dir;

  static Future<Directory> _folder() async {
    final d = _dir;
    if (d != null) return d;
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}imgcache');
    await dir.create(recursive: true);
    return _dir = dir;
  }

  static Future<Uint8List> get(String key, Future<Uint8List> Function() fetch, {Duration maxAge = const Duration(days: 90)}) async {
    File? f;
    try {
      final dir = await _folder();
      final name = crypto.sha1.convert(utf8.encode(key)).toString();
      f = File('${dir.path}${Platform.pathSeparator}$name.bin');
      if (await f.exists()) {
        final st = await f.stat();
        if (DateTime.now().difference(st.modified) < maxAge && st.size > 0) return await f.readAsBytes();
      }
    } catch (_) {
      f = null;
    }
    final b = await fetch();
    if (f != null && b.isNotEmpty) {
      try {
        await f.writeAsBytes(b, flush: true);
        _trimSoon();
      } catch (_) {}
    }
    return b;
  }

  static bool _trimming = false;

  /// Держим кэш в пределах 200 МБ: удаляются самые старые файлы.
  static void _trimSoon() {
    if (_trimming) return;
    _trimming = true;
    Future.delayed(const Duration(seconds: 5), () async {
      try {
        final dir = await _folder();
        final files = <(File, int, DateTime)>[];
        var total = 0;
        await for (final e in dir.list()) {
          if (e is File) {
            final st = await e.stat();
            files.add((e, st.size, st.modified));
            total += st.size;
          }
        }
        if (total > _maxBytes) {
          files.sort((a, b) => a.$3.compareTo(b.$3));
          for (final f in files) {
            if (total <= _maxBytes * 0.8) break;
            try {
              await f.$1.delete();
              total -= f.$2;
            } catch (_) {}
          }
        }
      } catch (_) {}
      _trimming = false;
    });
  }

  /// Размер кэша и очистка (Настройки → Офлайн-карты).
  static Future<int> size() async {
    var total = 0;
    try {
      await for (final e in (await _folder()).list()) {
        if (e is File) total += (await e.stat()).size;
      }
    } catch (_) {}
    return total;
  }

  static Future<void> clear() async {
    try {
      final d = await _folder();
      await d.delete(recursive: true);
      _dir = null;
    } catch (_) {}
  }
}
