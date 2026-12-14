import 'package:flutter/material.dart';

import '../app_bus.dart';
import '../data/storage.dart';
import '../data/units.dart';
import '../ui/widgets.dart';

/// Корзина: удалённые замеры хранятся 30 дней.
class TrashScreen extends StatefulWidget {
  final AppSettings settings;
  const TrashScreen({super.key, required this.settings});

  @override
  State<TrashScreen> createState() => _TrashScreenState();
}

class _TrashScreenState extends State<TrashScreen> with SafeSetState {
  List<FieldRecord> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final t = await FieldStore.trash();
    t.sort((a, b) => b.deletedAt!.compareTo(a.deletedAt!));
    if (mounted) {
      setState(() {
        _items = t;
        _loading = false;
      });
    }
  }

  Future<void> _restore(Set<String> ids) async {
    await FieldStore.restore(ids);
    AppBus.changed();
    await _reload();
    if (mounted) toast(context, 'Восстановлено: ${ids.length}');
  }

  Future<void> _purge(Set<String> ids) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Удалить навсегда (${ids.length})?'),
        content: const Text('Восстановить будет нельзя. Фото тоже удалятся.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Удалить')),
        ],
      ),
    );
    if (ok != true) return;
    await FieldStore.purge(ids);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    return Scaffold(
      appBar: AppBar(title: const Text('Корзина'), actions: [
        if (_items.isNotEmpty)
          TextButton(
            onPressed: () => _purge(_items.map((e) => e.id).toSet()),
            style: TextButton.styleFrom(foregroundColor: Colors.white),
            child: const Text('Очистить'),
          ),
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? const EmptyState(icon: Icons.delete_outline, title: 'Корзина пуста', text: 'Удалённые замеры хранятся здесь 30 дней — их можно восстановить.')
              : ListView(padding: const EdgeInsets.all(12), children: [
                  const Padding(
                    padding: EdgeInsets.only(bottom: 8),
                    child: Text('Удалённые замеры хранятся 30 дней, потом удаляются автоматически.'),
                  ),
                  for (final f in _items)
                    Card(
                      child: ListTile(
                        title: Text(f.name),
                        subtitle: Text('${f.type == MeasureType.area ? fmtArea(f.area, s.areaUnit) : f.type.title} · '
                            'осталось ${30 - DateTime.now().difference(f.deletedAt!).inDays} дн.'),
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          IconButton(tooltip: 'Восстановить', icon: const Icon(Icons.restore), onPressed: () => _restore({f.id})),
                          IconButton(tooltip: 'Удалить навсегда', icon: const Icon(Icons.delete_forever), onPressed: () => _purge({f.id})),
                        ]),
                      ),
                    ),
                ]),
    );
  }
}
