import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_dirs.dart';

/// Связь с программой «Учёт хозяйства» на этом компьютере (Windows).
///
/// * «Открыть в Учёте хозяйства» — открывает страницу поля в программе по адресу 127.0.0.1;
///   порт программа оставляет в файле farm_port.txt в папке данных «Замер поля» при обмене.
/// * «Открыть в Замер поля» из «Учёта хозяйства» — программа кладёт open_request.json
///   с полем (lineage) в папку данных; файл проверяется раз в 2 секунды, поле открывается.
class FarmBridge {
  FarmBridge._();

  /// Поле (lineage), которое попросили открыть.
  static final openField = ValueNotifier<String?>(null);
  static Timer? _timer;

  static bool get supported => !kIsWeb && Platform.isWindows;

  static void start() {
    if (!supported || _timer != null) return;
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _check());
  }

  static Future<File> _file(String name) async {
    final dir = await AppDirs.data();
    return File('${dir.path}${Platform.pathSeparator}$name');
  }

  static Future<void> _check() async {
    try {
      final f = await _file('open_request.json');
      if (!await f.exists()) return;
      final raw = await f.readAsString();
      await f.delete();
      final j = jsonDecode(raw);
      if (j is! Map) return;
      final at = DateTime.tryParse('${j['at'] ?? ''}');
      if (at == null || DateTime.now().difference(at).inSeconds.abs() > 120) return;
      final lineage = '${j['field'] ?? ''}';
      if (lineage.isNotEmpty) {
        openField.value = null;
        openField.value = lineage;
      }
    } catch (_) {}
  }

  /// Есть ли «Учёт хозяйства» на этом компьютере (оставлял файл порта при обмене).
  static Future<int?> farmPort() async {
    if (!supported) return null;
    try {
      final f = await _file('farm_port.txt');
      if (!await f.exists()) return null;
      return int.tryParse((await f.readAsString()).trim());
    } catch (_) {
      return null;
    }
  }

  static Future<bool> openInFarm(String lineage) async {
    final port = await farmPort();
    if (port == null) return false;
    final uri = Uri.parse('http://127.0.0.1:$port/agro#zpfield=${Uri.encodeComponent(lineage)}');
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }
}
