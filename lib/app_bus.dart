import 'package:flutter/foundation.dart';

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
  /// Текущая вкладка: 0 карта, 1 замеры, 2 инструменты, 3 настройки.
  static final tab = ValueNotifier<int>(0);

  /// Действие для карты (из списка замеров, инструментов).
  static final mapAction = ValueNotifier<FieldAction?>(null);

  /// Данные изменились — перечитать замеры.
  static final dataChanged = ValueNotifier<int>(0);

  static void showOnMap(FieldAction a) {
    mapAction.value = a;
    tab.value = 0;
  }

  static void changed() => dataChanged.value++;
}
