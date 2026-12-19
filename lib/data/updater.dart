import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import '../version.dart';
import 'secure.dart';
import 'storage.dart';

/// Файл релиза на GitHub.
class ReleaseAsset {
  final int id;
  final String name;
  final int size;
  final String url; // browser_download_url
  final String digest;
  ReleaseAsset(this.id, this.name, this.size, this.url, [this.digest = '']);
}

/// Найденная новая версия.
class UpdateInfo {
  final String version;
  final String title;
  final String notes;
  final String pageUrl;
  final DateTime? date;
  final List<ReleaseAsset> assets;
  UpdateInfo(this.version, this.title, this.notes, this.pageUrl, this.date, this.assets);
}

class UpdateError implements Exception {
  final String message;
  UpdateError(this.message);
  @override
  String toString() => message;
}

/// Обновление из релизов GitHub: проверка, загрузка и установка APK поверх текущей версии.
class Updater {
  static const defaultRepo = 'finnet2226/field-measure';
  static const tokenKey = 'gh_token';
  static const _ch = MethodChannel('fm/native');

  /// Сравнение версий «4.7.1-b1500000» и «4.10.0»: >0 — a новее.
  /// Сначала номер версии, при равенстве — номер сборки (b…).
  static int compare(String a, String b) {
    List<int> p(String v) {
      final s = v.trim().replaceFirst(RegExp(r'^[vV]'), '');
      final base = s.split(RegExp(r'[-+]')).first.split('.').map((e) => int.tryParse(e) ?? 0).toList();
      while (base.length < 3) {
        base.add(0);
      }
      final b = RegExp(r'-b(\d+)').firstMatch(s);
      return [...base.take(3), int.tryParse(b?.group(1) ?? '') ?? 0];
    }

    final x = p(a), y = p(b);
    for (var i = 0; i < 4; i++) {
      final d = x[i] - y[i];
      if (d != 0) return d;
    }
    return 0;
  }

  /// Версия для показа: «4.7.1 (сборка 1500000)».
  static String pretty(String v) {
    final m = RegExp(r'^v?([0-9.]+)(?:-b(\d+))?').firstMatch(v.trim());
    if (m == null) return v;
    return m.group(2) == null ? m.group(1)! : '${m.group(1)} (сборка ${m.group(2)})';
  }

  static String _repo(AppSettings s) {
    final r = s.updateRepo.trim().replaceFirst(RegExp(r'^https?://github\.com/'), '').replaceAll(RegExp(r'/+$'), '');
    return r.isEmpty ? defaultRepo : r;
  }

  static Future<Map<String, String>> _headers({bool binary = false}) async {
    final t = (await Secure.read(tokenKey))?.trim() ?? '';
    return {
      'Accept': binary ? 'application/octet-stream' : 'application/vnd.github+json',
      'User-Agent': 'FieldMeasure/$appVersion',
      'X-GitHub-Api-Version': '2022-11-28',
      if (t.isNotEmpty) 'Authorization': 'Bearer $t',
    };
  }

  static HttpClient _client() => HttpClient()..connectionTimeout = const Duration(seconds: 20);

  static Future<(int, String)> _get(Uri u, Map<String, String> h) async {
    final c = _client();
    try {
      final rq = await c.getUrl(u);
      rq.followRedirects = false;
      h.forEach(rq.headers.set);
      final rs = await rq.close().timeout(const Duration(seconds: 30));
      return (rs.statusCode, await rs.transform(utf8.decoder).join());
    } finally {
      c.close(force: true);
    }
  }

  /// Последний релиз. null — новее текущей версии нет.
  static Future<UpdateInfo?> check(AppSettings s, {bool force = false}) async {
    final repo = _repo(s);
    if (!RegExp(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$').hasMatch(repo)) throw UpdateError('Неверный репозиторий');
    final (code, body) = await _get(Uri.parse('https://api.github.com/repos/$repo/releases/latest'), await _headers());
    s.updateLastCheck = DateTime.now().millisecondsSinceEpoch;
    await s.save();
    if (code == 404) {
      final hasToken = ((await Secure.read(tokenKey)) ?? '').isNotEmpty;
      throw UpdateError(hasToken
          ? 'Релизов пока нет. Они появятся после следующей сборки на GitHub с шагом «Релиз».'
          : 'Релиз не найден. Если репозиторий $repo закрытый — укажите токен GitHub в настройках обновления.');
    }
    if (code == 401) throw UpdateError('Токен GitHub неверный или просрочен');
    if (code == 403) throw UpdateError('GitHub временно ограничил запросы. Попробуйте позже');
    if (code != 200) throw UpdateError('GitHub ответил $code');
    final j = jsonDecode(body) as Map<String, dynamic>;
    final tag = '${j['tag_name'] ?? ''}';
    final ver = tag.replaceFirst(RegExp(r'^[vV]'), '');
    if (ver.isEmpty || j['draft'] == true || j['prerelease'] == true) throw UpdateError('Нет стабильного релиза');
    if (!force && compare(ver, appVersion) <= 0) return null;
    return UpdateInfo(
      ver,
      '${j['name'] ?? tag}',
      '${j['body'] ?? ''}',
      '${j['html_url'] ?? 'https://github.com/$repo/releases'}',
      DateTime.tryParse('${j['published_at']}'),
      [
        for (final a in (j['assets'] as List? ?? const []).whereType<Map>())
          ReleaseAsset((a['id'] as num).toInt(), '${a['name']}', (a['size'] as num? ?? 0).toInt(), '${a['browser_download_url']}', '${a['digest'] ?? ''}'),
      ],
    );
  }

  /// Подходящий файл для этого устройства.
  static Future<ReleaseAsset?> pickAsset(UpdateInfo u) async {
    if (Platform.isWindows) {
      // установщик удобнее: сам закрывает программу и ставит новую версию поверх
      return u.assets.where((a) => a.name.toLowerCase().endsWith('setup.exe')).firstOrNull ??
          u.assets.where((a) => a.name.toLowerCase().endsWith('.zip') && a.name.toLowerCase().contains('windows')).firstOrNull;
    }
    final apks = u.assets.where((a) => a.name.toLowerCase().endsWith('.apk')).toList();
    if (apks.isEmpty) return null;
    List<String> abis = [];
    try {
      abis = ((await _ch.invokeMethod<List<dynamic>>('abis')) ?? []).map((e) => '$e').toList();
    } catch (_) {}
    for (final abi in abis) {
      final hit = apks.where((a) => a.name.contains(abi)).firstOrNull;
      if (hit != null) return hit;
    }
    // универсальный — без указания архитектуры в имени
    return apks.where((a) => !RegExp(r'arm64|armeabi|x86').hasMatch(a.name)).firstOrNull ?? apks.first;
  }

  /// Загрузка файла с прогрессом 0..1. Для закрытого репозитория — через API с токеном.
  static Future<File> download(ReleaseAsset a, void Function(double) progress) async {
    final dir = Directory('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}updates');
    await dir.create(recursive: true);
    if (!RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(a.name) || a.name == '.' || a.name == '..' || !RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(a.digest) || a.size <= 0 || a.size > 500 * 1024 * 1024) {
      throw UpdateError('Некорректный файл релиза или нет контрольной суммы');
    }
    final file = File('${dir.path}${Platform.pathSeparator}${a.name}');
    Future<bool> valid(File f) async => await f.exists() && await f.length() == a.size &&
        'sha256:${await sha256.bind(f.openRead()).first}' == a.digest;
    if (await valid(file)) { progress(1); return file; }
    final part = File('${file.path}.part');
    final h = await _headers(binary: true);
    final hasToken = h.containsKey('Authorization');
    var uri = hasToken ? Uri.parse('https://api.github.com/repos/${a.url.split('/')[3]}/${a.url.split('/')[4]}/releases/assets/${a.id}') : Uri.parse(a.url);
    final c = _client();
    try {
      // переходы по ссылкам вручную: токен уходит только на github.com, не на хранилище файлов
      for (var hop = 0; hop < 6; hop++) {
        final rq = await c.getUrl(uri);
        rq.followRedirects = false;
        if (uri.scheme != 'https') throw UpdateError('Небезопасная ссылка');
        if (uri.host == 'api.github.com' || uri.host == 'github.com') {
          h.forEach(rq.headers.set);
        } else {
          rq.headers.set('User-Agent', h['User-Agent']!);
        }
        final rs = await rq.close();
        if (rs.isRedirect || (rs.statusCode >= 300 && rs.statusCode < 400)) {
          final loc = rs.headers.value(HttpHeaders.locationHeader);
          await rs.drain<void>();
          if (loc == null) throw UpdateError('Неверная ссылка на файл');
          uri = uri.resolve(loc);
          continue;
        }
        if (rs.statusCode != 200) {
          await rs.drain<void>();
          throw UpdateError('Загрузка: ответ ${rs.statusCode}');
        }
        final total = rs.contentLength > 0 ? rs.contentLength : a.size;
        final sink = part.openWrite();
        var got = 0;
        try {
          await for (final chunk in rs) {
            sink.add(chunk);
            got += chunk.length;
            if (got > a.size) throw UpdateError('Размер файла превышен');
            if (total > 0) progress(got / total);
          }
        } finally {
          await sink.close();
        }
        if (a.size > 0 && got != a.size) throw UpdateError('Файл загрузился не полностью ($got из ${a.size} байт)');
        if (!await valid(part)) throw UpdateError('Контрольная сумма файла не совпала');
        if (await file.exists()) await file.delete();
        return await part.rename(file.path);
      }
      throw UpdateError('Слишком много переадресаций');
    } finally {
      c.close(force: true);
      if (await part.exists()) await part.delete();
    }
  }

  /// Установка APK. Возвращает 'ok', 'perm' (нужно разрешить установку) или текст ошибки.
  static Future<String> install(File apk) async {
    if (Platform.isWindows && apk.path.toLowerCase().endsWith('.exe')) {
      try {
        await Process.start(apk.path, const [], mode: ProcessStartMode.detached);
        exit(0); // установщик заменит файлы закрытой программы
      } catch (e) {
        return 'Не удалось запустить установщик: $e';
      }
    }
    try {
      return (await _ch.invokeMethod<String>('installApk', {'path': apk.path})) ?? 'error';
    } on MissingPluginException {
      return 'Установка недоступна на этом устройстве';
    } catch (e) {
      return '$e';
    }
  }

  /// Тихая проверка при запуске (не чаще раза в сутки). Возвращает найденный релиз.
  static Future<UpdateInfo?> autoCheck(AppSettings s) async {
    if (!s.updateAuto) return null;
    final last = DateTime.fromMillisecondsSinceEpoch(s.updateLastCheck);
    if (DateTime.now().difference(last) < const Duration(hours: 20)) return null;
    try {
      final u = await check(s);
      if (u == null || s.updateSkip == u.version) return null;
      return u;
    } catch (_) {
      return null;
    }
  }
}
