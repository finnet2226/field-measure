import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import 'data/storage.dart';

enum MapActionKind { show, edit, cut }

/// Что сделать на карте: показать, править контур или разрезать поле.
class FieldAction {
  final List<FieldRecord> records;
  final MapActionKind kind;
  FieldAction(this.records, {bool edit = false, MapActionKind? kind})
      : kind = kind ?? (edit ? MapActionKind.edit : MapActionKind.show);
  bool get edit => kind == MapActionKind.edit;
}

/// Связь между вкладками приложения.
class AppBus {
  /// Текущая вкладка: 0 карта, 1 замеры, 2 инструменты, 3 настройки, 4 агро.
  static final tab = ValueNotifier<int>(0);

  /// Действие для карты (из списка замеров, инструментов).
  static final mapAction = ValueNotifier<FieldAction?>(null);

  /// Данные изменились — перечитать замеры.
  static final dataChanged = ValueNotifier<int>(0);

  static void showOnMap(FieldAction a) {
    mapAction.value = a;
    // на широком экране список и карта видны вместе — вкладку не переключаем
    if (!(split && tab.value == 1) || a.kind != MapActionKind.show) tab.value = 0;
  }

  /// Широкий экран: список замеров слева, карта справа.
  static bool split = false;

  /// Поле под указателем мыши в списке — подсвечивается на карте.
  static final hover = ValueNotifier<String?>(null);

  /// Запрос начать рисование нового поля (из пустого списка, меню карты).
  static final startDraw = ValueNotifier<int>(0);

  /// Запрос открыть поиск по карте (Ctrl+F).
  static final openSearch = ValueNotifier<int>(0);

  static void changed() => dataChanged.value++;

  /// Показать на карте область (например, трек техники).
  static final fitPoints = ValueNotifier<List<LatLng>?>(null);

  /// Центр карты (для калибровки GPS по точке на карте).
  static LatLng mapCenter = const LatLng(50, 62);

  /// Запрос открыть на карте режим калибровки подложки.
  static final calibrateLayers = ValueNotifier<int>(0);

  /// Запрос открыть на карте калибровку точки GPS (перетаскиванием).
  static final calibrateGps = ValueNotifier<int>(0);

  static void fitOnMap(List<LatLng> pts) {
    fitPoints.value = pts;
    tab.value = 0;
  }
}
