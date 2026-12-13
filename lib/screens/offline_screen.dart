import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';

import '../map/tiles.dart';
import '../ui/widgets.dart';

/// Скачивание видимого района карты для работы без интернета.
class OfflineScreen extends StatefulWidget {
  final LatLngBounds bounds;
  final int currentZoom;
  final List<LayerSpec> layers;

  const OfflineScreen({
    super.key,
    required this.bounds,
    required this.currentZoom,
    required this.layers,
  });

  @override
  State<OfflineScreen> createState() => _OfflineScreenState();
}

class _OfflineScreenState extends State<OfflineScreen> with SafeSetState {
  static const _maxTiles = 40000;
  late RangeValues _z;
  late final Map<LayerSpec, bool> _use;
  DownloadProgress? _p;
  bool _running = false;

  @override
  void initState() {
    super.initState();
    final z0 = widget.currentZoom.clamp(5, 18).toDouble();
    _z = RangeValues(z0, (z0 + 4).clamp(z0, 18));
    _use = {for (final l in widget.layers) l: l.allowBulk};
  }

  List<LayerSpec> get _chosen => _use.entries.where((e) => e.value).map((e) => e.key).toList();

  int get _count {
    var n = 0;
    for (final l in _chosen) {
      final zMax = _z.end.round().clamp(0, l.maxNativeZoom);
      if (zMax >= _z.start.round()) n += countTiles(widget.bounds, _z.start.round(), zMax);
    }
    return n;
  }

  Future<void> _start() async {
    final p = DownloadProgress(_count);
    setState(() {
      _p = p;
      _running = true;
    });
    var last = DateTime.now();
    await downloadRegion(_chosen, widget.bounds, _z.start.round(), _z.end.round(), p, () {
      final now = DateTime.now();
      if (now.difference(last).inMilliseconds > 250 && mounted) {
        last = now;
        setState(() {});
      }
    });
    if (mounted) setState(() => _running = false);
  }

  @override
  Widget build(BuildContext context) {
    final n = _count;
    final mb = n * 25 / 1024; // ~25 КБ на тайл
    final p = _p;
    final b = widget.bounds;
    return PopScope(
      canPop: !_running,
      child: Scaffold(
        appBar: AppBar(title: const Text('Скачать район')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          Text('Будет скачана область, видимая сейчас на экране:\n'
              '${b.south.toStringAsFixed(4)}…${b.north.toStringAsFixed(4)} с.ш., '
              '${b.west.toStringAsFixed(4)}…${b.east.toStringAsFixed(4)} в.д.'),
          const SizedBox(height: 16),
          Text('Масштабы: ${_z.start.round()} – ${_z.end.round()}',
              style: Theme.of(context).textTheme.titleMedium),
          RangeSlider(
            values: _z,
            min: 5,
            max: 18,
            divisions: 13,
            labels: RangeLabels('${_z.start.round()}', '${_z.end.round()}'),
            onChanged: _running ? null : (v) => setState(() => _z = v),
          ),
          const Text('16–17 — видны отдельные поля, 18 — максимально детально (тайлов в 4 раза больше на каждый уровень).',
              style: TextStyle(fontSize: 12)),
          const SizedBox(height: 16),
          Text('Слои', style: Theme.of(context).textTheme.titleMedium),
          for (final l in widget.layers)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _use[l],
              title: Text(l.title),
              subtitle: l.allowBulk
                  ? null
                  : const Text('Правила OpenStreetMap запрещают массовую загрузку — '
                      'сохраняется только то, что вы просмотрели. Выберите «Спутник» или «Гибрид».'),
              onChanged: (_running || !l.allowBulk) ? null : (v) => setState(() => _use[l] = v ?? false),
            ),
          const SizedBox(height: 12),
          Text('Тайлов: $n  (~${mb.toStringAsFixed(0)} МБ)',
              style: Theme.of(context).textTheme.titleMedium),
          if (n > _maxTiles)
            Text('Слишком много — уменьшите область или верхний масштаб (лимит $_maxTiles).',
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          const SizedBox(height: 16),
          if (p != null) ...[
            LinearProgressIndicator(value: p.total == 0 ? 1 : p.done / p.total),
            const SizedBox(height: 8),
            Text('${p.done} / ${p.total} · уже было: ${p.skipped} · ошибок: ${p.failed}'
                '${!_running ? (p.cancelled ? ' · остановлено' : ' · готово ✔') : ''}'),
            const SizedBox(height: 12),
          ],
          if (_running)
            OutlinedButton.icon(
              onPressed: () => setState(() => p!.cancelled = true),
              icon: const Icon(Icons.stop),
              label: const Text('Остановить'),
            )
          else
            FilledButton.icon(
              onPressed: (n == 0 || n > _maxTiles) ? null : _start,
              icon: const Icon(Icons.download),
              label: const Text('Скачать'),
            ),
          const SizedBox(height: 16),
          const Text(
            'Скачанные и просмотренные тайлы хранятся на устройстве и показываются без интернета. '
            'Размер кэша и очистка — в Настройках.',
            style: TextStyle(fontSize: 12),
          ),
        ]),
      ),
    );
  }
}
