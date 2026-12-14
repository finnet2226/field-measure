import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

/// ПК: окно открывается там же и того же размера, что при прошлом закрытии.
class WindowState with WindowListener {
  static const _key = 'win_bounds';
  static final instance = WindowState._();
  WindowState._();

  Timer? _debounce;

  static bool get supported => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  Future<void> init() async {
    if (!supported) return;
    try {
      await windowManager.ensureInitialized();
      await windowManager.setTitle('Замер полей');
      await windowManager.setMinimumSize(const Size(720, 520));
      final p = await SharedPreferences.getInstance();
      final v = p.getString(_key)?.split(',').map(double.tryParse).toList();
      if (v != null && v.length >= 5 && !v.contains(null)) {
        final r = Rect.fromLTWH(v[0]!, v[1]!, v[2]!, v[3]!);
        if (r.width >= 600 && r.height >= 400 && r.left > -10000 && r.top > -10000) {
          await windowManager.setBounds(r);
        }
        if (v[4] == 1) await windowManager.maximize();
      }
      windowManager.addListener(this);
    } catch (_) {
      // окно останется размером по умолчанию
    }
  }

  void _save() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 600), () async {
      try {
        final max = await windowManager.isMaximized();
        final p = await SharedPreferences.getInstance();
        if (max) {
          // при развёрнутом окне сохраняем только признак, прежний размер оставляем
          final old = p.getString(_key)?.split(',');
          if (old != null && old.length >= 5) {
            old[4] = '1';
            await p.setString(_key, old.join(','));
          } else {
            await p.setString(_key, '100,100,1360,860,1');
          }
          return;
        }
        final b = await windowManager.getBounds();
        await p.setString(_key, '${b.left},${b.top},${b.width},${b.height},0');
      } catch (_) {}
    });
  }

  @override
  void onWindowResized() => _save();
  @override
  void onWindowMoved() => _save();
  @override
  void onWindowMaximize() => _save();
  @override
  void onWindowUnmaximize() => _save();
}
