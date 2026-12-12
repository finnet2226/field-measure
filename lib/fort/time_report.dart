import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../data/storage.dart';
import '../geo/poly.dart';
import 'fort_client.dart';

/// Учёт времени техники за день: работа на полях, переезды, простои.
class DayTime {
  final DateTime day;
  DateTime? start, end; // первое и последнее движение
  Duration work = Duration.zero; // движение по полю
  Duration stopField = Duration.zero; // стоянка на поле
  Duration transfer = Duration.zero; // движение вне полей
  Duration idle = Duration.zero; // стоянка вне полей
  Duration noData = Duration.zero; // разрывы связи
  double distanceM = 0;
  final Map<String, Duration> byField = {}; // поле → время работы
  DayTime(this.day);

  Duration get shift => (start == null || end == null) ? Duration.zero : end!.difference(start!);
  Duration get active => work + transfer;
}

const _dist = Distance();

class _FieldBox {
  final FieldRecord f;
  final double w, s, e, n;
  _FieldBox(this.f, this.w, this.s, this.e, this.n);
  bool contains(LatLng p) =>
      p.longitude >= w && p.longitude <= e && p.latitude >= s && p.latitude <= n &&
      f.allParts.any((x) => pointInField(p, x.outer, x.holes));
}

/// Разбор трека за день. [movingKmh] — скорость, выше которой техника считается в движении.
DayTime computeDayTime(DateTime day, List<FortPoint> pts, List<FieldRecord> fields, {double movingKmh = 2}) {
  final r = DayTime(day);
  if (pts.length < 2) return r;
  final boxes = <_FieldBox>[];
  for (final f in fields) {
    final all = f.allParts.expand((x) => x.outer).toList();
    if (all.isEmpty) continue;
    boxes.add(_FieldBox(
      f,
      all.map((p) => p.longitude).reduce(math.min),
      all.map((p) => p.latitude).reduce(math.min),
      all.map((p) => p.longitude).reduce(math.max),
      all.map((p) => p.latitude).reduce(math.max),
    ));
  }
  _FieldBox? last;
  _FieldBox? fieldAt(LatLng p) {
    if (last != null && last!.contains(p)) return last;
    for (final b in boxes) {
      if (b.contains(p)) return last = b;
    }
    return null;
  }

  for (var i = 0; i + 1 < pts.length; i++) {
    final a = pts[i], b = pts[i + 1];
    final dt = b.time.difference(a.time);
    if (dt.isNegative || dt == Duration.zero) continue;
    final d = _dist(a.p, b.p);
    final speed = a.speed ?? (d / dt.inSeconds * 3.6);
    final moving = speed > movingKmh || d / math.max(1, dt.inSeconds) * 3.6 > movingKmh * 2;
    if (dt.inMinutes > 15 && d > 300) {
      r.noData += dt;
      continue;
    }
    r.distanceM += d;
    final fb = fieldAt(a.p);
    if (moving) {
      r.start ??= a.time;
      r.end = b.time;
      if (fb != null) {
        r.work += dt;
        r.byField[fb.f.name] = (r.byField[fb.f.name] ?? Duration.zero) + dt;
      } else {
        r.transfer += dt;
      }
    } else {
      if (fb != null) {
        r.stopField += dt;
      } else {
        r.idle += dt;
      }
    }
  }
  return r;
}

String fmtDur(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60;
  return h == 0 ? '$m мин' : '$h ч ${m.toString().padLeft(2, '0')} мин';
}

double hours(Duration d) => d.inMinutes / 60;
