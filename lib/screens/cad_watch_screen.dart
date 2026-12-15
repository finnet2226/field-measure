import 'package:flutter/material.dart';

import '../agro/agro_store.dart';
import '../cadastre/cad_watch.dart';
import '../cadastre/cadastre.dart';
import '../data/storage.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'agro/agro_common.dart';

/// Мониторинг кадастра: поля на контроле и история изменений участков.
class CadWatchScreen extends StatefulWidget {
  final AppSettings settings;
  const CadWatchScreen({super.key, required this.settings});

  @override
  State<CadWatchScreen> createState() => _CadWatchScreenState();
}

class _CadWatchScreenState extends State<CadWatchScreen> with SafeSetState {
  AgroData? _d;
  bool _busy = false;
  String _status = '';

  AppSettings get s => widget.settings;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final d = await AgroStore.load();
    if (mounted) setState(() => _d = d);
  }

  Future<void> _add() async {
    if (s.cadastre == CadastreSource.none) {
      toast(context, 'Сначала включите кадастр на карте: Слои → Кадастр (НСПД или ЕГКН)');
      return;
    }
    final fields = await seasonFields(s.currentSeason);
    if (!mounted) return;
    final watched = _d?.cadWatch.keys.toSet() ?? {};
    final sel = <String>{};
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('На контроль (${s.cadastre.title})'),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(shrinkWrap: true, children: [
              for (final f in fields.where((f) => !watched.contains(f.id)))
                CheckboxListTile(
                  value: sel.contains(f.id),
                  title: Text(f.name),
                  subtitle: Text(fmtHa(haOf(f))),
                  onChanged: (v) => setS(() => v == true ? sel.add(f.id) : sel.remove(f.id)),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => setS(() => sel.addAll(fields.where((f) => !watched.contains(f.id)).map((f) => f.id))),
                child: const Text('Все')),
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Добавить (${sel.length})')),
          ],
        ),
      ),
    );
    if (ok != true || sel.isEmpty) return;
    setState(() => _busy = true);
    var n = 0, fail = <String>[];
    for (final f in fields.where((f) => sel.contains(f.id))) {
      setState(() => _status = 'Запрос участка: ${f.name}');
      try {
        final e = await watchField(f, s);
        if (e == null) {
          n++;
        } else {
          fail.add(f.name);
        }
      } catch (_) {
        fail.add(f.name);
      }
    }
    await _load();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = '';
    });
    toast(context, 'На контроле: +$n${fail.isEmpty ? '' : '. Не найден участок: ${fail.join(', ')}'}');
  }

  Future<void> _check() async {
    setState(() => _busy = true);
    final n = await checkAllWatched(onProgress: (i, t) {
      if (mounted) setState(() => _status = 'Проверка ${i + 1} из $t');
    });
    await _load();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = '';
    });
    toast(context, n == 0 ? 'Изменений нет' : 'Изменились участки: $n');
  }

  Future<void> _remove(String id) async {
    final d = await AgroStore.load();
    d.cadWatch.remove(id);
    await AgroStore.save(d);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    final d = _d;
    return Scaffold(
      appBar: AppBar(title: const Text('Контроль кадастра'), actions: [
        IconButton(onPressed: _busy ? null : _check, icon: const Icon(Icons.sync), tooltip: 'Проверить сейчас'),
      ]),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _busy ? null : _add,
        icon: const Icon(Icons.add),
        label: const Text('Поля'),
      ),
      body: AgroBackground(
        child: d == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 90), children: [
                if (_busy) ...[const LinearProgressIndicator(), Text(_status)],
                AgroBox(
                  icon: Icons.info_outline,
                  child: Text(
                    'Приложение запоминает участок под каждым полем (номер, границы, площадь, категорию, вид '
                    'использования) и сообщает, если в ЕГКН или НСПД что-то поменялось: новый номер, раздел, '
                    'изменение границ или статуса.',
                    style: TextStyle(fontSize: 13, color: a.muted),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Проверять автоматически'),
                  subtitle: const Text('Раз в сутки при запуске приложения, с уведомлением'),
                  value: s.cadWatchAuto,
                  onChanged: (v) {
                    setState(() => s.cadWatchAuto = v);
                    s.save();
                  },
                ),
                if (d.cadEvents.isNotEmpty) ...[
                  const SectionHeader('Изменения', icon: Icons.notification_important),
                  for (final e in d.cadEvents.take(30))
                    AgroBox(
                      margin: const EdgeInsets.only(bottom: 8),
                      topColor: SemColors.warn,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${e['name']} · ${e['cad']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                        Text(_dt('${e['at']}'), style: TextStyle(color: a.muted, fontSize: 12)),
                        for (final c in (e['changes'] as List? ?? [])) Text('• $c', style: const TextStyle(fontSize: 13)),
                      ]),
                    ),
                ],
                SectionHeader('На контроле (${d.cadWatch.length})', icon: Icons.verified_user),
                if (d.cadWatch.isEmpty) const Text('Нажмите «Поля», чтобы поставить участки на контроль.'),
                for (final e in d.cadWatch.entries)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.account_balance),
                    title: Text('${e.value['name'] ?? ''}'),
                    subtitle: Text([
                      if ('${e.value['cad']}'.isNotEmpty) '${e.value['cad']}',
                      '${e.value['source'] ?? ''}',
                      if (((e.value['area'] ?? 0) as num) > 0) '${(((e.value['area'] ?? 0) as num) / 10000).toStringAsFixed(2)} га',
                      'проверено ${_dt('${e.value['checked']}')}',
                    ].join(' · ')),
                    trailing: IconButton(icon: const Icon(Icons.remove_circle_outline), onPressed: () => _remove(e.key)),
                  ),
              ]),
      ),
    );
  }

  String _dt(String iso) {
    final t = DateTime.tryParse(iso);
    if (t == null) return '—';
    return '${dmy(t)} ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }
}
