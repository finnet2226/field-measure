import 'package:flutter/material.dart';

import '../data/sync.dart';

String syncStatusText(SyncStatus s) => switch (s) {
      SyncStatus.off => 'Синхронизация выключена',
      SyncStatus.ok => 'Синхронизировано',
      SyncStatus.pending => 'Есть несинхронизированные изменения',
      SyncStatus.syncing => 'Синхронизация…',
      SyncStatus.offline => 'Нет связи — синхронизация позже',
      SyncStatus.error => 'Ошибка синхронизации',
    };

/// Значок состояния облака.
class SyncStatusIcon extends StatelessWidget {
  final Color? color;
  const SyncStatusIcon({super.key, this.color});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<SyncStatus>(
        valueListenable: SyncService.instance.status,
        builder: (_, st, __) {
          final (icon, c) = switch (st) {
            SyncStatus.off => (Icons.cloud_off, color),
            SyncStatus.ok => (Icons.cloud_done, color),
            SyncStatus.pending => (Icons.cloud_upload, Colors.amber),
            SyncStatus.syncing => (Icons.cloud_sync, color),
            SyncStatus.offline => (Icons.cloud_off, Colors.orange),
            SyncStatus.error => (Icons.error_outline, Colors.redAccent),
          };
          return Icon(icon, color: c);
        },
      );
}

/// Кнопка в шапке: состояние синхронизации, нажатие — синхронизировать сейчас.
class SyncStatusButton extends StatelessWidget {
  const SyncStatusButton({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<SyncStatus>(
        valueListenable: SyncService.instance.status,
        builder: (context, st, __) {
          if (st == SyncStatus.off) return const SizedBox.shrink();
          final last = SyncService.instance.lastOk;
          final tip = '${SyncService.instance.message.isEmpty ? syncStatusText(st) : SyncService.instance.message}'
              '${last == null ? '' : '\nПоследняя: ${last.hour.toString().padLeft(2, '0')}:${last.minute.toString().padLeft(2, '0')}'}';
          return IconButton(
            tooltip: tip,
            icon: const SyncStatusIcon(color: Colors.white),
            onPressed: st == SyncStatus.syncing
                ? null
                : () {
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text(tip), duration: const Duration(seconds: 3)));
                    SyncService.instance.syncNow(manual: true);
                  },
          );
        },
      );
}
