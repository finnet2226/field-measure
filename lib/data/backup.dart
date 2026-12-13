import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_selector/file_selector.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../agro/agro_store.dart';
import 'export.dart' show isDesktop;
import 'storage.dart';

/// ZIP резервной копии: все замеры, фото, агро-данные и настройки.
Future<List<int>> backupBytes(AppSettings settings) async {
  final recs = await FieldStore.load();
  final arch = Archive();
  final out = <Map<String, dynamic>>[];
  var n = 0;
  for (final r in recs) {
    final j = r.toJson();
    final photos = <String>[];
    for (final p in r.photos) {
      final f = File(p);
      if (!await f.exists()) continue;
      final bytes = await f.readAsBytes();
      final ext = p.contains('.') ? p.substring(p.lastIndexOf('.')) : '.jpg';
      final name = 'photos/${n++}$ext';
      arch.addFile(ArchiveFile(name, bytes.length, bytes));
      photos.add(name);
    }
    j['photos'] = photos;
    out.add(j);
  }
  final data = utf8.encode(jsonEncode({'version': 2, 'created': DateTime.now().toIso8601String(), 'fields': out}));
  arch.addFile(ArchiveFile('data.json', data.length, data));
  final ag = utf8.encode(await AgroStore.exportJson());
  arch.addFile(ArchiveFile('agro.json', ag.length, ag));
  final st = utf8.encode(jsonEncode(settings.toJson()));
  arch.addFile(ArchiveFile('settings.json', st.length, st));
  final List<int>? zip = ZipEncoder().encode(arch);
  return zip ?? <int>[];
}

String backupFileName() {
  final stamp = DateTime.now().toIso8601String().substring(0, 16).replaceAll(':', '-');
  return 'FieldMeasure_backup_$stamp.zip';
}

/// Резервная копия: сохранить (ПК) или отправить (телефон).
Future<String?> createBackup(AppSettings settings) async {
  final bytes = await backupBytes(settings);
  final stamp = DateTime.now().toIso8601String().substring(0, 16).replaceAll(':', '-');
  final fileName = 'FieldMeasure_backup_$stamp.zip';
  if (isDesktop) {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}${Platform.pathSeparator}FieldMeasure');
    await dir.create(recursive: true);
    final f = File('${dir.path}${Platform.pathSeparator}$fileName');
    await f.writeAsBytes(bytes);
    return f.path;
  }
  final tmp = await getTemporaryDirectory();
  final f = File('${tmp.path}/$fileName');
  await f.writeAsBytes(bytes);
  await Share.shareXFiles([XFile(f.path, mimeType: 'application/zip')],
      text: 'Резервная копия «Замер полей»');
  return null;
}

class RestoreResult {
  final int fields;
  final bool settingsRestored;
  RestoreResult(this.fields, this.settingsRestored);
}

/// Восстановление. replace=true — заменить все замеры, иначе объединить (по id).
Future<RestoreResult?> restoreBackup(AppSettings settings, {required bool replace, required bool withSettings}) async {
  final XFile? pf = await openFile();
  if (pf == null) return null;
  final List<int> bytes = await pf.readAsBytes();
  return restoreFromBytes(settings, bytes, replace: replace, withSettings: withSettings);
}

/// Восстановление из байтов ZIP (файл или облако).
Future<RestoreResult> restoreFromBytes(AppSettings settings, List<int> bytes,
    {required bool replace, required bool withSettings}) async {
  final arch = ZipDecoder().decodeBytes(bytes);
  ArchiveFile? find(String name) {
    for (final f in arch.files) {
      if (f.name == name) return f;
    }
    return null;
  }

  final dataFile = find('data.json');
  if (dataFile == null) throw Exception('Это не резервная копия «Замер полей» (нет data.json)');
  final data = jsonDecode(utf8.decode(dataFile.content as List<int>)) as Map<String, dynamic>;
  final photoDir = await FieldStore.photoDir();
  final recs = <FieldRecord>[];
  for (final j in (data['fields'] as List).cast<Map<String, dynamic>>()) {
    final paths = <String>[];
    for (final p in ((j['photos'] ?? []) as List).cast<String>()) {
      final af = find(p);
      if (af == null) continue;
      final ext = p.contains('.') ? p.substring(p.lastIndexOf('.')) : '.jpg';
      final dest = '${photoDir.path}${Platform.pathSeparator}${FieldStore.newId()}$ext';
      await File(dest).writeAsBytes(af.content as List<int>);
      paths.add(dest);
    }
    j['photos'] = paths;
    recs.add(FieldRecord.fromJson(j));
  }
  if (replace) {
    await FieldStore.saveAll(recs);
  } else {
    await FieldStore.upsertAll(recs);
  }
  final af = find('agro.json');
  if (af != null) {
    try {
      await AgroStore.importJson(utf8.decode(af.content as List<int>), replace: replace);
    } catch (_) {}
  }
  var st = false;
  final sf = find('settings.json');
  if (withSettings && sf != null) {
    settings.applyJson(jsonDecode(utf8.decode(sf.content as List<int>)) as Map<String, dynamic>);
    await settings.save();
    st = true;
  }
  return RestoreResult(recs.length, st);
}
