import 'package:latlong2/latlong.dart';

import '../agro/agro_store.dart';
import '../data/storage.dart';
import '../geo/measure.dart';
import '../gps/position.dart';
import 'cadastre.dart';

/// Мониторинг кадастра: снимок участка под полем и сравнение при следующих проверках.

String _sig(List<LatLng>? o) {
  if (o == null || o.isEmpty) return '';
  var h = 0;
  for (final p in o) {
    h = (h * 31 + (p.latitude * 1e5).round() * 7 + (p.longitude * 1e5).round()) & 0x3fffffff;
  }
  return '${o.length}:$h';
}

Map<String, dynamic> snapshotOf(ParcelInfo p, LatLng at, AppSettings s) => {
      'src': s.cadastre.index,
      'district': s.gov4cDistrict,
      'epsg': s.gov4cEpsg,
      'lat': at.latitude,
      'lon': at.longitude,
      'source': p.source,
      'cad': p.cadNumber ?? '',
      'area': p.outline == null ? 0.0 : Measure.area(p.outline!),
      'sig': _sig(p.outline),
      'fields': {for (final e in p.fields) e.key: e.value},
      'checked': DateTime.now().toIso8601String(),
    };

/// Поля, которые меняются сами по себе и не говорят об изменении участка.
bool _volatile(String k) {
  final l = k.toLowerCase();
  return l.contains('дата') || l.contains('date') || l.contains('обновл') || l.contains('update') || l.contains('id');
}

/// Человекочитаемые отличия нового снимка от старого.
List<String> diffSnapshots(Map<String, dynamic> old, Map<String, dynamic>? cur) {
  if (cur == null) return ['Участок больше не находится в кадастре по этой точке'];
  final out = <String>[];
  final oc = '${old['cad'] ?? ''}', nc = '${cur['cad'] ?? ''}';
  if (oc.isNotEmpty && nc.isNotEmpty && oc != nc) out.add('Кадастровый номер: $oc → $nc');
  final oa = ((old['area'] ?? 0) as num).toDouble(), na = ((cur['area'] ?? 0) as num).toDouble();
  if (oa > 0 && na > 0 && ((na - oa).abs() > 50 && (na - oa).abs() / oa > 0.005)) {
    out.add('Площадь по контуру: ${(oa / 10000).toStringAsFixed(3)} → ${(na / 10000).toStringAsFixed(3)} га');
  } else if ('${old['sig']}' != '${cur['sig']}' && '${old['sig']}'.isNotEmpty && '${cur['sig']}'.isNotEmpty) {
    out.add('Изменились границы участка (площадь почти та же)');
  }
  final of = (old['fields'] as Map?)?.cast<String, dynamic>() ?? {};
  final nf = (cur['fields'] as Map?)?.cast<String, dynamic>() ?? {};
  for (final k in {...of.keys, ...nf.keys}) {
    if (_volatile(k)) continue;
    final a = '${of[k] ?? '—'}', b = '${nf[k] ?? '—'}';
    if (a != b) out.add('$k: $a → $b');
    if (out.length >= 10) break;
  }
  return out;
}

Future<Map<String, dynamic>?> _fetch(Map<String, dynamic> snap) async {
  final src = CadastreSource.values[((snap['src'] ?? 0) as num).toInt().clamp(0, CadastreSource.values.length - 1)];
  if (src == CadastreSource.none) return null;
  final at = LatLng((snap['lat'] as num).toDouble(), (snap['lon'] as num).toDouble());
  final g = Gov4cSettings(districtId: ((snap['district'] ?? 0) as num).toInt(), epsg: ((snap['epsg'] ?? 0) as num).toInt());
  final p = await fetchParcelInfo(src, g, at, 17);
  if (p == null) return null;
  return {
    ...snap,
    'source': p.source,
    'cad': p.cadNumber ?? '',
    'area': p.outline == null ? 0.0 : Measure.area(p.outline!),
    'sig': _sig(p.outline),
    'fields': {for (final e in p.fields) e.key: e.value},
    'checked': DateTime.now().toIso8601String(),
  };
}

/// Поставить поле на контроль: запомнить участок под центром поля.
Future<String?> watchField(FieldRecord f, AppSettings s) async {
  if (s.cadastre == CadastreSource.none) return 'Выберите кадастр в слоях карты (НСПД или ЕГКН)';
  final c = f.center;
  final p = await fetchParcelInfo(s.cadastre, s.gov4c, c, 17);
  if (p == null) return 'Под центром поля «${f.name}» участок не найден';
  final d = await AgroStore.load();
  d.cadWatch[f.id] = {...snapshotOf(p, c, s), 'name': f.name};
  await AgroStore.save(d);
  return null;
}

/// Проверить все поля на контроле. Возвращает число полей с изменениями.
Future<int> checkAllWatched({bool notify = true, void Function(int, int)? onProgress}) async {
  final d = await AgroStore.load();
  var changed = 0, i = 0;
  final ids = d.cadWatch.keys.toList();
  for (final id in ids) {
    final old = d.cadWatch[id]!;
    onProgress?.call(i++, ids.length);
    Map<String, dynamic>? cur;
    try {
      cur = await _fetch(old);
    } catch (_) {
      continue; // нет связи — проверим в другой раз
    }
    final diff = diffSnapshots(old, cur);
    if (diff.isNotEmpty) {
      changed++;
      d.cadEvents.insert(0, {
        'fieldId': id,
        'name': old['name'] ?? '',
        'cad': old['cad'] ?? '',
        'at': DateTime.now().toIso8601String(),
        'changes': diff,
      });
      if (notify) {
        NativeBridge.notify('Кадастр: ${old['name'] ?? 'поле'}', diff.join('\n'), id: id.hashCode & 0x7fffffff);
      }
      if (cur != null) d.cadWatch[id] = {...cur, 'name': old['name']};
    } else {
      old['checked'] = DateTime.now().toIso8601String();
    }
  }
  if (d.cadEvents.length > 200) d.cadEvents = d.cadEvents.sublist(0, 200);
  await AgroStore.save(d);
  return changed;
}

/// Автопроверка не чаще раза в сутки (вызывается при запуске приложения).
Future<void> autoCheckCadastre(AppSettings s) async {
  if (!s.cadWatchAuto) return;
  final d = await AgroStore.load();
  if (d.cadWatch.isEmpty) return;
  final last = d.cadWatch.values
      .map((m) => DateTime.tryParse('${m['checked']}') ?? DateTime(2000))
      .reduce((a, b) => a.isBefore(b) ? a : b);
  if (DateTime.now().difference(last).inHours < 24) return;
  await checkAllWatched();
}
