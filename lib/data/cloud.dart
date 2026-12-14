import 'dart:convert';

import 'package:http/http.dart' as http;

import '../map/tiles.dart' show sharedClient;
import 'backup.dart';
import 'secure.dart';
import 'storage.dart';

/// Облачное хранилище по WebDAV: Яндекс Диск (пароль приложения), Облако Mail.ru, Nextcloud, Synology.
/// Пароль хранится в защищённом хранилище телефона.
class Cloud {
  static const passKey = 'cloud_password';

  static const presets = <(String, String)>[
    ('Яндекс Диск', 'https://webdav.yandex.ru'),
    ('Облако Mail.ru', 'https://webdav.cloud.mail.ru'),
    ('Nextcloud / свой сервер', 'https://'),
  ];

  static Future<Map<String, String>> _auth(AppSettings s) async {
    final p = await Secure.read(passKey) ?? '';
    if (s.cloudLogin.isEmpty || p.isEmpty) throw CloudError('Укажите логин и пароль облака: Настройки → Облако');
    return {'Authorization': 'Basic ${base64Encode(utf8.encode('${s.cloudLogin}:$p'))}'};
  }

  static String _base(AppSettings s) => s.cloudUrl.endsWith('/') ? s.cloudUrl.substring(0, s.cloudUrl.length - 1) : s.cloudUrl;

  static Uri _dir(AppSettings s) => Uri.parse('${_base(s)}/${Uri.encodeComponent(s.cloudFolder)}/');
  static Uri _file(AppSettings s, String name) =>
      Uri.parse('${_base(s)}/${Uri.encodeComponent(s.cloudFolder)}/${Uri.encodeComponent(name)}');

  static Future<http.Response> _send(String method, Uri u, Map<String, String> h, [List<int>? body]) async {
    final r = http.Request(method, u)..headers.addAll(h);
    if (body != null) r.bodyBytes = body;
    final st = await sharedClient.send(r).timeout(const Duration(minutes: 3));
    return http.Response.fromStream(st);
  }

  static String _err(int code) => switch (code) {
        401 => 'Неверный логин или пароль (для Яндекса нужен пароль приложения «Файлы»)',
        403 => 'Доступ запрещён',
        404 => 'Папка не найдена',
        507 => 'В облаке закончилось место',
        _ => 'Облако ответило кодом $code',
      };

  static Future<void> _ensureDir(AppSettings s, Map<String, String> h) async {
    final r = await _send('MKCOL', _dir(s), h);
    // 201 — создана, 405 — уже есть
    if (r.statusCode != 201 && r.statusCode != 405 && r.statusCode != 200) throw CloudError(_err(r.statusCode));
  }

  /// Проверка подключения.
  static Future<void> test(AppSettings s) async {
    final h = await _auth(s);
    await _ensureDir(s, h);
    await list(s);
  }

  static Future<void> upload(AppSettings s, String name, List<int> bytes) async {
    final h = await _auth(s);
    await _ensureDir(s, h);
    final r = await _send('PUT', _file(s, name), {...h, 'Content-Type': 'application/octet-stream'}, bytes);
    if (r.statusCode < 200 || r.statusCode >= 300) throw CloudError(_err(r.statusCode));
  }

  static Future<List<int>> download(AppSettings s, String name) async {
    final h = await _auth(s);
    final r = await _send('GET', _file(s, name), h);
    if (r.statusCode != 200) throw CloudError(_err(r.statusCode));
    return r.bodyBytes;
  }

  /// Файл из облака или null, если его ещё нет.
  static Future<List<int>?> downloadOrNull(AppSettings s, String name) async {
    final h = await _auth(s);
    final r = await _send('GET', _file(s, name), h);
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200) throw CloudError(_err(r.statusCode));
    return r.bodyBytes;
  }

  static Future<void> delete(AppSettings s, String name) async {
    final h = await _auth(s);
    await _send('DELETE', _file(s, name), h);
  }

  /// Файлы в папке приложения: (имя, дата изменения, размер), новые сверху.
  static Future<List<(String, DateTime?, int)>> list(AppSettings s) async {
    final h = await _auth(s);
    final r = await _send('PROPFIND', _dir(s), {...h, 'Depth': '1', 'Content-Type': 'application/xml'},
        utf8.encode('<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:allprop/></d:propfind>'));
    if (r.statusCode == 404) return [];
    if (r.statusCode != 207 && r.statusCode != 200) throw CloudError(_err(r.statusCode));
    final xml = utf8.decode(r.bodyBytes, allowMalformed: true);
    final out = <(String, DateTime?, int)>[];
    for (final m in RegExp(r'<(?:\w+:)?response\b.*?</(?:\w+:)?response>', dotAll: true).allMatches(xml)) {
      final block = m.group(0)!;
      final href = RegExp(r'<(?:\w+:)?href>(.*?)</(?:\w+:)?href>', dotAll: true).firstMatch(block)?.group(1)?.trim() ?? '';
      if (href.endsWith('/')) continue; // сама папка
      final name = Uri.decodeComponent(href.split('/').where((x) => x.isNotEmpty).last);
      final mod = RegExp(r'<(?:\w+:)?getlastmodified>(.*?)</', dotAll: true).firstMatch(block)?.group(1);
      final len = int.tryParse(RegExp(r'<(?:\w+:)?getcontentlength>(\d+)</').firstMatch(block)?.group(1) ?? '') ?? 0;
      out.add((name, mod == null ? null : _httpDate(mod), len));
    }
    out.sort((a, b) => (b.$2 ?? DateTime(2000)).compareTo(a.$2 ?? DateTime(2000)));
    return out;
  }

  static DateTime? _httpDate(String s) {
    // RFC 1123: "Sun, 13 Dec 2026 10:20:30 GMT"
    const mon = {'Jan': 1, 'Feb': 2, 'Mar': 3, 'Apr': 4, 'May': 5, 'Jun': 6, 'Jul': 7, 'Aug': 8, 'Sep': 9, 'Oct': 10, 'Nov': 11, 'Dec': 12};
    final m = RegExp(r'(\d{1,2}) (\w{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2})').firstMatch(s);
    if (m == null) return DateTime.tryParse(s);
    return DateTime.utc(int.parse(m.group(3)!), mon[m.group(2)] ?? 1, int.parse(m.group(1)!), int.parse(m.group(4)!),
            int.parse(m.group(5)!), int.parse(m.group(6)!))
        .toLocal();
  }

  /// Резервная копия в облако. Хранятся последние [keep] копий.
  static Future<String> backupNow(AppSettings s, {int keep = 10}) async {
    final name = backupFileName();
    await upload(s, name, await backupBytes(s));
    s.cloudLast = DateTime.now().toIso8601String();
    await s.save();
    try {
      final old = (await list(s)).where((f) => f.$1.startsWith('FieldMeasure_backup_')).toList();
      for (final f in old.skip(keep)) {
        await delete(s, f.$1);
      }
    } catch (_) {}
    return name;
  }

  /// Автокопия при запуске, если пора по расписанию.
  static Future<void> autoBackup(AppSettings s) async {
    if (s.cloudAutoDays <= 0 || s.cloudLogin.isEmpty) return;
    final last = DateTime.tryParse(s.cloudLast);
    if (last != null && DateTime.now().difference(last).inHours < s.cloudAutoDays * 24 - 2) return;
    try {
      await backupNow(s);
    } catch (_) {}
  }
}

class CloudError implements Exception {
  final String msg;
  CloudError(this.msg);
  @override
  String toString() => msg;
}
