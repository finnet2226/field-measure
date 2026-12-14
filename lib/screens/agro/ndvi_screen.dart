import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../agro/agro_store.dart';
import '../../agro/cdse.dart';
import '../../agro/ndvi.dart';
import '../../agro/zones.dart';
import '../../data/storage.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'agro_common.dart';
import 'index_help.dart';

/// Спутниковый мониторинг: список полей с последним NDVI.
class NdviFieldsScreen extends StatefulWidget {
  final AppSettings settings;
  const NdviFieldsScreen({super.key, required this.settings});

  @override
  State<NdviFieldsScreen> createState() => _NdviFieldsScreenState();
}

class _NdviFieldsScreenState extends State<NdviFieldsScreen> with SafeSetState {
  List<FieldRecord> _fields = [];
  AgroData? _d;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final f = await seasonFields(widget.settings.currentSeason);
    final d = await AgroStore.load();
    if (mounted) {
      setState(() {
        _fields = f;
        _d = d;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    return Scaffold(
      appBar: AppBar(title: Text('Спутник NDVI · ${widget.settings.currentSeason}'), actions: [
        IconButton(icon: const Icon(Icons.help_outline), tooltip: 'Что означают индексы', onPressed: () => showIndexHelp(context)),
      ]),
      body: AgroBackground(
        child: _d == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(padding: const EdgeInsets.all(12), children: [
                AgroBox(
                  icon: Icons.satellite_alt,
                  title: 'Как это работает',
                  child: Text(
                    'Снимки Sentinel-2 (разрешение 10 м, пролёт каждые 2–5 дней). NDVI показывает развитие и густоту '
                    'посевов: красное — слабые участки или голая почва, зелёное — сильные. Облачные снимки отсеиваются '
                    'по маске облаков над самим полем.',
                    style: TextStyle(fontSize: 13, color: a.muted),
                  ),
                ),
                if (_fields.isEmpty) const AgroBox(child: Text('В текущем сезоне нет полей')),
                for (final f in _fields)
                  Builder(builder: (_) {
                    final series = (_d!.ndvi[f.id] ?? []).where((p) => p.cloud < 20).toList();
                    final last = series.isEmpty ? null : series.last;
                    return AgroBox(
                      margin: const EdgeInsets.only(bottom: 8),
                      onTap: () async {
                        await Navigator.push(context, MaterialPageRoute(builder: (_) => NdviScreen(settings: widget.settings, field: f)));
                        _load();
                      },
                      child: Row(children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: last == null ? Colors.grey.withValues(alpha: .3) : ndviColor(last.mean),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          alignment: Alignment.center,
                          child: Text(last == null ? '—' : last.mean.toStringAsFixed(2),
                              style: const TextStyle(fontWeight: FontWeight.w800, color: Colors.black87)),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(f.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                            Text(
                              last == null
                                  ? '${f.crop.isEmpty ? '' : '${f.crop} · '}${fmtHa(haOf(f))} · нажмите, чтобы загрузить снимки'
                                  : '${f.crop.isEmpty ? '' : '${f.crop} · '}${dm(last.date)}: ${ndviMeaning(last.mean)}',
                              style: TextStyle(color: a.muted, fontSize: 13),
                            ),
                          ]),
                        ),
                        const Icon(Icons.chevron_right),
                      ]),
                    );
                  }),
              ]),
      ),
    );
  }
}

/// Цвет NDVI (красный → жёлтый → зелёный).
Color ndviColor(double v) {
  if (v.isNaN) return Colors.grey;
  final t = (v / 0.85).clamp(0.0, 1.0);
  if (t < .5) return Color.lerp(const Color(0xFFD73027), const Color(0xFFFEE08B), t * 2)!;
  return Color.lerp(const Color(0xFFFEE08B), const Color(0xFF1A9850), (t - .5) * 2)!;
}

/// NDVI одного поля: график за сезон, карта снимка, зоны и карта-задание.
class NdviScreen extends StatefulWidget {
  final AppSettings settings;
  final FieldRecord field;
  const NdviScreen({super.key, required this.settings, required this.field});

  @override
  State<NdviScreen> createState() => _NdviScreenState();
}

class _NdviScreenState extends State<NdviScreen> with SafeSetState {
  List<NdviPoint> _series = [];
  int? _sel;
  bool _busy = false;
  String _status = '';
  bool _showRgb = false;
  IndexKind _idx = IndexKind.ndvi;
  bool _cdse = false; // источник — Copernicus Data Space
  Uint8List? _cdseImg;
  String _cdseImgKey = '';
  bool _showCloudy = false;
  // зоны
  ZoneMap? _zones;
  int _k = 3;
  int _strategy = 0;
  final _base = TextEditingController(text: '100');
  final _spread = TextEditingController(text: '20');
  String _unit = 'кг/га';
  // многолетние зоны
  MultiYear? _my;
  int _years = 4;

  FieldRecord get f => widget.field;

  List<NdviPoint> get _visible => _showCloudy ? _series : _series.where((p) => p.cloud < 20).toList();

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _cdse = widget.settings.satSource == 1 && await Cdse.configured(widget.settings);
    await _loadCached();
  }

  /// Ряд выбранного индекса из кэша; если пусто — загрузка.
  Future<void> _loadCached() async {
    final d = await AgroStore.load();
    if (!mounted) return;
    final key = seriesKey(f, _idx);
    final all = d.ndviSig[key] == fieldSig(f) ? (d.ndvi[key] ?? <NdviPoint>[]) : <NdviPoint>[];
    // показываем точки только выбранного источника
    final cached = all.where((p) => p.item.startsWith('cdse:') == _cdse).toList();
    setState(() {
      _series = [...cached]..sort((a, b) => a.date.compareTo(b.date));
      final v = _visible;
      _sel = v.isEmpty ? null : v.length - 1;
      _zones = null;
      _my = null;
    });
    if (cached.isEmpty) _refresh();
    _loadCdseImage();
  }

  Future<void> _loadCdseImage() async {
    final c = _cur;
    if (!_cdse || c == null || !c.item.startsWith('cdse:')) return;
    final key = '${c.item}|${_idx.name}';
    if (key == _cdseImgKey && _cdseImg != null) return;
    setState(() {
      _cdseImg = null;
      _cdseImgKey = key;
    });
    try {
      final b = await Cdse.s2Image(widget.settings, f, c.date, _idx);
      if (mounted && _cdseImgKey == key) setState(() => _cdseImg = b);
    } catch (e) {
      if (mounted) setState(() => _status = 'Снимок Copernicus: $e');
    }
  }

  (DateTime, DateTime) _period() {
    final y = int.tryParse(f.season) ?? DateTime.now().year;
    final from = DateTime(y, 3, 15);
    var to = DateTime(y, 11, 1);
    if (to.isAfter(DateTime.now())) to = DateTime.now();
    return (from, to);
  }

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = 'Поиск снимков…';
    });
    try {
      final (from, to) = _period();
      final s = _cdse
          ? await Cdse.s2SeasonCached(widget.settings, f, from, to, _idx)
          : await seasonSeries(f, from, to, cloudMax: widget.settings.ndviCloudMax, index: _idx, onProgress: (d, n) {
              if (mounted) setState(() => _status = n == 0 ? 'Новых снимков нет' : 'Обработка снимков: $d из $n');
            });
      if (!mounted) return;
      setState(() {
        _series = s;
        final v = _visible;
        _sel = v.isEmpty ? null : v.length - 1;
        _zones = null;
        _status = s.isEmpty ? 'За сезон нет снимков с облачностью ниже ${widget.settings.ndviCloudMax}%' : '';
      });
      _loadCdseImage();
    } catch (e) {
      if (mounted) setState(() => _status = 'Ошибка: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  NdviPoint? get _cur {
    final v = _visible;
    final i = _sel;
    return (i == null || i < 0 || i >= v.length) ? null : v[i];
  }

  Future<void> _buildZones() async {
    final p = _cur;
    if (p == null) return;
    setState(() {
      _busy = true;
      _status = 'Загрузка растра NDVI…';
    });
    try {
      var item = p.item;
      if (item.startsWith('cdse:')) {
        final day = DateTime(p.date.year, p.date.month, p.date.day);
        final sc = await searchScenes(f, day, day.add(const Duration(days: 1)), cloudMax: 100);
        if (sc.isEmpty) throw NdviError('Для зонирования нужен тот же снимок в Planetary Computer — не найден');
        item = sc.first.id;
      }
      final r = await fieldRaster(f, Scene(item, p.date, 0, fieldBbox(f)));
      final z = buildZones(r, _k);
      if (mounted) {
        setState(() {
          _zones = z;
          _my = null;
        });
      }
      if (mounted) setState(() => _status = '');
    } catch (e) {
      if (mounted) setState(() => _status = 'Зоны: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _buildMultiYear() async {
    final y0 = int.tryParse(f.season) ?? DateTime.now().year;
    // текущий сезон берём, только если лето уже прошло
    final last = DateTime.now().isAfter(DateTime(y0, 8, 15)) ? y0 : y0 - 1;
    final years = [for (var y = last; y > last - _years; y--) y];
    setState(() {
      _busy = true;
      _status = 'Многолетний анализ…';
    });
    try {
      final m = await multiYearRaster(f, years, onStatus: (t) {
        if (mounted) setState(() => _status = t);
      });
      final z = buildZones(m.avg, _k);
      if (mounted) {
        setState(() {
          _my = m;
          _zones = z;
          _status = '';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _status = 'Многолетние зоны: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<double> get _rates =>
      zoneRates(_k, parseNum(_base.text) ?? 100, parseNum(_spread.text) ?? 20, _strategy);

  Future<void> _export(bool iso) async {
    final z = _zones;
    if (z == null) return;
    final bytes = iso
        ? prescriptionIsoxml(z, _rates, f.name, f.points, _unit.startsWith('л'))
        : prescriptionShp(z, _rates, _unit);
    final dir = await getTemporaryDirectory();
    final safe = f.name.replaceAll(RegExp(r'[^\w\-а-яА-ЯёЁ ]'), '_');
    final file = File('${dir.path}/${safe}_${iso ? 'ISOXML' : 'zones_shp'}.zip');
    await file.writeAsBytes(bytes);
    await Share.shareXFiles([XFile(file.path, mimeType: 'application/zip')], text: 'Карта-задание: ${f.name}');
  }

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    final v = _visible;
    final cur = _cur;
    final z = _zones;
    final pts = f.allParts.expand((p) => p.outer).toList();
    return Scaffold(
      appBar: AppBar(
        title: Text('NDVI: ${f.name}'),
        actions: [
          IconButton(icon: const Icon(Icons.help_outline), tooltip: 'Что означают индексы', onPressed: () => showIndexHelp(context, _idx)),
          IconButton(onPressed: _busy ? null : _refresh, icon: const Icon(Icons.refresh), tooltip: 'Обновить'),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        if (_busy) const LinearProgressIndicator(),
        if (_status.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text(_status)),
        Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          for (final k in IndexKind.values)
            ChoiceChip(
              label: Text(k.title),
              selected: _idx == k,
              onSelected: _busy
                  ? null
                  : (_) {
                      _idx = k;
                      _loadCached();
                    },
            ),
          Text(_cdse ? 'Copernicus' : 'Planetary Computer', style: TextStyle(color: Agro.of(context).muted, fontSize: 12)),
        ]),
        InkWell(
          onTap: () => showIndexHelp(context, _idx),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              Expanded(child: Text(_idx.hint, style: TextStyle(color: Agro.of(context).muted, fontSize: 12))),
              Text('Как читать ›', style: TextStyle(color: Agro.of(context).gold, fontSize: 12, fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
        const SizedBox(height: 6),
        MiniMap(
          key: ValueKey('${cur?.item}_${_showRgb}_${z?.k}_${_idx.name}_${_cdseImg?.length}'),
          settings: widget.settings,
          fit: pts,
          height: 300,
          layers: [
            if (cur != null && z == null && !cur.item.startsWith('cdse:'))
              TileLayer(
                urlTemplate: _showRgb ? rgbTileUrl(cur.item) : ndviTileUrl(cur.item, _idx),
                userAgentPackageName: 'kz.fieldmeasure.field_measure',
                maxNativeZoom: 16,
              ),
            if (cur != null && z == null && cur.item.startsWith('cdse:') && _cdseImg != null)
              OverlayImageLayer(overlayImages: [
                OverlayImage(
                  bounds: LatLngBounds(LatLng(fieldBbox(f)[1], fieldBbox(f)[0]), LatLng(fieldBbox(f)[3], fieldBbox(f)[2])),
                  imageProvider: MemoryImage(_cdseImg!),
                ),
              ]),
            if (z != null) _ZoneLayer(z),
            fieldOutline(f),
          ],
        ),
        const SizedBox(height: 6),
        if (cur != null)
          Row(children: [
            Expanded(
              child: Text(
                  '${dmy(cur.date)} · ${_idx.title} ${cur.mean.toStringAsFixed(2)}'
                  '${_idx == IndexKind.ndvi ? ' — ${ndviMeaning(cur.mean)}' : ''}',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
            if (z == null && !cur.item.startsWith('cdse:'))
              TextButton(
                onPressed: () => setState(() => _showRgb = !_showRgb),
                child: Text(_showRgb ? 'NDVI' : 'Фото'),
              ),
          ]),
        if (cur != null)
          Text(
            'Разброс по полю: ${cur.p10.toStringAsFixed(2)}…${cur.p90.toStringAsFixed(2)} '
            '(10–90%)${cur.cloud >= 0 ? ' · облака над полем ${cur.cloud.toStringAsFixed(0)}%' : ''}',
            style: TextStyle(color: a.muted, fontSize: 13),
          ),
        if (cur != null && cur.p90 - cur.p10 > 0.25)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('Поле неоднородное — имеет смысл дифференцированное внесение', style: TextStyle(color: a.gold)),
          ),
        const SizedBox(height: 8),
        AgroBox(
          title: 'Динамика за сезон',
          icon: Icons.show_chart,
          trailing: FilterChip(
            label: const Text('облачные'),
            selected: _showCloudy,
            onSelected: (x) => setState(() {
              _showCloudy = x;
              final vv = _visible;
              _sel = vv.isEmpty ? null : vv.length - 1;
            }),
          ),
          child: v.isEmpty
              ? const Text('Нет данных')
              : Column(children: [
                  LineChart(
                    points: [for (final p in v) (p.date, p.mean)],
                    minY: _idx == IndexKind.ndmi ? -0.4 : 0,
                    maxY: _idx == IndexKind.ndvi ? 1 : 0.7,
                    selected: _sel,
                    onTap: (i) {
                      setState(() {
                        _sel = i;
                        _zones = null;
                      });
                      _loadCdseImage();
                    },
                  ),
                  Text('Нажмите на точку графика, чтобы открыть снимок этой даты', style: TextStyle(color: a.muted, fontSize: 12)),
                  _trend(v),
                ]),
        ),
        AgroBox(
          title: 'Зоны продуктивности и карта-задание',
          icon: Icons.grid_on,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Поле делится на зоны по NDVI выбранного снимка. Для зонирования лучше снимок в середине '
                'вегетации или многолетняя «средняя» картина.', style: TextStyle(color: a.muted, fontSize: 13)),
            const SizedBox(height: 6),
            Row(children: [
              const Text('Зон: '),
              for (final k in [3, 4, 5])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(label: Text('$k'), selected: _k == k, onSelected: (_) => setState(() {
                        _k = k;
                        _zones = null;
                      })),
                ),
            ]),
            FilledButton.icon(
              onPressed: cur == null || _busy ? null : _buildZones,
              icon: const Icon(Icons.auto_awesome_mosaic),
              label: Text(cur == null ? 'Зоны по снимку' : 'Зоны по снимку ${dm(cur.date)}'),
            ),
            const SizedBox(height: 6),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _buildMultiYear,
                  icon: const Icon(Icons.history),
                  label: Text('Стабильные зоны за $_years г.'),
                ),
              ),
              PopupMenuButton<int>(
                tooltip: 'Сколько лет',
                icon: const Icon(Icons.more_vert),
                onSelected: (v) => setState(() => _years = v),
                itemBuilder: (_) => [for (final y in [3, 4, 5, 6]) PopupMenuItem(value: y, child: Text('$y лет'))],
              ),
            ]),
            Text('Многолетний анализ берёт лучший летний снимок каждого года и усредняет NDVI относительно поля — '
                'зоны получаются устойчивыми и не зависят от погоды одного года.',
                style: TextStyle(color: a.muted, fontSize: 12)),
            if (_my != null && z != null) ...[
              const SizedBox(height: 6),
              Text('Годы: ${_my!.used.map((u) => '${u.$1} (${dm(u.$2)}, NDVI ${u.$3.toStringAsFixed(2)})').join(', ')}',
                  style: const TextStyle(fontSize: 13)),
              Text(
                'Нестабильные участки: ${_my!.unstablePct.toStringAsFixed(0)}% поля'
                '${_my!.unstablePct > 25 ? ' — много, зоны условные (влияет погода года, а не почва)' : ''}',
                style: TextStyle(fontSize: 13, color: _my!.unstablePct > 25 ? Colors.orange : a.muted),
              ),
            ],
            if (z != null) ...[
              const SizedBox(height: 10),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 0, label: Text('Компенсация'), tooltip: 'Слабым зонам больше (удобрения, семена)'),
                  ButtonSegment(value: 1, label: Text('На урожай'), tooltip: 'Сильным зонам больше (азот, СЗР)'),
                ],
                selected: {_strategy},
                onSelectionChanged: (s) => setState(() => _strategy = s.first),
              ),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: _base,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Средняя норма'),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _spread,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Разброс, ±%'),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 8),
                DropdownButton<String>(
                  value: _unit,
                  items: [for (final u in ['кг/га', 'л/га']) DropdownMenuItem(value: u, child: Text(u))],
                  onChanged: (x) => setState(() => _unit = x ?? _unit),
                ),
              ]),
              const SizedBox(height: 8),
              for (var c = 0; c < z.k; c++)
                Row(children: [
                  Container(width: 16, height: 16, color: _zoneColor(c, z.k)),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text('${zoneName(z.k, c)} · ${_my != null ? 'индекс' : 'NDVI'} '
                          '${z.meanNdvi[c].isNaN ? '—' : z.meanNdvi[c].toStringAsFixed(2)}')),
                  Text('${fmtHa(z.areaM2[c] / 10000)} · '),
                  Text('${_rates[c].toStringAsFixed(1)} $_unit', style: const TextStyle(fontWeight: FontWeight.w700)),
                ]),
              const SizedBox(height: 4),
              Text(
                'Итого: ${_totalProduct(z).toStringAsFixed(1)} ${_unit.split('/').first} '
                '(при единой норме ${((parseNum(_base.text) ?? 0) * z.areaM2.fold<double>(0, (a, b) => a + b) / 10000).toStringAsFixed(1)})',
                style: TextStyle(color: a.muted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                OutlinedButton.icon(onPressed: () => _export(false), icon: const Icon(Icons.download), label: const Text('Shapefile')),
                OutlinedButton.icon(onPressed: () => _export(true), icon: const Icon(Icons.download), label: const Text('ISOXML')),
              ]),
              Text('Shapefile открывают Trimble, John Deere, Raven, Topcon, Agrotronic; ISOXML — терминалы ISOBUS.',
                  style: TextStyle(color: a.muted, fontSize: 12)),
            ],
          ]),
        ),
      ]),
    );
  }

  double _totalProduct(ZoneMap z) {
    final r = _rates;
    var t = 0.0;
    for (var c = 0; c < z.k; c++) {
      t += r[c] * z.areaM2[c] / 10000;
    }
    return t;
  }

  Widget _trend(List<NdviPoint> v) {
    if (v.length < 2) return const SizedBox.shrink();
    final a = Agro.of(context);
    final last = v.last, prev = v[v.length - 2];
    final d = last.mean - prev.mean;
    final peak = v.reduce((x, y) => x.mean >= y.mean ? x : y);
    final txt = d.abs() < 0.03
        ? 'Без заметных изменений с ${dm(prev.date)}'
        : d > 0
            ? 'Рост NDVI на ${d.toStringAsFixed(2)} с ${dm(prev.date)}'
            : 'Снижение NDVI на ${d.abs().toStringAsFixed(2)} с ${dm(prev.date)} — проверьте поле (засуха, болезни, вредители, уборка)';
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(txt, style: TextStyle(color: d < -0.03 ? a.bad : null)),
        Text('Пик сезона: ${peak.mean.toStringAsFixed(2)} (${dm(peak.date)})', style: TextStyle(color: a.muted, fontSize: 13)),
      ]),
    );
  }
}

Color _zoneColor(int c, int k) => ndviColor(0.15 + 0.7 * (k == 1 ? 1 : c / (k - 1)));

/// Зоны поверх карты (склеенные прямоугольники).
class _ZoneLayer extends StatelessWidget {
  final ZoneMap z;
  const _ZoneLayer(this.z);

  @override
  Widget build(BuildContext context) {
    return PolygonLayer(polygons: [
      for (var c = 0; c < z.k; c++)
        for (final r in zoneRects(z, c))
          Polygon(points: r, color: _zoneColor(c, z.k).withValues(alpha: .75), borderStrokeWidth: 0),
    ]);
  }
}

