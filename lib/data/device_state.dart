import 'dart:io';

import 'package:flutter/services.dart';

/// Состояние устройства для фоновых задач: сеть и зарядка (на ПК — всегда «можно»).
class DeviceState {
  static const _ch = MethodChannel('fm/native');

  /// (есть интернет, безлимитная сеть Wi-Fi/кабель)
  static Future<(bool, bool)> net() async {
    if (!Platform.isAndroid) return (true, true);
    try {
      final m = await _ch.invokeMapMethod<String, bool>('netInfo');
      return (m?['online'] ?? true, (m?['unmetered'] ?? false) || (m?['wifi'] ?? false));
    } catch (_) {
      return (true, false);
    }
  }

  static Future<bool> charging() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _ch.invokeMethod<bool>('charging') ?? false;
    } catch (_) {
      return false;
    }
  }
}
