import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

/// Связь с Fort Monitor (/api/integration/v1). Только чтение: техника, положение, треки, стоянки, геозоны.
/// Разбор ответов сделан «с запасом», как в «Автовесах»: имена полей на разных серверах отличаются.

class FortError implements Exception {
  final String message;
  final bool auth;
  FortError(this.message, {this.auth = false});
  @override
  String toString() => message;
}

class FortObject {
  final String id;
  final String name;
  FortObject(this.id, this.name);
}

class FortZone {
  final String id;
  final String name;
  final List<LatLng> points;
  final double radius;
  FortZone(this.id, this.name, this.points, this.radius);
}

class FortPoint {
  final DateTime time;
  final LatLng p;
  final double? speed;
  FortPoint(this.time, this.p, this.speed);
}

class FortStop {
  final DateTime from, to;
  final LatLng p;
  FortStop(this.from, this.to, this.p);
  Duration get duration => to.difference(from);
}

class FortState {
  final LatLng? p;
  final DateTime? time;
  final double? speed;
  final String ignition;
  FortState(this.p, this.time, this.speed, this.ignition);
}

// ---------------- разбор ----------------

dynamic _pick(Map m, List<String> names) {
  final lower = {for (final e in m.entries) e.key.toString().toLowerCase(): e.value};
  for (final n in names) {
    final v = lower[n];
    if (v != null && v != '') return v;
  }
  return null;
}

double? _real(dynamic v) => v == null ? null : double.tryParse(v.toString().replaceAll(',', '.'));

LatLng? _position(Map m) {
  final lat = _real(_pick(m, ['lat', 'latitude'])), lon = _real(_pick(m, ['lon', 'lng', 'longitude']));
  if (lat == null || lon == null || (lat == 0 && lon == 0) || lat.abs() > 90 || lon.abs() > 180) return null;
  return LatLng(lat, lon);
}

List<Map> _rows(dynamic data, List<String> names) {
  if (data is List) return data.whereType<Map>().toList();
  if (data is Map) {
    for (final n in [...names, 'data', 'items', 'children', 'result', 'value']) {
      final f = _pick(data, [n]);
      if (f is List || f is Map) {
        final inner = _rows(f, names);
        if (inner.isNotEmpty) return inner;
      }
    }
  }
  return [];
}

Iterable<Map> _walk(dynamic data) sync* {
  if (data is List) {
    for (final x in data) {
      yield* _walk(x);
    }
  } else if (data is Map) {
    yield data;
    for (final v in data.values) {
      if (v is List || v is Map) yield* _walk(v);
    }
  }
}

bool _truth(dynamic v) => ['true', '1'].contains(v.toString().toLowerCase());

List<FortObject> parseObjects(dynamic data) {
  final found = <String, FortObject>{};
  for (final n in _walk(data)) {
    final name = _pick(n, ['name', 'objectname']);
    final id = _pick(n, ['real_id', 'oid', 'objectid', 'object_id', 'id']);
    if (name == null || id == null || _truth(_pick(n, ['isgroup']) ?? '') || _pick(n, ['children']) != null) continue;
    if (_pick(n, ['num']) != null) continue;
    final leaf = _pick(n, ['leaf']);
    if (leaf == null || _truth(leaf) || _pick(n, ['imei']) != null) {
      found['$id'] = FortObject('$id', '$name');
    }
  }
  return found.values.toList()..sort((a, b) => a.name.compareTo(b.name));
}

List<FortZone> parseZones(dynamic data) {
  final found = <String, FortZone>{};
  for (final n in _walk(data)) {
    final name = _pick(n, ['name']), pts = _pick(n, ['points', 'coords', 'vertices']);
    final id = _pick(n, ['real_id', 'zoneid', 'geozoneid', 'id']);
    if (name == null || id == null || pts is! List) continue;
    final ordered = pts.whereType<Map>().toList()
      ..sort((a, b) => (_real(_pick(a, ['num'])) ?? 0).compareTo(_real(_pick(b, ['num'])) ?? 0));
    final shape = ordered.map(_position).whereType<LatLng>().toList();
    final radius = _real(_pick(n, ['geo_radius', 'radius'])) ?? 0;
    if (shape.length >= 3 || (shape.isNotEmpty && radius > 0)) {
      found['$id'] = FortZone('$id', '$name', shape, radius);
    }
  }
  return found.values.toList()..sort((a, b) => a.name.compareTo(b.name));
}

/// Время сервера → местное время телефона.
DateTime? fromServer(dynamic v, bool utc) {
  if (v == null) return null;
  final text = v.toString().trim().replaceAll('T', ' ');
  final m = RegExp(r'^(\d{4}-\d\d-\d\d \d\d:\d\d(?::\d\d)?)(?:\.\d+)?\s*(Z|[+-]\d\d:?\d\d)?').firstMatch(text);
  DateTime? t;
  if (m != null) {
    final base = m.group(1)!;
    final z = m.group(2);
    if (z != null) {
      final off = z == 'Z' ? '+00:00' : '${z.substring(0, 3)}:${z.substring(z.length - 2)}';
      return DateTime.parse('${base.replaceAll(' ', 'T')}$off').toLocal();
    }
    t = DateTime.parse(base.replaceAll(' ', 'T'));
  } else {
    final m2 = RegExp(r'^(\d\d)\.(\d\d)\.(\d{4}) (\d\d):(\d\d)(?::(\d\d))?').firstMatch(text);
    if (m2 == null) return null;
    t = DateTime(int.parse(m2.group(3)!), int.parse(m2.group(2)!), int.parse(m2.group(1)!), int.parse(m2.group(4)!),
        int.parse(m2.group(5)!), int.parse(m2.group(6) ?? '0'));
  }
  return utc ? DateTime.utc(t.year, t.month, t.day, t.hour, t.minute, t.second).toLocal() : t;
}

String toServer(DateTime t, bool utc) {
  final x = utc ? t.toUtc() : t;
  String two(int v) => v.toString().padLeft(2, '0');
  return '${x.year}-${two(x.month)}-${two(x.day)} ${two(x.hour)}:${two(x.minute)}:${two(x.second)}';
}

double? _seconds(dynamic v) {
  if (v is num) return v.toDouble();
  final t = (v ?? '').toString().trim();
  final m = RegExp(r'^(?:(\d+)[. ]+(?:дн?\.? *)?)?(\d+):(\d\d)(?::(\d\d))?(?:\.\d+)?$').firstMatch(t);
  if (m != null) {
    int g(int i) => int.tryParse(m.group(i) ?? '0') ?? 0;
    return (g(1) * 86400 + g(2) * 3600 + g(3) * 60 + g(4)).toDouble();
  }
  return _real(t);
}

List<FortPoint> parseTrack(dynamic data, bool utc) {
  final out = <FortPoint>[];
  for (final it in _rows(data, ['coords', 'track', 'points'])) {
    final p = _position(it), t = fromServer(_pick(it, ['tm', 'dt', 'time', 'date']), utc);
    if (p != null && t != null) out.add(FortPoint(t, p, _real(_pick(it, ['speed', 'v']))));
  }
  out.sort((a, b) => a.time.compareTo(b.time));
  return out;
}

List<FortStop> parseStops(dynamic data, bool utc) {
  final out = <FortStop>[];
  for (final it in _rows(data, ['stops'])) {
    final p = _position(it);
    final start = fromServer(_pick(it, ['stop_time', 'dt', 'from', 'start', 'begin', 'datefrom', 'starttime', 'tm']), utc);
    if (p == null || start == null) continue;
    var end = fromServer(_pick(it, ['end', 'to', 'dateto', 'endtime', 'move_time']), utc);
    if (end == null) {
      final len = _seconds(_pick(it, ['duration', 'time', 'length']));
      if (len == null) continue;
      end = start.add(Duration(seconds: len.round()));
    }
    out.add(FortStop(start, end, p));
  }
  out.sort((a, b) => a.from.compareTo(b.from));
  return out;
}

/// Запасной способ: стоянка — точки в пределах 80 м дольше [minimum].
List<FortStop> stopsFromTrack(List<FortPoint> pts, Duration minimum) {
  const d = Distance();
  final out = <FortStop>[];
  var first = 0;
  for (var i = 1; i <= pts.length; i++) {
    if (i < pts.length && d(pts[first].p, pts[i].p) <= 80) continue;
    if (pts.isNotEmpty) {
      final last = pts[i - 1];
      if (last.time.difference(pts[first].time) >= minimum) out.add(FortStop(pts[first].time, last.time, pts[first].p));
    }
    first = i;
  }
  return out;
}

// ---------------- соединение ----------------

/// Адрес сервера из скопированной ссылки (например …/login/index.html).
String fortServer(String url) {
  var t = url.trim();
  if (t.isEmpty) throw FortError('Укажите адрес сервера, например https://fort.mbk.company');
  if (!t.contains('://')) t = 'https://$t';
  final u = Uri.parse(t);
  if (!(u.scheme == 'http' || u.scheme == 'https') || u.host.isEmpty) {
    throw FortError('Укажите адрес сервера, например https://fort.mbk.company');
  }
  return '${u.scheme}://${u.host}${u.hasPort ? ':${u.port}' : ''}';
}

class FortClient {
  final String url, login, password;
  final bool utc;
  final http.Client _http = http.Client();
  String _session = '';
  final Map<String, String> _cookies = {};
  bool _open = false;
  final List<String>? log;

  FortClient({required String url, required this.login, required this.password, this.utc = true, this.log})
      : url = fortServer(url);

  static const _api = '/api/integration/v1/';

  Future<(int, dynamic, Map<String, String>)> _req(String method,
      {Map<String, String>? params, Object? body, String? kind}) async {
    final uri = Uri.parse('$url$_api$method').replace(queryParameters: params);
    final h = <String, String>{'Accept': 'application/json'};
    if (kind != null) h['Content-Type'] = kind;
    if (_session.isNotEmpty) h['SessionId'] = _session;
    if (_cookies.isNotEmpty) h['Cookie'] = _cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
    http.Response r;
    try {
      r = body == null
          ? await _http.get(uri, headers: h).timeout(const Duration(seconds: 20))
          : await _http.post(uri, headers: h, body: body).timeout(const Duration(seconds: 20));
    } catch (e) {
      throw FortError('Нет связи с сервером: $e');
    }
    final sc = r.headers['set-cookie'];
    if (sc != null) {
      for (final part in sc.split(RegExp(r',(?=[^;]+?=)'))) {
        final kv = part.split(';').first.trim();
        final i = kv.indexOf('=');
        if (i > 0) _cookies[kv.substring(0, i)] = kv.substring(i + 1);
      }
    }
    final text = utf8.decode(r.bodyBytes, allowMalformed: true).replaceFirst('\uFEFF', '');
    log?.add('${body == null ? 'GET' : 'POST'} $method → HTTP ${r.statusCode}, ${r.bodyBytes.length} байт'
        '${method == 'connect' ? '' : '\n${text.length > 1500 ? text.substring(0, 1500) : text}'}');
    dynamic parsed;
    try {
      parsed = jsonDecode(text);
    } catch (_) {
      parsed = text.trim();
    }
    final headers = {for (final e in r.headers.entries) e.key.toLowerCase(): e.value};
    return (r.statusCode, parsed, headers);
  }

  Future<void> connect() async {
    if (login.isEmpty || password.isEmpty) throw FortError('Не указаны логин и пароль Fort Monitor', auth: true);
    _session = '';
    _cookies.clear();
    final fields = {
      'login': login,
      'password': password,
      'lang': 'ru-ru',
      'timezone': '${DateTime.now().timeZoneOffset.inHours}',
    };
    final attempts = <Future<(int, dynamic, Map<String, String>)> Function()>[
      () => _req('connect', body: jsonEncode(fields), kind: 'application/json'),
      () => _req('connect', body: fields, kind: 'application/x-www-form-urlencoded'),
      () => _req('connect', params: fields),
    ];
    var status = 0;
    for (final a in attempts) {
      final (st, ans, headers) = await a();
      status = st;
      if ([400, 404, 405, 415].contains(st)) continue;
      final word = ans is Map ? ans['result'] : ans;
      final session = headers['sessionid'] ?? '';
      if (st == 200 && (word.toString().replaceAll('"', '').trim().toLowerCase() == 'ok' || (session.isNotEmpty && word is! String))) {
        _session = session;
        _open = true;
        return;
      }
      final why = '${word ?? ans}';
      throw FortError(
          st == 200 ? 'Сервер не принял вход: ${why.length > 200 ? why.substring(0, 200) : why}' : 'Сервер не принял вход: HTTP $st',
          auth: true);
    }
    throw FortError('Сервер не принял запрос входа (HTTP $status)');
  }

  Future<dynamic> call(String method, [Map<String, String> params = const {}]) async {
    for (final again in [false, true]) {
      if (!_open) await connect();
      final (st, ans, _) = await _req(method, params: params);
      final word = ans is Map ? ans['result'] : ans;
      final expired = st == 401 || (word is String && word.toLowerCase().contains('noauth'));
      if (expired && !again) {
        _open = false;
        continue;
      }
      if (expired) throw FortError('Сессия не принимается сервером (NoAuth). Заведите отдельного пользователя.');
      if (st != 200) throw FortError('$method: сервер ответил HTTP $st');
      if (word is String && !['ok', ''].contains(word.toLowerCase()) && word.length < 300) {
        throw FortError('$method: $word');
      }
      if (ans is String) throw FortError('$method: непонятный ответ сервера');
      return ans;
    }
    throw FortError('$method: нет ответа');
  }

  Future<List<T>> _first<T>(List<(String, Map<String, String>)> attempts, List<T> Function(dynamic) parse) async {
    FortError? err;
    for (final (m, p) in attempts) {
      try {
        final r = parse(await call(m, p));
        if (r.isNotEmpty) return r;
      } on FortError catch (e) {
        if (e.auth) rethrow;
        err = e;
      }
    }
    if (err != null) throw err;
    return [];
  }

  Future<List<FortObject>> objects() =>
      _first([('gettree', {'all': 'true'}), ('getobjectslist', {})], parseObjects);

  Future<List<FortZone>> zones() =>
      _first([('getgeotree', {'all': 'true'}), ('getgeozones', {})], parseZones);

  Future<List<FortPoint>> track(String oid, DateTime from, DateTime to) async =>
      parseTrack(await call('track', {'oid': oid, 'from': toServer(from, utc), 'to': toServer(to, utc)}), utc);

  Future<List<FortStop>> stops(String oid, DateTime from, DateTime to, {Duration minimum = const Duration(minutes: 3)}) async {
    final span = {'oid': oid, 'from': toServer(from, utc), 'to': toServer(to, utc)};
    try {
      final data = await call('stops', {...span, 'time': '${minimum.inSeconds}'});
      final found = parseStops(data, utc);
      if (found.isNotEmpty || _rows(data, ['stops']).isEmpty) {
        return found.where((s) => s.duration >= minimum).toList();
      }
    } on FortError catch (e) {
      if (e.auth) rethrow;
    }
    return stopsFromTrack(await track(oid, from, to), minimum);
  }

  /// Где машина сейчас, скорость, зажигание.
  Future<FortState> state(String oid) async {
    final data = await call('fullobjinfo', {'oid': oid});
    LatLng? p;
    DateTime? t;
    double? speed;
    var ign = '';
    for (final n in _walk(data)) {
      p ??= _position(n);
      final label = '${_pick(n, ['name', 'key', 'title']) ?? ''}'.toLowerCase();
      final value = _pick(n, ['val', 'value']);
      if (value != null && label.contains('зажиг')) ign = '$value';
      if (value != null && label.contains('скорост')) {
        final m = RegExp(r'\d+(?:[.,]\d+)?').firstMatch('$value');
        if (m != null) speed = _real(m.group(0));
      }
      speed ??= _real(_pick(n, ['speed']));
      final tm = _pick(n, ['dt', 'tm']);
      if (t == null && tm != null) t = fromServer(tm, utc);
    }
    return FortState(p, t, speed, ign);
  }

  void close() => _http.close();
}
