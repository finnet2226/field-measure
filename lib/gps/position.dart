import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

import '../data/storage.dart';

/// Одно определение координат — из GPS телефона или внешнего приёмника.
class GpsFix {
  final double lat, lon;
  final double accuracy; // м
  final double altitude; // м
  final double speed; // м/с
  final double heading; // град., -1 если неизвестно
  final DateTime time;
  final int quality; // 0 нет, 1 GPS, 2 DGPS, 4 RTK fix, 5 RTK float
  final int sats;
  final String source;

  const GpsFix({
    required this.lat,
    required this.lon,
    required this.accuracy,
    this.altitude = 0,
    this.speed = 0,
    this.heading = -1,
    required this.time,
    this.quality = 1,
    this.sats = 0,
    this.source = 'телефон',
  });

  String get qualityName => switch (quality) {
        4 => 'RTK FIX',
        5 => 'RTK FLOAT',
        2 => 'DGPS',
        1 => 'GPS',
        _ => '—',
      };
}

/// Доступ к нативной части: Bluetooth-приёмник и звуковой сигнал.
class NativeBridge {
  static const _m = MethodChannel('fm/native');
  static const _nmea = EventChannel('fm/nmea');

  static Future<bool> btPermission() async {
    try {
      return await _m.invokeMethod<bool>('btPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<List<Map<String, String>>> btPaired() async {
    try {
      final l = await _m.invokeMethod<List<dynamic>>('btPaired') ?? [];
      return l.map((e) => (e as Map).map((k, v) => MapEntry('$k', '$v'))).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> btConnect(String address) => _m.invokeMethod('btConnect', {'address': address});
  static Future<void> btDisconnect() async {
    try {
      await _m.invokeMethod('btDisconnect');
    } catch (_) {}
  }

  static Stream<String> nmeaLines() => _nmea.receiveBroadcastStream().map((e) => '$e');

  /// Разрешение на уведомления (Android 13+).
  static Future<bool> notifyPermission() async {
    try {
      return await _m.invokeMethod<bool>('notifyPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Системное уведомление (канал «Техника»).
  static Future<void> notify(String title, String text, {int id = 0}) async {
    try {
      await _m.invokeMethod('notify', {'title': title, 'text': text, 'id': id});
    } catch (_) {}
  }

  /// Короткий звуковой сигнал (Android ToneGenerator; на других системах — системный звук).
  static Future<void> beep({int ms = 180}) async {
    try {
      await _m.invokeMethod('beep', {'ms': ms});
    } catch (_) {
      SystemSound.play(SystemSoundType.alert);
    }
  }
}

/// Разбор NMEA 0183 (GGA, RMC, GST).
class NmeaParser {
  double _speed = 0, _course = -1;
  double? _gstAcc;
  final String source;
  NmeaParser(this.source);

  static double? _coord(String v, String hemi) {
    if (v.isEmpty) return null;
    final dot = v.indexOf('.');
    final degLen = (dot < 0 ? v.length : dot) - 2;
    if (degLen < 1) return null;
    final deg = double.tryParse(v.substring(0, degLen));
    final min = double.tryParse(v.substring(degLen));
    if (deg == null || min == null) return null;
    final r = deg + min / 60;
    return (hemi == 'S' || hemi == 'W') ? -r : r;
  }

  /// Возвращает определение, если строка — GGA с решением.
  GpsFix? feed(String line) {
    final l = line.trim();
    if (!l.startsWith(r'$') || l.length < 7) return null;
    final star = l.indexOf('*');
    final body = star > 0 ? l.substring(1, star) : l.substring(1);
    final f = body.split(',');
    final type = f.first.length >= 5 ? f.first.substring(2) : f.first;
    switch (type) {
      case 'RMC':
        if (f.length > 8) {
          _speed = (double.tryParse(f[7]) ?? 0) * 0.514444;
          _course = double.tryParse(f[8]) ?? -1;
        }
        return null;
      case 'GST':
        if (f.length > 7) {
          final a = double.tryParse(f[6]), b = double.tryParse(f[7]);
          if (a != null && b != null) _gstAcc = math.sqrt(a * a + b * b);
        }
        return null;
      case 'GGA':
        if (f.length < 10) return null;
        final q = int.tryParse(f[6]) ?? 0;
        if (q == 0) return null;
        final lat = _coord(f[2], f[3]), lon = _coord(f[4], f[5]);
        if (lat == null || lon == null) return null;
        final hdop = double.tryParse(f[8]) ?? 2;
        final acc = _gstAcc ??
            switch (q) {
              4 => 0.03,
              5 => 0.4,
              2 => hdop * 1.2,
              _ => hdop * 2.5,
            };
        return GpsFix(
          lat: lat,
          lon: lon,
          accuracy: acc,
          altitude: double.tryParse(f[9]) ?? 0,
          speed: _speed,
          heading: _course,
          time: DateTime.now(),
          quality: q,
          sats: int.tryParse(f[7]) ?? 0,
          source: source,
        );
      default:
        return null;
    }
  }
}

/// Единый источник координат для всего приложения.
class PositionService {
  PositionService._();
  static final instance = PositionService._();

  late AppSettings settings;
  final _ctrl = StreamController<GpsFix>.broadcast();
  StreamSubscription<dynamic>? _sub;
  Socket? _socket;
  bool _background = false;
  int _users = 0;
  GpsFix? last;
  String? lastError;

  bool get external => settings.gpsSource != 0;

  String get sourceName => switch (settings.gpsSource) {
        1 => 'Bluetooth: ${settings.btName.isEmpty ? settings.btAddress : settings.btName}',
        2 => 'TCP ${settings.tcpHost}:${settings.tcpPort}',
        _ => 'GPS телефона',
      };

  /// Проверка разрешения на геолокацию телефона.
  Future<String?> ensurePermission() async {
    if (external) return null;
    if (!await Geolocator.isLocationServiceEnabled()) return 'Включите геолокацию (GPS) на телефоне';
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
    if (p == LocationPermission.denied || p == LocationPermission.deniedForever) {
      return 'Нет доступа к геолокации';
    }
    return null;
  }

  /// Поток координат. [background] — продолжать при выключенном экране (запись трека).
  Stream<GpsFix> stream({bool background = false}) {
    late StreamController<GpsFix> c;
    StreamSubscription<GpsFix>? inner;
    c = StreamController<GpsFix>(
      onListen: () {
        _users++;
        if (background && !_background) {
          _background = true;
          _restart();
        } else if (_sub == null) {
          _start();
        }
        inner = _ctrl.stream.listen(c.add, onError: c.addError);
      },
      onCancel: () async {
        await inner?.cancel();
        _users--;
        if (_users <= 0) {
          _users = 0;
          _background = false;
          await _stop();
        }
      },
    );
    return c.stream;
  }

  Future<void> _restart() async {
    await _stop();
    _start();
  }

  /// Калибровка: сдвиг координат на поправку (м на восток/север).
  GpsFix calibrate(GpsFix f) {
    if (!settings.gpsCalibOn || (settings.gpsCalibE == 0 && settings.gpsCalibN == 0)) return f;
    final dLat = settings.gpsCalibN / 111320.0;
    final dLon = settings.gpsCalibE / (111320.0 * math.cos(f.lat * math.pi / 180));
    return GpsFix(
      lat: f.lat + dLat,
      lon: f.lon + dLon,
      accuracy: f.accuracy,
      altitude: f.altitude,
      speed: f.speed,
      heading: f.heading,
      time: f.time,
      quality: f.quality,
      sats: f.sats,
      source: f.source,
    );
  }

  void _emit(GpsFix f) {
    final c = calibrate(f);
    last = c;
    _ctrl.add(c);
  }

  void _start() {
    lastError = null;
    switch (settings.gpsSource) {
      case 1:
        _startBt();
      case 2:
        _startTcp();
      default:
        _startInternal();
    }
  }

  void _startInternal() {
    final saver = settings.batterySaver;
    final LocationSettings ls = Platform.isAndroid
        ? AndroidSettings(
            accuracy: saver ? LocationAccuracy.high : LocationAccuracy.best,
            distanceFilter: saver ? 3 : 0,
            intervalDuration: Duration(milliseconds: saver ? 3000 : 1000),
            foregroundNotificationConfig: _background
                ? const ForegroundNotificationConfig(
                    notificationTitle: 'Замер полей',
                    notificationText: 'Идёт запись GPS',
                    enableWakeLock: true,
                  )
                : null,
          )
        : LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: saver ? 3 : 0);
    _sub = Geolocator.getPositionStream(locationSettings: ls).listen(
      (p) => _emit(GpsFix(
        lat: p.latitude,
        lon: p.longitude,
        accuracy: p.accuracy,
        altitude: p.altitude,
        speed: p.speed < 0 ? 0 : p.speed,
        heading: p.heading,
        time: p.timestamp,
        quality: 1,
        source: 'телефон',
      )),
      onError: (e) {
        lastError = '$e';
        _ctrl.addError(e);
      },
    );
  }

  void _startBt() {
    final parser = NmeaParser('Bluetooth');
    _sub = NativeBridge.nmeaLines().listen((line) {
      final f = parser.feed(line);
      if (f != null) _emit(f);
    }, onError: (e) {
      lastError = '$e';
      _ctrl.addError(e);
    });
    NativeBridge.btConnect(settings.btAddress).catchError((e) {
      lastError = 'Bluetooth: $e';
      _ctrl.addError(lastError!);
    });
  }

  void _startTcp() {
    final parser = NmeaParser('TCP');
    Socket.connect(settings.tcpHost, settings.tcpPort, timeout: const Duration(seconds: 8)).then((s) {
      _socket = s;
      _sub = s.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        final f = parser.feed(line);
        if (f != null) _emit(f);
      }, onError: (e) {
        lastError = '$e';
        _ctrl.addError(e);
      });
    }).catchError((e) {
      lastError = 'TCP: $e';
      _ctrl.addError(lastError!);
    });
  }

  Future<void> _stop() async {
    await _sub?.cancel();
    _sub = null;
    try {
      await _socket?.close();
    } catch (_) {}
    _socket = null;
    if (settings.gpsSource == 1) await NativeBridge.btDisconnect();
  }

  /// Перезапуск после смены источника в настройках.
  Future<void> reconfigure() async {
    if (_users > 0) await _restart();
  }

  /// Текущее положение (одно определение).
  Future<GpsFix?> current({Duration timeout = const Duration(seconds: 20)}) async {
    if (!external) {
      final err = await ensurePermission();
      if (err != null) throw Exception(err);
      final p = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.best),
      ).timeout(timeout);
      return calibrate(GpsFix(
        lat: p.latitude,
        lon: p.longitude,
        accuracy: p.accuracy,
        altitude: p.altitude,
        speed: p.speed,
        heading: p.heading,
        time: p.timestamp,
      ));
    }
    final c = Completer<GpsFix?>();
    late StreamSubscription<GpsFix> s;
    s = stream().listen((f) {
      if (!c.isCompleted) c.complete(f);
    }, onError: (e) {
      if (!c.isCompleted) c.completeError(e);
    });
    try {
      return await c.future.timeout(timeout);
    } finally {
      await s.cancel();
    }
  }
}
