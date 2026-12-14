import 'dart:io';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';

import '../app_bus.dart';
import '../data/importers.dart';
import '../data/storage.dart';
import 'theme.dart';
import 'widgets.dart';

/// ПК: перетаскивание файлов KML, KMZ, SHP (zip или набор), GeoJSON, GPX, DXF, CSV прямо в окно.
class FileDropZone extends StatefulWidget {
  final AppSettings settings;
  final Widget child;
  const FileDropZone({super.key, required this.settings, required this.child});

  @override
  State<FileDropZone> createState() => _FileDropZoneState();
}

class _FileDropZoneState extends State<FileDropZone> {
  bool _over = false;

  static bool get _desktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  Future<void> _drop(DropDoneDetails d) async {
    setState(() => _over = false);
    final named = <String, Uint8List>{};
    for (final f in d.files) {
      try {
        named[f.name.toLowerCase()] = await f.readAsBytes();
      } catch (_) {}
    }
    if (named.isEmpty || !mounted) return;
    try {
      final res = await importNamedFiles(context, named);
      if (!mounted || res == null) return;
      if (res.isEmpty) {
        toast(context, 'В файлах не найдено объектов');
        return;
      }
      for (final r in res) {
        if (r.season.isEmpty) r.season = widget.settings.currentSeason;
      }
      await FieldStore.addAll(res);
      AppBus.changed();
      if (mounted) toast(context, 'Импортировано: ${res.length}');
      AppBus.showOnMap(FieldAction(res));
    } catch (e) {
      if (mounted) toast(context, 'Ошибка импорта: ${e.toString().replaceFirst('Exception: ', '')}');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_desktop) return widget.child;
    final a = Agro.of(context);
    return DropTarget(
      onDragEntered: (_) => setState(() => _over = true),
      onDragExited: (_) => setState(() => _over = false),
      onDragDone: _drop,
      child: Stack(children: [
        widget.child,
        if (_over)
          Positioned.fill(
            child: IgnorePointer(
              child: Container(
                color: Colors.black.withValues(alpha: .45),
                alignment: Alignment.center,
                child: Container(
                  padding: const EdgeInsets.all(28),
                  decoration: BoxDecoration(
                    color: a.mapPanel,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: Brand.goldLight, width: 3),
                  ),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.file_download, size: 56, color: a.accent),
                    const SizedBox(height: 10),
                    Text('Отпустите файлы, чтобы добавить поля',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: a.onMapPanel)),
                    Text('KML, KMZ, SHP, GeoJSON, GPX, DXF, CSV', style: TextStyle(color: a.muted)),
                  ]),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}
