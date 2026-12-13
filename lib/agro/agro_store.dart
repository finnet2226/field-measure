import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../data/secure.dart';
import '../data/storage.dart';

/// Вид работы в журнале.
enum WorkKind { tillage, sowing, fertilizer, spraying, harvest, other }

const workKindNames = {
  WorkKind.tillage: 'Обработка почвы',
  WorkKind.sowing: 'Посев',
  WorkKind.fertilizer: 'Удобрения',
  WorkKind.spraying: 'Защита растений (СЗР)',
  WorkKind.harvest: 'Уборка',
  WorkKind.other: 'Другое',
};

/// Запись журнала работ по полю.
class WorkEntry {
  final String id;
  String fieldId; // запись поля (сезонная)
  String lineage; // поле между сезонами
  String season;
  DateTime date;
  WorkKind kind;
  String operation; // «Культивация», «Посев СЗС» …
  String machine;
  String operator;
  String product; // препарат / семена / удобрение
  double? rate;
  String rateUnit; // кг/га, л/га, т/га, шт/га
  double areaHa;
  String note;
  String source; // '' вручную, 'fort' — из Fort Monitor

  WorkEntry({
    required this.id,
    required this.fieldId,
    required this.lineage,
    required this.season,
    required this.date,
    this.kind = WorkKind.other,
    this.operation = '',
    this.machine = '',
    this.operator = '',
    this.product = '',
    this.rate,
    this.rateUnit = 'кг/га',
    this.areaHa = 0,
    this.note = '',
    this.source = '',
  });

  /// Общий расход за работу (норма × площадь).
  double? get total => rate == null ? null : rate! * areaHa;

  Map<String, dynamic> toJson() => {
        'id': id,
        'fieldId': fieldId,
        'lineage': lineage,
        'season': season,
        'date': date.toIso8601String(),
        'kind': kind.name,
        'operation': operation,
        'machine': machine,
        'operator': operator,
        'product': product,
        'rate': rate,
        'rateUnit': rateUnit,
        'areaHa': areaHa,
        'note': note,
        'source': source,
      };

  factory WorkEntry.fromJson(Map<String, dynamic> j) => WorkEntry(
        id: '${j['id']}',
        fieldId: '${j['fieldId'] ?? ''}',
        lineage: '${j['lineage'] ?? ''}',
        season: '${j['season'] ?? ''}',
        date: DateTime.tryParse('${j['date']}') ?? DateTime.now(),
        kind: WorkKind.values.firstWhere((k) => k.name == j['kind'], orElse: () => WorkKind.other),
        operation: '${j['operation'] ?? ''}',
        machine: '${j['machine'] ?? ''}',
        operator: '${j['operator'] ?? ''}',
        product: '${j['product'] ?? ''}',
        rate: (j['rate'] as num?)?.toDouble(),
        rateUnit: '${j['rateUnit'] ?? 'кг/га'}',
        areaHa: ((j['areaHa'] ?? 0) as num).toDouble(),
        note: '${j['note'] ?? ''}',
        source: '${j['source'] ?? ''}',
      );
}

/// Рейс с поля (взвешивание).
class HarvestLoad {
  DateTime date;
  double netKg; // физический вес нетто
  double creditKg; // зачётный вес (после подработки: влажность, сорность)
  String note;
  HarvestLoad({required this.date, this.netKg = 0, this.creditKg = 0, this.note = ''});

  Map<String, dynamic> toJson() => {'date': date.toIso8601String(), 'net': netKg, 'credit': creditKg, 'note': note};
  factory HarvestLoad.fromJson(Map<String, dynamic> j) => HarvestLoad(
        date: DateTime.tryParse('${j['date']}') ?? DateTime.now(),
        netKg: ((j['net'] ?? 0) as num).toDouble(),
        creditKg: ((j['credit'] ?? 0) as num).toDouble(),
        note: '${j['note'] ?? ''}',
      );
}

/// Урожай поля за сезон.
class Harvest {
  final String fieldId;
  String lineage;
  String season;
  String crop;
  List<HarvestLoad> loads;
  double? manualYield; // ц/га — если введена вручную
  double? areaHa; // убранная площадь (если отличается от площади поля)

  Harvest({
    required this.fieldId,
    required this.lineage,
    required this.season,
    this.crop = '',
    List<HarvestLoad>? loads,
    this.manualYield,
    this.areaHa,
  }) : loads = loads ?? [];

  double get creditKg => loads.fold<double>(0, (a, l) => a + (l.creditKg > 0 ? l.creditKg : l.netKg));
  double get netKg => loads.fold<double>(0, (a, l) => a + l.netKg);

  /// Урожайность, ц/га: введённая вручную или по зачётному весу.
  double? yieldCha(double fieldAreaHa) {
    if (manualYield != null) return manualYield;
    final a = (areaHa ?? 0) > 0 ? areaHa! : fieldAreaHa;
    if (a <= 0 || creditKg <= 0) return null;
    return creditKg / 100 / a;
  }

  /// Валовой сбор, т.
  double grossT(double fieldAreaHa) {
    if (manualYield != null) {
      final a = (areaHa ?? 0) > 0 ? areaHa! : fieldAreaHa;
      return manualYield! * a / 10;
    }
    return creditKg / 1000;
  }

  Map<String, dynamic> toJson() => {
        'fieldId': fieldId,
        'lineage': lineage,
        'season': season,
        'crop': crop,
        'loads': loads.map((e) => e.toJson()).toList(),
        'manualYield': manualYield,
        'areaHa': areaHa,
      };

  factory Harvest.fromJson(Map<String, dynamic> j) => Harvest(
        fieldId: '${j['fieldId']}',
        lineage: '${j['lineage'] ?? ''}',
        season: '${j['season'] ?? ''}',
        crop: '${j['crop'] ?? ''}',
        loads: ((j['loads'] ?? []) as List).whereType<Map>().map((e) => HarvestLoad.fromJson(e.cast<String, dynamic>())).toList(),
        manualYield: (j['manualYield'] as num?)?.toDouble(),
        areaHa: (j['areaHa'] as num?)?.toDouble(),
      );
}

/// Значение NDVI поля на дату снимка.
class NdviPoint {
  final DateTime date;
  final String item; // id сцены Sentinel-2
  final double mean, min, max, p10, p90;
  final double cloud; // доля облаков/теней над полем, %
  NdviPoint(this.date, this.item, this.mean, this.min, this.max, this.p10, this.p90, this.cloud);

  Map<String, dynamic> toJson() =>
      {'d': date.toIso8601String(), 'i': item, 'm': mean, 'mn': min, 'mx': max, 'p10': p10, 'p90': p90, 'c': cloud};
  factory NdviPoint.fromJson(Map<String, dynamic> j) => NdviPoint(
        DateTime.parse('${j['d']}'),
        '${j['i']}',
        (j['m'] as num).toDouble(),
        ((j['mn'] ?? 0) as num).toDouble(),
        ((j['mx'] ?? 0) as num).toDouble(),
        ((j['p10'] ?? 0) as num).toDouble(),
        ((j['p90'] ?? 0) as num).toDouble(),
        ((j['c'] ?? 0) as num).toDouble(),
      );
}

/// Все агро-данные хозяйства (отдельный файл agro.json).
class AgroData {
  List<WorkEntry> works = [];
  Map<String, Harvest> harvests = {}; // fieldId → урожай
  Map<String, Map<String, String>> plans = {}; // lineage → сезон → плановая культура
  Map<String, List<NdviPoint>> ndvi = {}; // fieldId → ряд NDVI
  Map<String, String> ndviSig = {}; // fieldId → подпись контура (сброс кэша при правке)
  Map<String, Map<String, dynamic>> params = {}; // fieldId → параметры (дата посева, почва, запас влаги)
  Map<String, Map<String, dynamic>> cadWatch = {}; // fieldId → снимок кадастрового участка
  List<Map<String, dynamic>> cadEvents = []; // история изменений кадастра
  Map<String, String> operators = {}; // id техники Fort → механизатор
  // экономика
  Map<String, double> prices = {}; // препарат/материал → цена за единицу (кг или л)
  Map<String, double> cropPrices = {}; // культура → цена за тонну
  Map<String, double> opCosts = {}; // вид работы (WorkKind.name) → стоимость работы за га
  double leasePerHa = 0; // аренда за га в год
  Map<String, List<Map<String, dynamic>>> extraCosts = {}; // fieldId → прочие затраты [{name, sum}]
  List<String> seenAlerts = []; // уже показанные предупреждения (погода, пожары)

  Map<String, dynamic> toJson() => {
        'version': 1,
        'works': works.map((e) => e.toJson()).toList(),
        'harvests': harvests.map((k, v) => MapEntry(k, v.toJson())),
        'plans': plans,
        'ndvi': ndvi.map((k, v) => MapEntry(k, v.map((e) => e.toJson()).toList())),
        'ndviSig': ndviSig,
        'params': params,
        'cadWatch': cadWatch,
        'cadEvents': cadEvents,
        'operators': operators,
        'prices': prices,
        'cropPrices': cropPrices,
        'opCosts': opCosts,
        'leasePerHa': leasePerHa,
        'extraCosts': extraCosts,
        'seenAlerts': seenAlerts,
      };

  static AgroData fromJson(Map<String, dynamic> j) {
    final d = AgroData();
    d.works = ((j['works'] ?? []) as List).whereType<Map>().map((e) => WorkEntry.fromJson(e.cast<String, dynamic>())).toList();
    final h = j['harvests'];
    if (h is Map) {
      for (final e in h.entries) {
        if (e.value is Map) d.harvests['${e.key}'] = Harvest.fromJson((e.value as Map).cast<String, dynamic>());
      }
    }
    final p = j['plans'];
    if (p is Map) {
      for (final e in p.entries) {
        if (e.value is Map) {
          d.plans['${e.key}'] = {for (final x in (e.value as Map).entries) '${x.key}': '${x.value}'};
        }
      }
    }
    final n = j['ndvi'];
    if (n is Map) {
      for (final e in n.entries) {
        if (e.value is List) {
          d.ndvi['${e.key}'] = (e.value as List)
              .whereType<Map>()
              .map((x) {
                try {
                  return NdviPoint.fromJson(x.cast<String, dynamic>());
                } catch (_) {
                  return null;
                }
              })
              .whereType<NdviPoint>()
              .toList();
        }
      }
    }
    final s = j['ndviSig'];
    if (s is Map) d.ndviSig = {for (final e in s.entries) '${e.key}': '${e.value}'};
    Map<String, Map<String, dynamic>> mm(dynamic x) => x is Map
        ? {for (final e in x.entries) if (e.value is Map) '${e.key}': (e.value as Map).cast<String, dynamic>()}
        : {};
    d.params = mm(j['params']);
    d.cadWatch = mm(j['cadWatch']);
    final ce = j['cadEvents'];
    if (ce is List) d.cadEvents = ce.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    final op = j['operators'];
    if (op is Map) d.operators = {for (final e in op.entries) '${e.key}': '${e.value}'};
    Map<String, double> md(dynamic x) =>
        x is Map ? {for (final e in x.entries) if (e.value is num) '${e.key}': (e.value as num).toDouble()} : {};
    d.prices = md(j['prices']);
    d.cropPrices = md(j['cropPrices']);
    d.opCosts = md(j['opCosts']);
    d.leasePerHa = ((j['leasePerHa'] ?? 0) as num).toDouble();
    final ec = j['extraCosts'];
    if (ec is Map) {
      d.extraCosts = {
        for (final e in ec.entries)
          if (e.value is List) '${e.key}': (e.value as List).whereType<Map>().map((x) => x.cast<String, dynamic>()).toList()
      };
    }
    final sa = j['seenAlerts'];
    if (sa is List) d.seenAlerts = sa.map((e) => '$e').toList();
    return d;
  }

  List<WorkEntry> worksFor(FieldRecord f) =>
      works.where((w) => w.fieldId == f.id || (w.lineage == f.lineage && w.season == f.season)).toList()
        ..sort((a, b) => b.date.compareTo(a.date));

  /// Работы этого поля во всех сезонах.
  List<WorkEntry> worksOfLineage(String lineage) => works.where((w) => w.lineage == lineage).toList();
}

class AgroStore {
  static AgroData? _cache;
  static final changed = ValueNotifier<int>(0);

  static Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}${Platform.pathSeparator}agro.json');
  }

  static Future<AgroData>? _loading;
  static Future<void> _queue = Future.value();

  static Future<AgroData> _read(File f) async =>
      AgroData.fromJson(jsonDecode(await Secure.decrypt(await f.readAsString())) as Map<String, dynamic>);

  static Future<AgroData> load() async {
    if (_cache != null) return _cache!;
    // одновременные первые вызовы получают один и тот же объект
    return _loading ??= () async {
      final f = await _file();
      if (!await f.exists()) return _cache = AgroData();
      try {
        return _cache = await _read(f);
      } catch (_) {
        // повреждённый файл не затираем: откладываем копию и берём предыдущую версию
        try {
          await f.copy('${f.path}.broken_${DateTime.now().millisecondsSinceEpoch}');
        } catch (_) {}
        try {
          final b = File('${f.path}.bak');
          if (await b.exists()) return _cache = await _read(b);
        } catch (_) {}
        return _cache = AgroData();
      }
    }();
  }

  /// Сохранение строго по очереди; прежняя версия файла остаётся как .bak.
  static Future<void> save([AgroData? d]) {
    final c = Completer<void>();
    _queue = _queue.then((_) async {
      try {
        final data = d ?? await load();
        _cache = data;
        final f = await _file();
        final tmp = File('${f.path}.tmp');
        final json = jsonEncode(data.toJson());
        await tmp.writeAsString(FieldStore.encrypt ? await Secure.encrypt(json) : json, flush: true);
        if (await f.exists()) {
          try {
            await f.copy('${f.path}.bak');
          } catch (_) {}
          await f.delete();
        }
        await tmp.rename(f.path);
        changed.value++;
        c.complete();
      } catch (e, st) {
        c.completeError(e, st);
      }
    });
    return c.future;
  }

  /// Для резервной копии.
  static Future<String> exportJson() async => jsonEncode((await load()).toJson());

  static Future<void> importJson(String raw, {required bool replace}) async {
    final inc = AgroData.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    if (replace) {
      await save(inc);
      return;
    }
    final cur = await load();
    final ids = cur.works.map((e) => e.id).toSet();
    cur.works.addAll(inc.works.where((e) => !ids.contains(e.id)));
    cur.harvests.addAll(inc.harvests);
    for (final e in inc.plans.entries) {
      cur.plans.putIfAbsent(e.key, () => {}).addAll(e.value);
    }
    cur.ndvi.addAll(inc.ndvi);
    cur.ndviSig.addAll(inc.ndviSig);
    cur.params.addAll(inc.params);
    cur.cadWatch.addAll(inc.cadWatch);
    cur.cadEvents.addAll(inc.cadEvents);
    cur.operators.addAll(inc.operators);
    cur.prices.addAll(inc.prices);
    cur.cropPrices.addAll(inc.cropPrices);
    cur.opCosts.addAll(inc.opCosts);
    if (inc.leasePerHa > 0) cur.leasePerHa = inc.leasePerHa;
    cur.extraCosts.addAll(inc.extraCosts);
    await save(cur);
  }

  static String newId() => DateTime.now().microsecondsSinceEpoch.toRadixString(36);
}
