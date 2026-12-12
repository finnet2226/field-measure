import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'export.dart' show isDesktop;
import 'storage.dart';

/// Резервная копия: все замеры, фото и настройки в одном ZIP-файле.
Future<String?> createBackup(AppSettings settings) async {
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
  final st = utf8.encode(jsonEncode(settings.toJson()));
  arch.addFile(ArchiveFile('settings.json', st.length, st));
  final List<int>? zip = ZipEncoder().encode(arch);
  final bytes = zip ?? <int>[];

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
  final r = await FilePicker.platform.pickFiles(type: FileType.any, withData: true);
  if (r == null || r.files.isEmpty) return null;
  final pf = r.files.first;
  List<int>? bytes = pf.bytes;
  if (bytes == null && pf.path != null) bytes = await File(pf.path!).readAsBytes();
  if (bytes == null) throw Exception('Не удалось прочитать файл');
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
  var st = false;
  final sf = find('settings.json');
  if (withSettings && sf != null) {
    settings.applyJson(jsonDecode(utf8.decode(sf.content as List<int>)) as Map<String, dynamic>);
    await settings.save();
    st = true;
  }
  return RestoreResult(recs.length, st);
}
