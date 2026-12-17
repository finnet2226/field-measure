import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cadastre/cadastre.dart';
import '../geo/measure.dart';
import 'secure.dart';
import 'app_dirs.dart';

/// Тип замера: площадь (полигон), расстояние (линия), точка интереса.
enum MeasureType { area, distance, poi }

extension MeasureTypeName on MeasureType {
  String get title => switch (this) {
        MeasureType.area => 'Площадь',
        MeasureType.distance => 'Расстояние',
        MeasureType.poi => 'Точка',
      };
}

/// Палитра цветов для замеров.
const measureColors = <int>[
  0xFFFFEB3B, 0xFF4CAF50, 0xFF03A9F4, 0xFFFF9800,
  0xFFE91E63, 0xFF9C27B0, 0xFFF44336, 0xFFFFFFFF,
];

String defaultSeason() => '${DateTime.now().year}';

/// Дополнительная часть поля (для полей из нескольких несоприкасающихся участков).
class FieldPart {
  List<LatLng> outer;
  List<List<LatLng>> holes;
  FieldPart(this.outer, [List<List<LatLng>>? holes]) : holes = holes ?? [];

  double get area =>
      (Measure.area(outer) - holes.fold<double>(0, (a, h) => a + Measure.area(h))).clamp(0, double.infinity).toDouble();

  static List<List<double>> _enc(List<LatLng> l) => l.map((p) => [p.latitude, p.longitude]).toList();
  static List<LatLng> _dec(dynamic l) =>
      (l as List).map((p) => LatLng((p[0] as num).toDouble(), (p[1] as num).toDouble())).toList();

  Map<String, dynamic> toJson() => {'outer': _enc(outer), 'holes': holes.map(_enc).toList()};

  factory FieldPart.fromJson(Map<String, dynamic> j) =>
      FieldPart(_dec(j['outer']), ((j['holes'] ?? []) as List).map(_dec).toList());
}

class FieldRecord {
  final String id;
  String name;
  MeasureType type;
  List<LatLng> points;
  final DateTime created;
  DateTime updated;
  String note;
  String group;
  String season;
  bool archived;
  int color;
  List<String> photos;
  List<List<LatLng>> holes; // вырезы (пруд, овраг, столбы)
  String crop; // культура сезона
  String lineage; // связь одного поля между сезонами
  double strokeWidth;
  bool dashed;
  double fillOpacity;
  int hatch; // 0 по культуре, 1 нет, 2..6 — вид штриховки
  DateTime? deletedAt; // в корзине
  List<FieldPart> parts; // дополнительные части (объединённые поля)
  String parentId; // загонка: id поля, к которому она относится
  String role; // '' — обычная запись, 'sown' — фактически посеянная площадь поля в этом сезоне
  bool hidden; // не показывать на карте (остаётся в списке)
  List<Map<String, dynamic>> mergedFrom; // исходные поля объединения — для разъединения
  List<Map<String, dynamic>> history; // журнал изменений: {t: время, d: устройство, w: что изменено}

  FieldRecord({
    required this.id,
    required this.name,
    required this.points,
    required this.created,
    DateTime? updated,
    this.type = MeasureType.area,
    this.note = '',
    this.group = '',
    this.season = '',
    this.archived = false,
    this.color = 0xFFFFEB3B,
    List<String>? photos,
    List<List<LatLng>>? holes,
    this.crop = '',
    String? lineage,
    this.strokeWidth = 2.5,
    this.dashed = false,
    this.fillOpacity = 0.2,
    this.hatch = 0,
    this.deletedAt,
    List<FieldPart>? parts,
    this.parentId = '',
    this.role = '',
    this.hidden = false,
    List<Map<String, dynamic>>? mergedFrom,
    List<Map<String, dynamic>>? history,
  })  : parts = parts ?? [],
        mergedFrom = mergedFrom ?? [],
        history = history ?? [],
        updated = updated ?? created,
        photos = photos ?? [],
        holes = holes ?? [],
        lineage = lineage ?? id;

  bool get deleted => deletedAt != null;

  /// Площадь брутто (по внешним контурам всех частей).
  double get grossArea => type == MeasureType.area
      ? Measure.area(points) + parts.fold<double>(0, (a, p) => a + Measure.area(p.outer))
      : 0;

  /// Площадь вырезов (всех частей).
  double get holesArea =>
      holes.fold<double>(0, (a, h) => a + Measure.area(h)) +
      parts.fold<double>(0, (a, p) => a + p.holes.fold<double>(0, (b, h) => b + Measure.area(h)));

  // кэш площади: пересчёт только при изменении контура
  double? _areaMemo;
  int _areaKey = 0;
  int get _geomKey => Object.hash(identityHashCode(points), points.length, points.isEmpty ? null : points.first,
      points.isEmpty ? null : points.last, identityHashCode(holes), holes.length, identityHashCode(parts), parts.length);

  /// Площадь нетто (за вычетом вырезов).
  double get area {
    if (type != MeasureType.area) return 0;
    final k = _geomKey;
    if (_areaMemo != null && k == _areaKey) return _areaMemo!;
    _areaKey = k;
    return _areaMemo = (grossArea - holesArea).clamp(0, double.infinity).toDouble();
  }

  /// Все части поля: основная + дополнительные.
  List<FieldPart> get allParts => [FieldPart(points, holes), ...parts];

  bool get multiPart => parts.isNotEmpty;
  double get perimeter => switch (type) {
        MeasureType.area => Measure.length(points) + parts.fold<double>(0, (a, p) => a + Measure.length(p.outer)),
        MeasureType.distance => Measure.length(points, closed: false),
        MeasureType.poi => 0,
      };

  /// Центр (среднее вершин) — для навигации к полю.
  LatLng get center {
    var la = 0.0, lo = 0.0;
    for (final p in points) {
      la += p.latitude;
      lo += p.longitude;
    }
    return LatLng(la / points.length, lo / points.length);
  }

  FieldRecord copy() => FieldRecord.fromJson(toJson());

  /// Загонка, выделенная из поля.
  bool get isStrip => parentId.isNotEmpty;

  /// Контур «фактически посеяно» (привязан к полю и сезону; в списках и расчётах полей не участвует, как и загонка).
  bool get isSown => role == 'sown';

  /// Загонка без контура посева.
  bool get isPlainStrip => isStrip && !isSown;

  /// Поле получено объединением и может быть разъединено.
  bool get canUnmerge => mergedFrom.isNotEmpty;

  /// Записать изменение в журнал поля (последние 40 записей).
  void logChange(String what, {String? device, DateTime? at}) {
    history.add({'t': (at ?? DateTime.now()).toIso8601String(), 'd': device ?? FieldStore.device, 'w': what});
    if (history.length > 40) history.removeRange(0, history.length - 40);
  }

  /// Что изменилось по сравнению с прежней версией записи (для журнала изменений).
  List<String> diffFrom(FieldRecord o) {
    String ha(double m2) => '${(m2 / 10000).toStringAsFixed(2)} га';
    final out = <String>[];
    if (o.name != name) out.add('Название: «${o.name}» → «$name»');
    if (o.crop != crop) out.add('Культура: ${o.crop.isEmpty ? '—' : o.crop} → ${crop.isEmpty ? '—' : crop}');
    if (o.group != group) out.add('Группа: ${o.group.isEmpty ? '—' : o.group} → ${group.isEmpty ? '—' : group}');
    if (o.season != season) out.add('Сезон: ${o.season} → $season');
    final geo = o.points.length != points.length ||
        o.holes.length != holes.length ||
        o.parts.length != parts.length ||
        (o.area - area).abs() > 1 ||
        (points.isNotEmpty && o.points.isNotEmpty && (o.points.first != points.first || o.points.last != points.last));
    if (geo) out.add(type == MeasureType.area ? 'Контур: ${ha(o.area)} → ${ha(area)}' : 'Изменены точки');
    if (o.color != color || o.hatch != hatch || o.dashed != dashed) out.add('Оформление');
    if (o.note != note) out.add('Заметка');
    if (o.photos.length != photos.length) out.add('Фото: ${o.photos.length} → ${photos.length}');
    if (o.archived != archived) out.add(archived ? 'В архив' : 'Из архива');
    if (o.hidden != hidden) out.add(hidden ? 'Скрыто на карте' : 'Показано на карте');
    if (o.parentId != parentId) out.add(parentId.isEmpty ? 'Отвязано от поля' : 'Привязано к полю');
    return out;
  }

  /// Все фото записи, включая фото исходных полей объединения.
  Iterable<String> get allPhotoRefs sync* {
    yield* photos;
    for (final m in mergedFrom) {
      try {
        yield* FieldRecord.fromJson(m).allPhotoRefs;
      } catch (_) {}
    }
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'type': type.name,
        'note': note,
        'group': group,
        'season': season,
        'archived': archived,
        'color': color,
        'photos': photos,
        'holes': holes.map((h) => h.map((p) => [p.latitude, p.longitude]).toList()).toList(),
        'crop': crop,
        'lineage': lineage,
        'strokeWidth': strokeWidth,
        'dashed': dashed,
        'fillOpacity': fillOpacity,
        'hatch': hatch,
        'deletedAt': deletedAt?.toIso8601String(),
        'parts': parts.map((p) => p.toJson()).toList(),
        if (parentId.isNotEmpty) 'parent': parentId,
        if (role.isNotEmpty) 'role': role,
        if (hidden) 'hidden': true,
        if (mergedFrom.isNotEmpty) 'merged': mergedFrom,
        if (history.isNotEmpty) 'hist': history,
        'created': created.toIso8601String(),
        'updated': updated.toIso8601String(),
        'points': points.map((p) => [p.latitude, p.longitude]).toList(),
      };

  factory FieldRecord.fromJson(Map<String, dynamic> j) => FieldRecord(
        id: j['id'] as String,
        name: j['name'] as String,
        type: MeasureType.values.firstWhere((t) => t.name == j['type'],
            orElse: () => MeasureType.area),
        note: (j['note'] ?? '') as String,
        group: (j['group'] ?? '') as String,
        season: (j['season'] ?? '') as String,
        archived: (j['archived'] ?? false) as bool,
        color: (j['color'] ?? 0xFFFFEB3B) as int,
        photos: List<String>.from((j['photos'] ?? []) as List),
        holes: ((j['holes'] ?? []) as List)
            .map((h) => (h as List)
                .map((p) => LatLng((p[0] as num).toDouble(), (p[1] as num).toDouble()))
                .toList())
            .toList(),
        crop: (j['crop'] ?? '') as String,
        lineage: j['lineage'] as String?,
        strokeWidth: ((j['strokeWidth'] ?? 2.5) as num).toDouble(),
        dashed: (j['dashed'] ?? false) as bool,
        fillOpacity: ((j['fillOpacity'] ?? 0.2) as num).toDouble(),
        hatch: (j['hatch'] ?? 0) as int,
        deletedAt: j['deletedAt'] == null ? null : DateTime.parse(j['deletedAt'] as String),
        parts: ((j['parts'] ?? []) as List).map((e) => FieldPart.fromJson((e as Map).cast<String, dynamic>())).toList(),
        parentId: (j['parent'] ?? '') as String,
        role: (j['role'] ?? '') as String,
        hidden: (j['hidden'] ?? false) as bool,
        mergedFrom: [for (final m in (j['merged'] ?? const []) as List) (m as Map).cast<String, dynamic>()],
        history: [for (final m in (j['hist'] ?? const []) as List) (m as Map).cast<String, dynamic>()],
        created: DateTime.parse(j['created'] as String),
        updated: j['updated'] == null ? null : DateTime.parse(j['updated'] as String),
        points: (j['points'] as List)
            .map((p) => LatLng((p[0] as num).toDouble(), (p[1] as num).toDouble()))
            .toList(),
      );
}

class FieldStore {
  /// Название устройства для журнала изменений («Телефон», «Компьютер» или своё).
  static String device = Platform.isWindows || Platform.isLinux || Platform.isMacOS ? 'Компьютер' : 'Телефон';

  static Future<File> _file() async {
    final dir = await AppDirs.data();
    return File('${dir.path}${Platform.pathSeparator}fields.json');
  }

  /// Папка для фотографий к замерам.
  static Future<Directory> photoDir() async {
    final dir = await getApplicationSupportDirectory();
    final d = Directory('${dir.path}${Platform.pathSeparator}photos');
    await d.create(recursive: true);
    return d;
  }

  /// Шифровать файл замеров (включается в Настройках → Защита).
  static bool encrypt = false;

  // разобранный JSON в памяти: повторные загрузки без чтения и расшифровки файла
  static List<dynamic>? _cache;
  static Future<void> _queue = Future.value();

  /// Записи в файл — строго по очереди (иначе одновременные сохранения затирают друг друга).
  static Future<T> _serial<T>(Future<T> Function() job) {
    final c = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        c.complete(await job());
      } catch (e, st) {
        c.completeError(e, st);
      }
    });
    return c.future;
  }

  static Future<List<dynamic>?> _readFile(File f) async {
    if (!await f.exists()) return null;
    final raw = await Secure.decrypt(await f.readAsString());
    return jsonDecode(raw) as List;
  }

  static Future<List<dynamic>> _raw() async {
    if (_cache != null) return _cache!;
    final f = await _file();
    if (!await f.exists()) return _cache = [];
    try {
      return _cache = (await _readFile(f))!;
    } catch (_) {
      // файл повреждён: не затираем его, откладываем копию и берём предыдущую версию
      try {
        await f.copy('${f.path}.broken_${DateTime.now().millisecondsSinceEpoch}');
      } catch (_) {}
      try {
        final b = await _readFile(File('${f.path}.bak'));
        if (b != null) return _cache = b;
      } catch (_) {}
      return _cache = [];
    }
  }

  /// Все записи, включая корзину.
  static Future<List<FieldRecord>> loadAll() async {
    final list = await _raw();
    final all = <FieldRecord>[];
    for (final e in list) {
      try {
        all.add(FieldRecord.fromJson((e as Map).cast<String, dynamic>()));
      } catch (_) {} // одна испорченная запись не должна скрывать остальные
    }
    // корзина старше 30 дней не показывается; из файла уйдёт при следующем сохранении
    final limit = DateTime.now().subtract(const Duration(days: 30));
    all.removeWhere((e) => e.deletedAt != null && e.deletedAt!.isBefore(limit));
    return all;
  }

  /// Записи без корзины.
  static Future<List<FieldRecord>> load() async => (await loadAll()).where((e) => !e.deleted).toList();

  static Future<List<FieldRecord>> trash() async => (await loadAll()).where((e) => e.deleted).toList();

  /// Запись файла: прежняя версия сохраняется как .bak, новая пишется через временный файл.
  static Future<void> _write(List<FieldRecord> items) async {
    final f = await _file();
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    final json = jsonEncode(items.map((e) => e.toJson()).toList());
    await tmp.writeAsString(encrypt ? await Secure.encrypt(json) : json, flush: true);
    if (await f.exists()) {
      try {
        await f.copy('${f.path}.bak');
      } catch (_) {}
      await f.delete();
    }
    await tmp.rename(f.path);
    // отдельная копия: записи в памяти не должны менять кэш задним числом
    _cache = jsonDecode(json) as List;
  }

  static Future<void> saveAll(List<FieldRecord> items) => _serial(() => _write(items));

  /// Изменение списка «прочитать → изменить → записать» одним шагом очереди.
  static Future<void> _modify(void Function(List<FieldRecord> all) change) => _serial(() async {
        final all = await loadAll();
        change(all);
        await _write(all);
      });

  /// Добавляет или обновляет запись (по id).
  static Future<void> upsert(FieldRecord r) => upsertAll([r]);

  static Future<void> upsertAll(List<FieldRecord> rs, {bool log = true}) => _modify((all) {
        final idx = {for (var i = 0; i < all.length; i++) all[i].id: i};
        final now = DateTime.now();
        for (final r in rs) {
          final i = idx[r.id];
          if (i != null) {
            if (log) {
              final d = r.diffFrom(all[i]);
              if (d.isNotEmpty) {
                r.logChange(d.join('; '));
                // любое изменение — свежая дата (по ней синхронизация выбирает версию)
                if (!r.updated.isAfter(all[i].updated)) r.updated = now;
              }
            }
            all[i] = r;
          } else {
            if (log && r.history.isEmpty) r.logChange('Создано');
            idx[r.id] = all.length;
            all.add(r);
          }
        }
      });

  static Future<void> addAll(List<FieldRecord> rs) => upsertAll(rs);

  /// Удаление в корзину (хранится 30 дней).
  static Future<void> remove(String id) => removeAll({id});

  static Future<void> removeAll(Set<String> ids) => _modify((all) {
        final now = DateTime.now();
        for (final e in all) {
          if (ids.contains(e.id)) {
            e.deletedAt = now;
            e.updated = now;
            e.logChange('В корзину');
          }
        }
      });

  static Future<void> restore(Set<String> ids) => _modify((all) {
        final now = DateTime.now();
        for (final e in all) {
          if (ids.contains(e.id)) {
            e.deletedAt = null;
            e.updated = now;
            e.logChange('Восстановлено из корзины');
          }
        }
      });

  /// Удалить навсегда.
  /// Поля, удалённые навсегда (id → время, мс) — чтобы синхронизация не вернула их с другого устройства.
  static Future<Map<String, int>> tomb() async {
    try {
      final p = await SharedPreferences.getInstance();
      final m = jsonDecode(p.getString('fields_tomb') ?? '{}') as Map;
      return {for (final e in m.entries) if (e.value is num) '${e.key}': (e.value as num).toInt()};
    } catch (_) {
      return {};
    }
  }

  static Future<void> saveTomb(Map<String, int> t) async {
    final old = DateTime.now().millisecondsSinceEpoch - const Duration(days: 180).inMilliseconds;
    t.removeWhere((_, v) => v < old);
    final p = await SharedPreferences.getInstance();
    await p.setString('fields_tomb', jsonEncode(t));
  }

  /// Слияние с данными другого устройства: по каждому полю остаётся более свежая версия.
  /// Возвращает число изменённых локально записей.
  /// [since] — время прошлой удачной синхронизации: если запись изменили и здесь, и на другом устройстве
  /// после неё, это конфликт; остаётся более свежая версия, а о конфликте сообщается в [onConflict].
  static Future<int> mergeRemote(List<FieldRecord> remote, Map<String, int> remoteTomb,
      {DateTime? since, void Function(String name, bool keptRemote)? onConflict}) async {
    final tb = {...await FieldStore.tomb(), ...remoteTomb};
    var changed = 0;
    await _modify((all) {
      final byId = {for (var i = 0; i < all.length; i++) all[i].id: i};
      for (final r in remote) {
        final t = tb[r.id];
        if (t != null && t >= r.updated.millisecondsSinceEpoch) continue; // удалено навсегда
        final i = byId[r.id];
        if (i == null) {
          byId[r.id] = all.length;
          all.add(r);
          changed++;
        } else if (r.updated.isAfter(all[i].updated)) {
          if (since != null && all[i].updated.isAfter(since) && r.updated.isAfter(since)) onConflict?.call(r.name, true);
          all[i] = r;
          changed++;
        } else if (since != null && r.updated.isAfter(since) && all[i].updated.isAfter(r.updated) &&
            jsonEncode(r.toJson()) != jsonEncode(all[i].toJson())) {
          onConflict?.call(all[i].name, false);
        }
      }
      final before = all.length;
      all.removeWhere((e) {
        final t = tb[e.id];
        return t != null && t >= e.updated.millisecondsSinceEpoch;
      });
      changed += before - all.length;
    });
    await saveTomb(tb);
    return changed;
  }

  static Future<void> purge(Set<String> ids) async {
    final t = await tomb();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final id in ids) {
      t[id] = now;
    }
    await saveTomb(t);
    final all = await loadAll();
    final gone = all.where((e) => ids.contains(e.id)).toList();
    // фото, на которые ссылаются оставшиеся записи (копии, объединённые поля), не удаляем
    final keep = {for (final e in all) if (!ids.contains(e.id)) ...e.allPhotoRefs};
    await _modify((all) => all.removeWhere((e) => ids.contains(e.id)));
    for (final g in gone) {
      for (final p in g.allPhotoRefs) {
        if (keep.contains(p)) continue;
        try {
          await File(p).delete();
        } catch (_) {}
      }
    }
  }

  /// Разъединение: исходные поля возвращаются (из корзины или из сохранённой копии),
  /// объединённое поле уходит в корзину. Возвращает число восстановленных полей.
  static Future<int> unmerge(FieldRecord merged) async {
    var n = 0;
    await _modify((all) {
      final idx = {for (var i = 0; i < all.length; i++) all[i].id: i};
      for (final m in merged.mergedFrom) {
        final FieldRecord src;
        try {
          src = FieldRecord.fromJson(m);
        } catch (_) {
          continue;
        }
        src.deletedAt = null;
        src.updated = DateTime.now();
        src.logChange('Возвращено разъединением «${merged.name}»');
        final i = idx[src.id];
        if (i != null) {
          all[i] = src;
        } else {
          all.add(src);
        }
        n++;
      }
      for (final e in all) {
        if (e.id == merged.id) {
          e.deletedAt = DateTime.now();
          e.updated = DateTime.now();
          e.logChange('Разъединено');
        }
      }
    });
    return n;
  }

  static int _seq = 0;
  static String newId() => '${DateTime.now().microsecondsSinceEpoch}${(_seq++ % 1000).toString().padLeft(3, '0')}';
}

/// Пользовательский слой карты (XYZ-тайлы или WMS).
class CustomLayer {
  String name;
  bool wms;
  String url;
  String layers;

  CustomLayer({required this.name, required this.wms, required this.url, this.layers = ''});

  Map<String, dynamic> toJson() => {'name': name, 'wms': wms, 'url': url, 'layers': layers};

  factory CustomLayer.fromJson(Map<String, dynamic> j) => CustomLayer(
        name: j['name'] as String,
        wms: j['wms'] as bool,
        url: j['url'] as String,
        layers: (j['layers'] ?? '') as String,
      );
}

/// Техника Fort Monitor, выбранная для показа.
class FortVehicle {
  final String id;
  String name;
  int color;
  FortVehicle(this.id, this.name, this.color);
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'color': color};
  factory FortVehicle.fromJson(Map<String, dynamic> j) =>
      FortVehicle('${j['id']}', '${j['name']}', (j['color'] ?? 0xFFFF9800) as int);
}

const fortColors = <int>[0xFFFF9800, 0xFF00BCD4, 0xFFE91E63, 0xFF8BC34A, 0xFF9C27B0, 0xFFFFEB3B, 0xFF3F51B5, 0xFFF44336];

class AppSettings {
  int baseMap = 1; // 0 схема, 1 спутник, 2 гибрид, 3 рельеф
  CadastreSource cadastre = CadastreSource.none;
  double opacity = 0.85;
  int gov4cDistrict = 0;
  int gov4cEpsg = 0;
  String areaUnit = 'auto';
  String lengthUnit = 'auto';
  bool showEdgeLengths = true;
  bool showSavedOnMap = true;
  bool fieldsGrid = false; // список замеров плиткой
  bool tipPoint = false; // подсказка про каплю уже показана
  bool oneHand = false; // все кнопки карты внизу
  // синхронизация и фоновые задачи
  bool syncEnabled = false;
  String syncLast = '';
  String deviceName = '';
  bool bgWifiOnly = false; // тяжёлые фоновые задачи (облако) — только по Wi-Fi
  bool bgChargingOnly = false; // … и только на зарядке
  bool bgAlertsAnyNet = true; // опасная погода и пожары — по любой сети
  int fieldsSort = 0; // сортировка списка замеров
  bool smartMarker = false;
  int coordFormat = 0; // 0 градусы, 1 г°м′с″, 2 UTM
  double gpsMinAccuracy = 20;
  double gpsMinStep = 2;
  bool gpsAveraging = true;
  int gpsAvgSeconds = 10;
  List<CustomLayer> customLayers = [];
  int activeCustomLayer = -1;
  String currentSeason = defaultSeason();
  bool mapCurrentSeasonOnly = false;
  int themeMode = 0; // 0 системная, 1 светлая «Поле», 2 тёмная «Стекло», 3 «Солнце», 4 «Ночь», 5 авто по солнцу
  double textScale = 1.0; // размер шрифта
  double sunLat = 0, sunLon = 0; // где считать восход/закат (последнее место работы)
  bool largeUi = false;
  // интерфейс карты
  bool floatingCard = true;
  bool showAreaLabels = true;
  bool showLegend = false;
  bool haptics = true;
  bool miniMap = false;
  bool snapping = true;
  double snapPx = 18;
  // компас
  bool compassEnabled = true;
  double compassOffset = 0; // поправка/склонение, град.
  // GPS
  bool gpsBeep = true;
  bool autoPause = true;
  double gpsOffset = 0; // смещение трека, м
  int gpsOffsetSide = 1; // 1 вправо, -1 влево
  bool batterySaver = false;
  int gpsSource = 0; // 0 телефон, 1 Bluetooth, 2 TCP (Wi-Fi)
  String btAddress = '';
  String btName = '';
  String tcpHost = '192.168.4.1';
  int tcpPort = 2947;
  // агроуказатель и трекинг
  bool agroGuide = false;
  double implementWidth = 12;
  String trackerVehicle = 'Трактор 1';
  // кадастр
  bool cadastreSearch = true;
  bool cadastreCompare = true;
  // защита
  // калибровка
  bool gpsCalibOn = false;
  double gpsCalibE = 0; // поправка GPS на восток, м
  double gpsCalibN = 0; // поправка GPS на север, м
  Map<String, List<double>> layerOffsets = {}; // сдвиг слоёв карты: ключ слоя → [восток, север] м
  // Fort Monitor
  bool fortEnabled = false;
  // обновления с GitHub
  bool updateAuto = true;
  String updateRepo = '';
  int updateLastCheck = 0;
  String updateSkip = ''; // версия, которую пользователь решил пропустить
  String fortUrl = 'https://fort.mbk.company';
  String fortLogin = '';
  bool fortUtc = true;
  bool fortShowOnMap = true;
  bool fortShowZones = false;
  int fortRefreshSec = 60;
  int fortStopMinutes = 3;
  List<FortVehicle> fortVehicles = [];
  bool fortAlerts = false; // уведомления о технике
  bool fortAlertLeave = true; // выезд с поля / переезд
  int fortAlertStopMin = 20; // стоит дольше N минут (0 — не следить)
  // агро
  bool agroTab = true; // вкладка «Агро»
  bool agroJournal = true;
  bool agroNdvi = true;
  bool agroRotation = true;
  bool agroWeather = true;
  bool agroYield = true;
  bool agroCrop = true; // состояние посевов: фазы, влага, прогноз
  bool agroEcon = true; // экономика полей
  bool agroCalc = true; // калькулятор семян, удобрений, баковых смесей
  bool agroFires = true; // пожары NASA FIRMS
  bool cadWatchAuto = true; // автопроверка кадастра раз в сутки
  // внешние сервисы
  bool weatherAlerts = true; // опасная погода по полям
  bool fireAlerts = false; // пожары NASA FIRMS рядом с полями
  double fireRadiusKm = 10;
  int satSource = 0; // 0 — Planetary Computer (без ключа), 1 — Copernicus Data Space
  String cdseClientId = ''; // секрет — в защищённом хранилище
  String cloudUrl = 'https://webdav.yandex.ru';
  String cloudLogin = ''; // пароль — в защищённом хранилище
  String cloudFolder = 'ZamerPoley';
  int cloudAutoDays = 0; // 0 — выкл, 1 — ежедневно, 7 — еженедельно
  String cloudLast = ''; // время последней копии в облако
  String currency = '₽';
  int ndviCloudMax = 40; // макс. облачность снимка, %
  // интерфейс
  bool cabMode = false; // режим «кабина»: крупные кнопки и точки
  bool onboardingDone = false;
  bool lockEnabled = false;
  bool biometric = false;
  bool encryptData = false;

  /// Сигнал для перерисовки темы приложения.
  static final appearance = ValueNotifier<int>(0);

  Gov4cSettings get gov4c => Gov4cSettings(districtId: gov4cDistrict, epsg: gov4cEpsg);

  Map<String, dynamic> toJson() => {
        'baseMap': baseMap,
        'cadastre': cadastre.index,
        'opacity': opacity,
        'gov4cDistrict': gov4cDistrict,
        'gov4cEpsg': gov4cEpsg,
        'areaUnit': areaUnit,
        'lengthUnit': lengthUnit,
        'showEdgeLengths': showEdgeLengths,
        'showSavedOnMap': showSavedOnMap,
        'smartMarker': smartMarker,
        'coordFormat': coordFormat,
        'gpsMinAccuracy': gpsMinAccuracy,
        'gpsMinStep': gpsMinStep,
        'gpsAveraging': gpsAveraging,
        'gpsAvgSeconds': gpsAvgSeconds,
        'customLayers': customLayers.map((e) => e.toJson()).toList(),
        'activeCustomLayer': activeCustomLayer,
        'currentSeason': currentSeason,
        'mapCurrentSeasonOnly': mapCurrentSeasonOnly,
        'themeMode': themeMode,
        'fieldsGrid': fieldsGrid,
        'tipPoint': tipPoint,
        'oneHand': oneHand,
        'syncEnabled': syncEnabled,
        'syncLast': syncLast,
        'deviceName': deviceName,
        'bgWifiOnly': bgWifiOnly,
        'bgChargingOnly': bgChargingOnly,
        'bgAlertsAnyNet': bgAlertsAnyNet,
        'fieldsSort': fieldsSort,
        'textScale': textScale,
        'sunLat': sunLat,
        'sunLon': sunLon,
        'largeUi': largeUi,
        'floatingCard': floatingCard,
        'showAreaLabels': showAreaLabels,
        'showLegend': showLegend,
        'haptics': haptics,
        'miniMap': miniMap,
        'snapping': snapping,
        'snapPx': snapPx,
        'compassEnabled': compassEnabled,
        'compassOffset': compassOffset,
        'gpsBeep': gpsBeep,
        'autoPause': autoPause,
        'gpsOffset': gpsOffset,
        'gpsOffsetSide': gpsOffsetSide,
        'batterySaver': batterySaver,
        'gpsSource': gpsSource,
        'btAddress': btAddress,
        'btName': btName,
        'tcpHost': tcpHost,
        'tcpPort': tcpPort,
        'agroGuide': agroGuide,
        'implementWidth': implementWidth,
        'trackerVehicle': trackerVehicle,
        'cadastreSearch': cadastreSearch,
        'cadastreCompare': cadastreCompare,
        'gpsCalibOn': gpsCalibOn,
        'gpsCalibE': gpsCalibE,
        'gpsCalibN': gpsCalibN,
        'layerOffsets': layerOffsets,
        'fortEnabled': fortEnabled,
        'fortUrl': fortUrl,
        'fortLogin': fortLogin,
        'fortUtc': fortUtc,
        'fortShowOnMap': fortShowOnMap,
        'fortShowZones': fortShowZones,
        'updateAuto': updateAuto,
        'updateRepo': updateRepo,
        'updateLastCheck': updateLastCheck,
        'updateSkip': updateSkip,
        'fortRefreshSec': fortRefreshSec,
        'fortStopMinutes': fortStopMinutes,
        'fortVehicles': fortVehicles.map((e) => e.toJson()).toList(),
        'fortAlerts': fortAlerts,
        'fortAlertLeave': fortAlertLeave,
        'fortAlertStopMin': fortAlertStopMin,
        'agroTab': agroTab,
        'agroJournal': agroJournal,
        'agroNdvi': agroNdvi,
        'agroRotation': agroRotation,
        'agroWeather': agroWeather,
        'agroYield': agroYield,
        'agroCrop': agroCrop,
        'agroEcon': agroEcon,
        'agroCalc': agroCalc,
        'agroFires': agroFires,
        'cadWatchAuto': cadWatchAuto,
        'weatherAlerts': weatherAlerts,
        'fireAlerts': fireAlerts,
        'fireRadiusKm': fireRadiusKm,
        'satSource': satSource,
        'cdseClientId': cdseClientId,
        'cloudUrl': cloudUrl,
        'cloudLogin': cloudLogin,
        'cloudFolder': cloudFolder,
        'cloudAutoDays': cloudAutoDays,
        'cloudLast': cloudLast,
        'currency': currency,
        'ndviCloudMax': ndviCloudMax,
        'cabMode': cabMode,
        'onboardingDone': onboardingDone,
        'lockEnabled': lockEnabled,
        'biometric': biometric,
        'encryptData': encryptData,
      };

  void applyJson(Map<String, dynamic> j) {
    T v<T>(String k, T d) {
      final x = j[k];
      if (x is T) return x;
      if (T == double && x is num) return x.toDouble() as T;
      return d;
    }

    baseMap = v('baseMap', baseMap);
    cadastre = CadastreSource.values[
        v<int>('cadastre', cadastre.index).clamp(0, CadastreSource.values.length - 1)];
    opacity = v('opacity', opacity);
    gov4cDistrict = v('gov4cDistrict', gov4cDistrict);
    gov4cEpsg = v('gov4cEpsg', gov4cEpsg);
    areaUnit = v('areaUnit', areaUnit);
    lengthUnit = v('lengthUnit', lengthUnit);
    showEdgeLengths = v('showEdgeLengths', showEdgeLengths);
    showSavedOnMap = v('showSavedOnMap', showSavedOnMap);
    smartMarker = v('smartMarker', smartMarker);
    coordFormat = v('coordFormat', coordFormat);
    gpsMinAccuracy = v('gpsMinAccuracy', gpsMinAccuracy);
    gpsMinStep = v('gpsMinStep', gpsMinStep);
    gpsAveraging = v('gpsAveraging', gpsAveraging);
    gpsAvgSeconds = v('gpsAvgSeconds', gpsAvgSeconds);
    final cl = j['customLayers'];
    if (cl is List) {
      customLayers = cl.whereType<Map>().map((e) => CustomLayer.fromJson(e.cast<String, dynamic>())).toList();
    }
    activeCustomLayer = v('activeCustomLayer', activeCustomLayer);
    if (activeCustomLayer >= customLayers.length) activeCustomLayer = -1;
    currentSeason = v('currentSeason', currentSeason);
    mapCurrentSeasonOnly = v('mapCurrentSeasonOnly', mapCurrentSeasonOnly);
    themeMode = v('themeMode', themeMode);
    fieldsGrid = v('fieldsGrid', fieldsGrid);
    tipPoint = v('tipPoint', tipPoint);
    oneHand = v('oneHand', oneHand);
    syncEnabled = v('syncEnabled', syncEnabled);
    syncLast = v('syncLast', syncLast);
    deviceName = v('deviceName', deviceName);
    bgWifiOnly = v('bgWifiOnly', bgWifiOnly);
    bgChargingOnly = v('bgChargingOnly', bgChargingOnly);
    bgAlertsAnyNet = v('bgAlertsAnyNet', bgAlertsAnyNet);
    fieldsSort = v('fieldsSort', fieldsSort);
    textScale = (v<num>('textScale', textScale)).toDouble();
    sunLat = (v<num>('sunLat', sunLat)).toDouble();
    sunLon = (v<num>('sunLon', sunLon)).toDouble();
    largeUi = v('largeUi', largeUi);
    floatingCard = v('floatingCard', floatingCard);
    showAreaLabels = v('showAreaLabels', showAreaLabels);
    showLegend = v('showLegend', showLegend);
    haptics = v('haptics', haptics);
    miniMap = v('miniMap', miniMap);
    snapping = v('snapping', snapping);
    snapPx = v('snapPx', snapPx);
    compassEnabled = v('compassEnabled', compassEnabled);
    compassOffset = v('compassOffset', compassOffset);
    gpsBeep = v('gpsBeep', gpsBeep);
    autoPause = v('autoPause', autoPause);
    gpsOffset = v('gpsOffset', gpsOffset);
    gpsOffsetSide = v('gpsOffsetSide', gpsOffsetSide);
    batterySaver = v('batterySaver', batterySaver);
    gpsSource = v('gpsSource', gpsSource);
    btAddress = v('btAddress', btAddress);
    btName = v('btName', btName);
    tcpHost = v('tcpHost', tcpHost);
    tcpPort = v('tcpPort', tcpPort);
    agroGuide = v('agroGuide', agroGuide);
    implementWidth = v('implementWidth', implementWidth);
    trackerVehicle = v('trackerVehicle', trackerVehicle);
    cadastreSearch = v('cadastreSearch', cadastreSearch);
    cadastreCompare = v('cadastreCompare', cadastreCompare);
    gpsCalibOn = v('gpsCalibOn', gpsCalibOn);
    gpsCalibE = v('gpsCalibE', gpsCalibE);
    gpsCalibN = v('gpsCalibN', gpsCalibN);
    final lo = j['layerOffsets'];
    if (lo is Map) {
      layerOffsets = {
        for (final e in lo.entries)
          if (e.value is List && (e.value as List).length == 2)
            '${e.key}': [((e.value as List)[0] as num).toDouble(), ((e.value as List)[1] as num).toDouble()]
      };
    }
    fortEnabled = v('fortEnabled', fortEnabled);
    fortUrl = v('fortUrl', fortUrl);
    fortLogin = v('fortLogin', fortLogin);
    fortUtc = v('fortUtc', fortUtc);
    fortShowOnMap = v('fortShowOnMap', fortShowOnMap);
    fortShowZones = v('fortShowZones', fortShowZones);
    updateAuto = v('updateAuto', updateAuto);
    updateRepo = v('updateRepo', updateRepo);
    updateLastCheck = v('updateLastCheck', updateLastCheck);
    updateSkip = v('updateSkip', updateSkip);
    fortRefreshSec = v('fortRefreshSec', fortRefreshSec);
    fortStopMinutes = v('fortStopMinutes', fortStopMinutes);
    final fv = j['fortVehicles'];
    if (fv is List) {
      fortVehicles = fv.whereType<Map>().map((e) => FortVehicle.fromJson(e.cast<String, dynamic>())).toList();
    }
    fortAlerts = v('fortAlerts', fortAlerts);
    fortAlertLeave = v('fortAlertLeave', fortAlertLeave);
    fortAlertStopMin = v('fortAlertStopMin', fortAlertStopMin);
    agroTab = v('agroTab', agroTab);
    agroJournal = v('agroJournal', agroJournal);
    agroNdvi = v('agroNdvi', agroNdvi);
    agroRotation = v('agroRotation', agroRotation);
    agroWeather = v('agroWeather', agroWeather);
    agroYield = v('agroYield', agroYield);
    agroCrop = v('agroCrop', agroCrop);
    agroEcon = v('agroEcon', agroEcon);
    agroCalc = v('agroCalc', agroCalc);
    agroFires = v('agroFires', agroFires);
    cadWatchAuto = v('cadWatchAuto', cadWatchAuto);
    weatherAlerts = v('weatherAlerts', weatherAlerts);
    fireAlerts = v('fireAlerts', fireAlerts);
    fireRadiusKm = ((j['fireRadiusKm'] ?? fireRadiusKm) as num).toDouble();
    satSource = v('satSource', satSource);
    cdseClientId = v('cdseClientId', cdseClientId);
    cloudUrl = v('cloudUrl', cloudUrl);
    cloudLogin = v('cloudLogin', cloudLogin);
    cloudFolder = v('cloudFolder', cloudFolder);
    cloudAutoDays = v('cloudAutoDays', cloudAutoDays);
    cloudLast = v('cloudLast', cloudLast);
    currency = v('currency', currency);
    ndviCloudMax = v('ndviCloudMax', ndviCloudMax);
    cabMode = v('cabMode', cabMode);
    onboardingDone = v('onboardingDone', onboardingDone);
    lockEnabled = v('lockEnabled', lockEnabled);
    biometric = v('biometric', biometric);
    encryptData = v('encryptData', encryptData);
    FieldStore.encrypt = encryptData;
  }

  static Future<AppSettings> load() async {
    final p = await SharedPreferences.getInstance();
    final s = AppSettings();
    final raw = p.getString('settings_v2');
    if (raw != null) {
      try {
        s.applyJson(jsonDecode(raw) as Map<String, dynamic>);
      } catch (_) {}
    } else {
      // перенос из первой версии
      s.gov4cDistrict = p.getInt('gov4cDistrict') ?? 0;
      s.gov4cEpsg = p.getInt('gov4cEpsg') ?? 0;
      s.baseMap = p.getInt('baseMap') ?? 1;
    }
    return s;
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('settings_v2', jsonEncode(toJson()));
    appearance.value++;
  }
}
