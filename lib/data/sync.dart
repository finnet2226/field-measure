import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../agro/agro_store.dart';
import '../app_bus.dart';
import 'app_log.dart';
import 'cloud.dart';
import 'device_state.dart';
import 'storage.dart';

enum SyncStatus { off, ok, pending, syncing, offline, error }

/// Синхронизация телефона и компьютера через облако (WebDAV).
/// В облаке лежит общий снимок sync_state.json; каждое устройство сливает его со своими данными
/// (по каждому полю, записи журнала и урожаю остаётся более свежая версия) и выкладывает результат.
class SyncService {
  static final instance = SyncService._();
  SyncService._();

  static const fileName = 'sync_state.json';

  final status = ValueNotifier<SyncStatus>(SyncStatus.off);
  String message = '';
  DateTime? lastOk;

  AppSettings? _s;
  Timer? _debounce, _periodic;
  bool _running = false, _again = false, _applying = false;

  bool get enabled => _s != null && _s!.syncEnabled && _s!.cloudLogin.isNotEmpty;

  void init(AppSettings s) {
    _s = s;
    lastOk = DateTime.tryParse(s.syncLast);
    AppBus.dataChanged.addListener(_onLocalChange);
    AgroStore.changed.addListener(_onLocalChange);
    _periodic?.cancel();
    _periodic = Timer.periodic(const Duration(minutes: 15), (_) => syncNow());
    _refreshIdle();
    if (enabled) Future.delayed(const Duration(seconds: 10), syncNow);
  }

  void _refreshIdle() {
    if (!enabled) {
      status.value = SyncStatus.off;
    } else if (status.value == SyncStatus.off) {
      status.value = SyncStatus.ok;
    }
  }

  /// Настройки изменились (включили/выключили синхронизацию).
  void settingsChanged() {
    _refreshIdle();
    if (enabled) syncNow(manual: true);
  }

  void _onLocalChange() {
    if (!enabled || _applying) return;
    status.value = SyncStatus.pending;
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 20), syncNow);
  }

  Future<void> syncNow({bool manual = false}) async {
    final s = _s;
    if (s == null || !enabled) {
      _refreshIdle();
      return;
    }
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      final (online, unmetered) = await DeviceState.net();
      if (!online) {
        status.value = SyncStatus.offline;
        message = 'Нет интернета — синхронизация позже';
        return;
      }
      if (!manual && s.bgWifiOnly && !unmetered) {
        status.value = SyncStatus.pending;
        message = 'Ждёт Wi-Fi (по настройке «только Wi-Fi»)';
        return;
      }
      status.value = SyncStatus.syncing;
      message = 'Синхронизация…';
      // 1. снимок из облака
      Map<String, dynamic>? remote;
      try {
        final raw = await Cloud.downloadOrNull(s, fileName);
        if (raw != null) remote = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
      } on FormatException {
        remote = null; // испорченный снимок — перезапишем своим
      }
      // 2. слияние
      _applying = true;
      try {
        if (remote != null) {
          final fields = <FieldRecord>[];
          for (final e in (remote['fields'] as List? ?? const [])) {
            if (e is! Map) continue;
            try {
              fields.add(FieldRecord.fromJson(e.cast<String, dynamic>()));
            } catch (_) {} // испорченная запись не мешает остальным
          }
          final tomb = <String, int>{
            for (final e in ((remote['fieldsTomb'] as Map?) ?? const {}).entries)
              if (e.value is num) '${e.key}': (e.value as num).toInt(),
          };
          final n = await FieldStore.mergeRemote(fields, tomb);
          final ag = remote['agro'];
          if (ag is Map) await AgroStore.mergeRemote(AgroData.fromJson(ag.cast<String, dynamic>()));
          if (n > 0) AppBus.changed();
        }
      } finally {
        _applying = false;
      }
      // 3. выкладываем общий результат
      final out = {
        'v': 1,
        'at': DateTime.now().toIso8601String(),
        'device': FieldStore.device,
        'fields': (await FieldStore.loadAll()).map((e) => e.toJson()).toList(),
        'fieldsTomb': await FieldStore.tomb(),
        'agro': (await AgroStore.load()).toJson(),
      };
      await Cloud.upload(s, fileName, utf8.encode(jsonEncode(out)));
      lastOk = DateTime.now();
      s.syncLast = lastOk!.toIso8601String();
      await s.save();
      status.value = SyncStatus.ok;
      message = 'Синхронизировано';
    } catch (e) {
      status.value = SyncStatus.error;
      message = 'Ошибка синхронизации: $e';
      AppLog.add('sync', '$e');
    } finally {
      _running = false;
      if (_again) {
        _again = false;
        Future.delayed(const Duration(seconds: 2), syncNow);
      }
    }
  }
}
