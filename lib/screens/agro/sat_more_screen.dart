import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;

import '../../agro/agro_store.dart';
import '../../agro/cdse.dart';
import '../../agro/ndvi.dart';
import '../../agro/sat_more.dart';
import '../../data/storage.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'agro_common.dart';

/// Другие спутниковые данные поля: радар Sentinel-1, температура поверхности Landsat, снег MODIS.
class SatMoreScreen extends StatefulWidget {
  final AppSettings settings;
  final FieldRecord field;
  final int initialTab; // 0 радар, 1 тепло, 2 снег
  const SatMoreScreen({super.key, required this.settings, required this.field, this.initialTab = 1});

  @override
  State<SatMoreScreen> createState() => _SatMoreScreenState();
}

class _SatMoreScreenState extends State<SatMoreScreen> with SingleTickerProviderStateMixin, SafeSetState {
  late final _tabs = TabController(length: 3, vsync: this, initialIndex: widget.initialTab);

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Спутник: ${widget.field.name}'),
        bottom: TabBar(controller: _tabs, tabs: const [
          Tab(icon: Icon(Icons.radar), text: 'Радар'),
          Tab(icon: Icon(Icons.thermostat), text: 'Тепло'),
          Tab(icon: Icon(Icons.ac_unit), text: 'Снег'),
        ]),
      ),
      body: TabBarView(controller: _tabs, children: [
        _RadarTab(settings: widget.settings, field: widget.field),
        _HeatTab(settings: widget.settings, field: widget.field),
        _SnowTab(settings: widget.settings, field: widget.field),
      ]),
    );
  }
}

LatLngBounds _bounds(FieldRecord f) {
  final b = fieldBbox(f);
  return LatLngBounds(LatLng(b[1], b[0]), LatLng(b[3], b[2]));
}

// ---------------- радар ----------------

class _RadarTab extends StatefulWidget {
  final AppSettings settings;
  final FieldRecord field;
  const _RadarTab({required this.settings, required this.field});

  @override
  State<_RadarTab> createState() => _RadarTabState();
}

class _RadarTabState extends State<_RadarTab> with AutomaticKeepAliveClientMixin, SafeSetState {
  List<RadarPoint>? _pts;
  String? _err;
  bool _ok = true;
  int? _sel;
  Uint8List? _img;
  bool _busy = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _ok = await Cdse.configured(widget.settings);
    if (!_ok) {
      if (mounted) setState(() {});
      return;
    }
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final now = DateTime.now();
      final p = await Cdse.s1Series(widget.settings, widget.field, now.subtract(const Duration(days: 150)), now);
      if (mounted) {
        setState(() {
          _pts = p;
          _sel = p.isEmpty ? null : p.length - 1;
        });
      }
      _image();
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _image() async {
    final p = _pts, i = _sel;
    if (p == null || i == null) return;
    setState(() => _img = null);
    try {
      final b = await Cdse.s1Image(widget.settings, widget.field, p[i].date);
      if (mounted) setState(() => _img = b);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final a = Agro.of(context);
    final f = widget.field;
    final p = _pts ?? [];
    final cur = (_sel != null && _sel! < p.length) ? p[_sel!] : null;
    if (!_ok) {
      return ListView(padding: const EdgeInsets.all(16), children: const [
        AgroBox(
          icon: Icons.key,
          title: 'Нужен ключ Copernicus',
          child: Text('Радарные снимки Sentinel-1 берутся из Copernicus Data Space. Укажите client id и secret '
              '(тот же ключ, что в «Автовесах») в Настройки → Спутники.'),
        ),
      ]);
    }
    return ListView(padding: const EdgeInsets.all(12), children: [
      if (_busy) const LinearProgressIndicator(),
      if (_err != null) Text(_err!, style: TextStyle(color: a.bad)),
      MiniMap(
        key: ValueKey('s1_${cur?.date}_${_img?.length}'),
        settings: widget.settings,
        fit: f.allParts.expand((x) => x.outer).toList(),
        height: 280,
        layers: [
          if (_img != null)
            OverlayImageLayer(overlayImages: [OverlayImage(bounds: _bounds(f), imageProvider: MemoryImage(_img!))]),
          fieldOutline(f),
        ],
      ),
      if (cur != null) ...[
        const SizedBox(height: 6),
        Text('${dmy(cur.date)} · VV ${cur.vv.toStringAsFixed(1)} дБ · VH ${cur.vh.toStringAsFixed(1)} дБ',
            style: const TextStyle(fontWeight: FontWeight.w700)),
        Text(cur.waterPct >= 5 ? 'Вода/переувлажнение: ${cur.waterPct.toStringAsFixed(0)}% поля' : 'Подтоплений не видно',
            style: TextStyle(color: cur.waterPct >= 5 ? Colors.blue : a.muted)),
      ],
      if (p.length >= 2) ...[
        AgroBox(
          title: 'Биомасса (VH/VV, дБ)',
          icon: Icons.show_chart,
          child: Column(children: [
            LineChart(
              points: [for (final x in p) (x.date, x.ratio)],
              selected: _sel,
              fmtY: (v) => v.toStringAsFixed(0),
              onTap: (i) {
                setState(() => _sel = i);
                _image();
              },
            ),
            Text('Растёт вместе с массой растений; резкое падение — уборка, скашивание или полегание. '
                'Радар видит сквозь облака — удобно, когда оптика закрыта.', style: TextStyle(color: a.muted, fontSize: 12)),
          ]),
        ),
        AgroBox(
          title: 'Доля воды на поле, %',
          icon: Icons.water,
          child: LineChart(
            points: [for (final x in p) (x.date, x.waterPct)],
            minY: 0,
            color: Colors.blue,
            height: 130,
            fmtY: (v) => v.toStringAsFixed(0),
            selected: _sel,
            onTap: (i) {
              setState(() => _sel = i);
              _image();
            },
          ),
        ),
      ] else if (!_busy)
        const Text('Нет радарных снимков за 150 дней'),
    ]);
  }
}

// ---------------- тепло ----------------

class _HeatTab extends StatefulWidget {
  final AppSettings settings;
  final FieldRecord field;
  const _HeatTab({required this.settings, required this.field});

  @override
  State<_HeatTab> createState() => _HeatTabState();
}

class _HeatTabState extends State<_HeatTab> with AutomaticKeepAliveClientMixin, SafeSetState {
  List<NdviPoint>? _pts;
  String _status = '';
  int? _sel;
  late int _year = int.tryParse(widget.field.season) ?? DateTime.now().year;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _pts = null;
      _status = 'Поиск снимков Landsat…';
    });
    try {
      var to = DateTime(_year, 10, 31);
      if (to.isAfter(DateTime.now())) to = DateTime.now();
      final p = await landsatSeries(widget.field, DateTime(_year, 4, 1), to, onProgress: (d, n) {
        if (mounted) setState(() => _status = n == 0 ? '' : 'Обработка снимков: $d из $n');
      });
      if (mounted) {
        setState(() {
          _pts = p;
          _sel = p.isEmpty ? null : p.length - 1;
          _status = p.isEmpty ? 'Нет безоблачных снимков Landsat за сезон' : '';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _status = 'Ошибка: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final a = Agro.of(context);
    final f = widget.field;
    final p = _pts ?? [];
    final cur = (_sel != null && _sel! < p.length) ? p[_sel!] : null;
    return ListView(padding: const EdgeInsets.all(12), children: [
      Row(children: [
        IconButton(onPressed: () {
                      _year--;
                      _load();
                    }, icon: const Icon(Icons.chevron_left)),
        Text('Сезон $_year', style: const TextStyle(fontWeight: FontWeight.w700)),
        IconButton(
            onPressed: _year >= DateTime.now().year
                ? null
                : () {
                      _year++;
                      _load();
                    },
            icon: const Icon(Icons.chevron_right)),
      ]),
      if (_pts == null) const LinearProgressIndicator(),
      if (_status.isNotEmpty) Text(_status),
      MiniMap(
        key: ValueKey('lst_${cur?.item}'),
        settings: widget.settings,
        fit: f.allParts.expand((x) => x.outer).toList(),
        height: 280,
        layers: [
          if (cur != null)
            TileLayer(
              urlTemplate: exprTileUrl(landsatColl, cur.item, lstExpr, 0, 50, 'rdylbu_r', nodata: '0'),
              userAgentPackageName: 'kz.fieldmeasure.field_measure',
              maxNativeZoom: 15,
            ),
          fieldOutline(f),
        ],
      ),
      if (cur != null) ...[
        const SizedBox(height: 6),
        Text('${dmy(cur.date)} · ${cur.mean.toStringAsFixed(1)} °C (от ${cur.p10.toStringAsFixed(0)} до ${cur.p90.toStringAsFixed(0)})',
            style: const TextStyle(fontWeight: FontWeight.w700)),
        Text(lstHint(cur.mean, cur.date.month), style: TextStyle(color: a.muted)),
        if (cur.p90 - cur.p10 > 6)
          Text('Разброс по полю ${(cur.p90 - cur.p10).toStringAsFixed(0)}° — есть перегретые участки (слабые посевы, проплешины, склоны)',
              style: TextStyle(color: a.gold)),
      ],
      if (p.length >= 2)
        AgroBox(
          title: 'Температура поверхности, °C',
          icon: Icons.show_chart,
          child: LineChart(
            points: [for (final x in p) (x.date, x.mean)],
            color: Colors.deepOrange,
            selected: _sel,
            fmtY: (v) => v.toStringAsFixed(0),
            onTap: (i) => setState(() => _sel = i),
          ),
        ),
      Text(
        'Landsat 8/9, тепловой канал 100 м, пролёт раз в 8 дней. Поверхность, а не воздух: днём на солнце она горячее '
        'на 5–20°. Посевы с хорошей влагой прохладнее голой почвы — перегретые места показывают стресс.',
        style: TextStyle(color: a.muted, fontSize: 12),
      ),
    ]);
  }
}

// ---------------- снег ----------------

class _SnowTab extends StatefulWidget {
  final AppSettings settings;
  final FieldRecord field;
  const _SnowTab({required this.settings, required this.field});

  @override
  State<_SnowTab> createState() => _SnowTabState();
}

class _SnowTabState extends State<_SnowTab> with AutomaticKeepAliveClientMixin, SafeSetState {
  List<NdviPoint>? _pts;
  String _status = '';
  int? _sel;
  late int _winter = () {
    final n = DateTime.now();
    return n.month >= 10 ? n.year + 1 : n.year; // зима «2026» = ноябрь 2025 — апрель 2026
  }();

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _pts = null;
      _status = 'Поиск снимков MODIS…';
    });
    try {
      var to = DateTime(_winter, 4, 30);
      if (to.isAfter(DateTime.now())) to = DateTime.now();
      final p = await snowSeries(widget.field, DateTime(_winter - 1, 10, 15), to, onProgress: (d, n) {
        if (mounted) setState(() => _status = n == 0 ? '' : 'Обработка снимков: $d из $n');
      });
      if (mounted) {
        setState(() {
          _pts = p;
          _sel = p.isEmpty ? null : p.length - 1;
          _status = p.isEmpty ? 'Нет данных о снеге за эту зиму' : '';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _status = 'Ошибка: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final a = Agro.of(context);
    final f = widget.field;
    final p = _pts ?? [];
    final cur = (_sel != null && _sel! < p.length) ? p[_sel!] : null;
    final sum = summarizeSnow(p);
    return ListView(padding: const EdgeInsets.all(12), children: [
      Row(children: [
        IconButton(onPressed: () {
                      _winter--;
                      _load();
                    }, icon: const Icon(Icons.chevron_left)),
        Text('Зима ${_winter - 1}/${_winter.toString().substring(2)}', style: const TextStyle(fontWeight: FontWeight.w700)),
        IconButton(
            onPressed: _winter > DateTime.now().year
                ? null
                : () {
                      _winter++;
                      _load();
                    },
            icon: const Icon(Icons.chevron_right)),
      ]),
      if (_pts == null) const LinearProgressIndicator(),
      if (_status.isNotEmpty) Text(_status),
      MiniMap(
        key: ValueKey('snow_${cur?.item}'),
        settings: widget.settings,
        fit: f.allParts.expand((x) => x.outer).toList(),
        height: 240,
        layers: [
          if (cur != null)
            Opacity(
              opacity: .7,
              child: TileLayer(
                urlTemplate: exprTileUrl(modisColl, cur.item, snowExpr, 0, 100, 'blues'),
                userAgentPackageName: 'kz.fieldmeasure.field_measure',
                maxNativeZoom: 12,
              ),
            ),
          fieldOutline(f),
        ],
      ),
      if (cur != null) ...[
        const SizedBox(height: 6),
        Text('${dmy(cur.date)} · снег ${cur.mean.toStringAsFixed(0)}% поля', style: const TextStyle(fontWeight: FontWeight.w700)),
      ],
      if (p.isNotEmpty)
        AgroBox(
          title: 'Снежный покров',
          icon: Icons.ac_unit,
          child: Column(children: [
            LineChart(
              points: [for (final x in p) (x.date, x.mean)],
              minY: 0,
              maxY: 100,
              color: Colors.lightBlue,
              selected: _sel,
              fmtY: (v) => '${v.round()}%',
              onTap: (i) => setState(() => _sel = i),
            ),
            InfoRow('Снег лёг устойчиво', sum.firstSnow == null ? '—' : dmy(sum.firstSnow!)),
            InfoRow('Сход снега', sum.meltDate == null ? (p.isNotEmpty && p.last.mean >= 50 ? 'ещё лежит' : '—') : dmy(sum.meltDate!)),
            InfoRow('Дней со снегом', '≈ ${sum.snowDays}'),
          ]),
        ),
      Text(
        'MODIS, 500 м, ежедневно (в облачные дни данных нет). Долгий снежный покров = больше влаги весной; '
        'ранний сход на части поля — сдувание снега, стоит подумать о снегозадержании.',
        style: TextStyle(color: a.muted, fontSize: 12),
      ),
    ]);
  }
}

// ряд хранится в agro.json — для обновления кэша при смене поля
Future<void> clearSatCache(FieldRecord f) async {
  final d = await AgroStore.load();
  d.ndvi.remove('${f.id}|lst');
  d.ndvi.remove('${f.id}|snow');
  await AgroStore.save(d);
}
