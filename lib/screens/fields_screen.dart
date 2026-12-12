import 'package:flutter/material.dart';

import '../data/export.dart';
import '../data/storage.dart';
import '../geo/measure.dart';

class FieldsScreen extends StatefulWidget {
  const FieldsScreen({super.key});

  @override
  State<FieldsScreen> createState() => _FieldsScreenState();
}

class _FieldsScreenState extends State<FieldsScreen> {
  List<FieldRecord> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final items = await FieldStore.load();
    if (!mounted) return;
    setState(() {
      _items = items.reversed.toList();
      _loading = false;
    });
  }

  Future<void> _export(List<FieldRecord> list, bool kml) async {
    final path = await shareFields(list, kml: kml);
    if (path != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Сохранено: $path'), duration: const Duration(seconds: 6)),
      );
    }
  }

  Future<void> _rename(FieldRecord f) async {
    final c = TextEditingController(text: f.name);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Переименовать'),
        content: TextField(controller: c, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('OK')),
        ],
      ),
    );
    if (ok != true || c.text.trim().isEmpty) return;
    final all = await FieldStore.load();
    for (final e in all) {
      if (e.id == f.id) e.name = c.text.trim();
    }
    await FieldStore.saveAll(all);
    _reload();
  }

  Future<void> _delete(FieldRecord f) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Удалить «${f.name}»?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Удалить')),
        ],
      ),
    );
    if (ok != true) return;
    await FieldStore.remove(f.id);
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final total = _items.fold<double>(0, (s, f) => s + f.area);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Мои поля'),
        actions: [
          if (_items.isNotEmpty)
            PopupMenuButton<String>(
              icon: const Icon(Icons.ios_share),
              onSelected: (v) => _export(_items, v == 'kml'),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'kml', child: Text('Экспорт всех в KML')),
                PopupMenuItem(value: 'geojson', child: Text('Экспорт всех в GeoJSON')),
              ],
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? const Center(child: Text('Пока нет сохранённых полей'))
              : ListView(children: [
                  ListTile(
                    title: Text('Всего: ${_items.length} полей'),
                    subtitle: Text(Measure.formatArea(total)),
                  ),
                  const Divider(height: 1),
                  ..._items.map((f) => ListTile(
                        leading: const Icon(Icons.grass),
                        title: Text(f.name),
                        subtitle: Text('${Measure.formatArea(f.area)}\n'
                            'Периметр ${Measure.formatLength(f.perimeter)} · '
                            '${f.created.day.toString().padLeft(2, '0')}.'
                            '${f.created.month.toString().padLeft(2, '0')}.${f.created.year}'
                            '${f.note.isNotEmpty ? '\n${f.note}' : ''}'),
                        isThreeLine: true,
                        onTap: () => Navigator.pop(context, f),
                        trailing: PopupMenuButton<String>(
                          onSelected: (v) {
                            switch (v) {
                              case 'kml':
                                _export([f], true);
                              case 'geojson':
                                _export([f], false);
                              case 'rename':
                                _rename(f);
                              case 'delete':
                                _delete(f);
                            }
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'kml', child: Text('Отправить KML')),
                            PopupMenuItem(value: 'geojson', child: Text('Отправить GeoJSON')),
                            PopupMenuItem(value: 'rename', child: Text('Переименовать')),
                            PopupMenuItem(value: 'delete', child: Text('Удалить')),
                          ],
                        ),
                      )),
                ]),
    );
  }
}
