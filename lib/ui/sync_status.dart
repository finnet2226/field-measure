import 'package:flutter/material.dart';

import '../data/sync.dart';
import 'theme.dart';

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
          // те же смысловые цвета, что в «Автовесах» и «Учёте хозяйства»
          final (icon, c) = switch (st) {
            SyncStatus.off => (Icons.cloud_off, color),
            SyncStatus.ok => (Icons.cloud_done, color),
            SyncStatus.pending => (Icons.cloud_upload, SemColors.warn),
            SyncStatus.syncing => (Icons.cloud_sync, color),
            SyncStatus.offline => (Icons.cloud_off, SemColors.warn),
            SyncStatus.error => (Icons.error_outline, SemColors.bad),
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
            onPressed: () => showSyncSheet(context),
          );
        },
      );
}

String _hm(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  final today = DateTime.now();
  final day = t.year == today.year && t.month == today.month && t.day == today.day ? 'сегодня' : '${two(t.day)}.${two(t.month)}';
  return '$day в ${two(t.hour)}:${two(t.minute)}';
}

/// Состояние синхронизации: когда была, кто ещё на связи (в т. ч. «Учёт хозяйства»), журнал конфликтов.
Future<void> showSyncSheet(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => ValueListenableBuilder<SyncStatus>(
        valueListenable: SyncService.instance.status,
        builder: (ctx, st, __) {
          final sv = SyncService.instance;
          final level = switch (st) {
            SyncStatus.ok => SemColors.ok,
            SyncStatus.error => SemColors.bad,
            SyncStatus.off => Colors.grey,
            _ => SemColors.warn,
          };
          return SafeArea(
            child: SizedBox(
              height: MediaQuery.of(ctx).size.height * .6,
              child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
                Row(children: [
                  Container(width: 12, height: 12, decoration: BoxDecoration(color: level, shape: BoxShape.circle)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(sv.message.isEmpty ? syncStatusText(st) : sv.message,
                        style: Theme.of(ctx).textTheme.titleMedium),
                  ),
                ]),
                const SizedBox(height: 6),
                Text(sv.lastOk == null ? 'Синхронизации ещё не было' : 'Последняя удачная: ${_hm(sv.lastOk!)}'),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: st == SyncStatus.syncing || st == SyncStatus.off ? null : () => sv.syncNow(manual: true),
                  icon: const Icon(Icons.sync),
                  label: const Text('Синхронизировать сейчас'),
                ),
                const SizedBox(height: 16),
                Text('На связи через облако', style: Theme.of(ctx).textTheme.titleSmall),
                if (sv.peers.isEmpty)
                  const Text('Других устройств пока не видно.')
                else
                  for (final e in (sv.peers.entries.toList()..sort((a, b) => b.value.compareTo(a.value))))
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(e.key.contains('Учёт') ? Icons.agriculture : Icons.devices,
                          color: DateTime.now().difference(e.value).inHours < 24 ? SemColors.ok : SemColors.warn),
                      title: Text(e.key),
                      subtitle: Text('был на связи ${_hm(e.value)}'),
                    ),
                const SizedBox(height: 12),
                Text('Журнал конфликтов', style: Theme.of(ctx).textTheme.titleSmall),
                if (sv.conflicts.isEmpty)
                  const Text('Конфликтов не было.')
                else ...[
                  const Text('Одно и то же поле изменили на двух устройствах между синхронизациями. '
                      'Осталась более свежая версия — проверьте поле.',
                      style: TextStyle(fontSize: 12)),
                  for (final c in sv.conflicts) Padding(padding: const EdgeInsets.only(top: 6), child: Text(c)),
                ],
              ]),
            ),
          );
        },
      ),
    );
