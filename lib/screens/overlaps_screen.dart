import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';

import '../app_bus.dart';
import '../data/storage.dart';
import '../data/units.dart';
import '../geo/geom_ops.dart';
import '../ui/widgets.dart';

class _Overlap {
  final FieldRecord a, b;
  final double area;
  _Overlap(this.a, this.b, this.area);
}

/// Поиск наложений полей друг на друга.
class OverlapsScreen extends StatefulWidget {
  final AppSettings settings;
  const OverlapsScreen({super.key, required this.settings});

  @override
  State<OverlapsScreen> createState() => _OverlapsScreenState();
}

class _OverlapsScreenState extends State<OverlapsScreen> with SafeSetState {
  List<_Overlap>? _res;
  bool _seasonOnly = true;
  int _checked = 0;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    setState(() => _res = null);
    final s = widget.settings;
    final all = (await FieldStore.load())
        .where((e) => e.type == MeasureType.area && !e.archived && (!_seasonOnly || e.season == s.currentSeason))
        .toList();
    final boxes = all.map((f) => LatLngBounds.fromPoints(f.points)).toList();
    final out = <_Overlap>[];
    var n = 0;
    for (var i = 0; i < all.length; i++) {
      for (var j = i + 1; j < all.length; j++) {
        final bi = boxes[i], bj = boxes[j];
        if (bi.east < bj.west || bj.east < bi.west || bi.north < bj.south || bj.north < bi.south) continue;
        n++;
        try {
          final a = intersectionArea(Shape(all[i].points, all[i].holes), Shape(all[j].points, all[j].holes));
          if (a > 1) out.add(_Overlap(all[i], all[j], a));
        } catch (_) {}
        if (n % 20 == 0) await Future<void>.delayed(Duration.zero);
      }
    }
    out.sort((x, y) => y.area.compareTo(x.area));
    if (mounted) {
      setState(() {
        _res = out;
        _checked = all.length;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final res = _res;
    return Scaffold(
      appBar: AppBar(title: const Text('Наложения полей')),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(12), children: [
          AgroBox(
            child: SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Только сезон ${s.currentSeason}'),
              subtitle: const Text('Поля разных лет обычно совпадают — их сравнивать не нужно'),
              value: _seasonOnly,
              onChanged: (v) {
                setState(() => _seasonOnly = v);
                _run();
              },
            ),
          ),
          if (res == null) const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator())),
          if (res != null && res.isEmpty)
            AgroBox(
              title: 'Наложений нет',
              icon: Icons.check_circle,
              child: Text('Проверено полей: $_checked'),
            ),
          if (res != null)
            for (final o in res)
              AgroBox(
                title: '${o.a.name} ✕ ${o.b.name}',
                icon: Icons.layers_outlined,
                topColor: Colors.red,
                onTap: () {
                  Navigator.popUntil(context, (r) => r.isFirst);
                  AppBus.showOnMap(FieldAction([o.a, o.b]));
                },
                child: Column(children: [
                  InfoRow('Площадь наложения', fmtArea(o.area, s.areaUnit), color: Colors.red),
                  InfoRow('Доля от меньшего поля',
                      '${(o.area / math.max(1, math.min(o.a.area, o.b.area)) * 100).toStringAsFixed(1)} %'),
                  const Align(alignment: Alignment.centerRight, child: Text('Нажмите — показать на карте', style: TextStyle(fontSize: 12))),
                ]),
              ),
        ]),
      ),
    );
  }
}
