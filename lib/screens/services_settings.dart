import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../agro/cdse.dart';
import '../agro/fires.dart';
import '../data/backup.dart';
import '../data/cloud.dart';
import '../data/secure.dart';
import '../data/storage.dart';
import '../data/sync.dart';
import '../ui/sync_status.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Настройки спутниковых сервисов: источник снимков, ключ Copernicus, ключ NASA FIRMS.
class SatSettingsPage extends StatefulWidget {
  final AppSettings settings;
  const SatSettingsPage({super.key, required this.settings});

  @override
  State<SatSettingsPage> createState() => _SatSettingsPageState();
}

class _SatSettingsPageState extends State<SatSettingsPage> with SafeSetState {
  AppSettings get s => widget.settings;
  late final _id = TextEditingController(text: s.cdseClientId);
  final _secret = TextEditingController();
  final _firms = TextEditingController();
  bool _hasSecret = false, _hasFirms = false;
  String? _test;

  @override
  void initState() {
    super.initState();
    Secure.read(Cdse.secretKey).then((v) {
      if (mounted) setState(() => _hasSecret = (v ?? '').isNotEmpty);
    });
    Secure.read(firmsKeyName).then((v) {
      if (mounted) setState(() => _hasFirms = (v ?? '').isNotEmpty);
    });
  }

  Future<void> _saveCdse() async {
    s.cdseClientId = _id.text.trim();
    await s.save();
    if (_secret.text.trim().isNotEmpty) await Secure.write(Cdse.secretKey, _secret.text.trim());
    Cdse.reset();
    setState(() {
      _test = 'Проверка…';
      _hasSecret = _hasSecret || _secret.text.trim().isNotEmpty;
      _secret.clear();
    });
    try {
      await Cdse.token(s);
      setState(() => _test = '✓ Ключ Copernicus работает');
    } catch (e) {
      setState(() => _test = '✗ $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Спутники')),
      body: ListView(padding: const EdgeInsets.fromLTRB(14, 6, 14, 32), children: [
        const SectionHeader('Источник снимков Sentinel-2', icon: Icons.satellite_alt),
        RadioGroupCompat(
          value: s.satSource,
          onChanged: (v) {
            setState(() => s.satSource = v);
            s.save();
          },
          items: const [
            (0, 'Microsoft Planetary Computer', 'Бесплатно, без регистрации. Зоны и многолетний анализ — всегда отсюда'),
            (1, 'Copernicus Data Space', 'Ваш ключ (как в «Автовесах»): точная маска облаков, плюс радар Sentinel-1'),
          ],
        ),
        const SectionHeader('Copernicus Data Space', icon: Icons.key),
        Text('Бесплатно: зарегистрируйтесь на dataspace.copernicus.eu, в разделе Sentinel Hub → User settings → '
            'OAuth clients создайте клиента и скопируйте client id и secret.', style: TextStyle(color: a.muted, fontSize: 13)),
        TextButton(
          onPressed: () => launchUrl(Uri.parse('https://shapps.dataspace.copernicus.eu/dashboard/#/account/settings'),
              mode: LaunchMode.externalApplication),
          child: const Text('Открыть настройки Copernicus'),
        ),
        TextField(controller: _id, decoration: const InputDecoration(labelText: 'Client ID')),
        TextField(
          controller: _secret,
          obscureText: true,
          decoration: InputDecoration(labelText: 'Client secret', hintText: _hasSecret ? 'сохранён — введите, чтобы заменить' : null),
        ),
        const SizedBox(height: 8),
        FilledButton.icon(onPressed: _saveCdse, icon: const Icon(Icons.save_outlined), label: const Text('Сохранить и проверить')),
        if (_test != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_test!)),
        const SectionHeader('NASA FIRMS — пожары', icon: Icons.local_fire_department),
        Text('Бесплатный ключ MAP_KEY приходит на e-mail.', style: TextStyle(color: a.muted, fontSize: 13)),
        TextButton(
          onPressed: () => launchUrl(Uri.parse(firmsKeyUrl), mode: LaunchMode.externalApplication),
          child: const Text('Получить ключ NASA FIRMS'),
        ),
        TextField(
          controller: _firms,
          decoration: InputDecoration(labelText: 'MAP_KEY', hintText: _hasFirms ? 'сохранён — введите, чтобы заменить' : null),
        ),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: () async {
            if (_firms.text.trim().isEmpty) return;
            await Secure.write(firmsKeyName, _firms.text.trim());
            setState(() {
              _hasFirms = true;
              _firms.clear();
            });
            if (context.mounted) toast(context, 'Ключ FIRMS сохранён');
          },
          icon: const Icon(Icons.save_outlined),
          label: const Text('Сохранить ключ'),
        ),
        Text('Ключи хранятся в защищённом хранилище телефона и не попадают в резервные копии.',
            style: TextStyle(color: a.muted, fontSize: 12)),
      ]),
    );
  }
}

/// Простой выбор одного варианта (вместо RadioListTile, у которого меняется API).
class RadioGroupCompat extends StatelessWidget {
  final int value;
  final ValueChanged<int> onChanged;
  final List<(int, String, String)> items;
  const RadioGroupCompat({super.key, required this.value, required this.onChanged, required this.items});

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      for (final (v, t, sub) in items)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(v == value ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              color: v == value ? Theme.of(context).colorScheme.primary : null),
          title: Text(t),
          subtitle: Text(sub),
          onTap: () => onChanged(v),
        ),
    ]);
  }
}

/// Облачное хранилище (WebDAV): резервные копии и отчёты.
class CloudSettingsPage extends StatefulWidget {
  final AppSettings settings;
  const CloudSettingsPage({super.key, required this.settings});

  @override
  State<CloudSettingsPage> createState() => _CloudSettingsPageState();
}

class _CloudSettingsPageState extends State<CloudSettingsPage> with SafeSetState {
  AppSettings get s => widget.settings;
  late final _url = TextEditingController(text: s.cloudUrl);
  late final _login = TextEditingController(text: s.cloudLogin);
  late final _folder = TextEditingController(text: s.cloudFolder);
  late final _device = TextEditingController(text: s.deviceName);
  final _pass = TextEditingController();
  bool _hasPass = false;
  bool _busy = false;
  String? _msg;
  List<(String, DateTime?, int)>? _files;

  @override
  void initState() {
    super.initState();
    Secure.read(Cloud.passKey).then((v) {
      if (mounted) setState(() => _hasPass = (v ?? '').isNotEmpty);
    });
  }

  Future<void> _save() async {
    s
      ..cloudUrl = _url.text.trim()
      ..cloudLogin = _login.text.trim()
      ..cloudFolder = _folder.text.trim().isEmpty ? 'ZamerPoley' : _folder.text.trim();
    await s.save();
    if (_pass.text.isNotEmpty) {
      await Secure.write(Cloud.passKey, _pass.text);
      _hasPass = true;
      _pass.clear();
    }
  }

  Future<void> _run(Future<void> Function() job) async {
    setState(() {
      _busy = true;
      _msg = null;
    });
    try {
      await job();
    } catch (e) {
      if (mounted) setState(() => _msg = '✗ $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore(String name) async {
    final mode = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(title: Text('Восстановить $name?'), children: [
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'merge'), child: const Text('Добавить к текущим данным')),
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'replace'), child: const Text('Заменить все данные')),
      ]),
    );
    if (mode == null) return;
    await _run(() async {
      final bytes = await Cloud.download(s, name);
      final r = await restoreFromBytes(s, bytes, replace: mode == 'replace', withSettings: false);
      if (mounted) setState(() => _msg = '✓ Восстановлено полей: ${r.fields}. Перезапустите приложение.');
    });
  }

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    final last = DateTime.tryParse(s.cloudLast);
    return Scaffold(
      appBar: AppBar(title: const Text('Облако')),
      body: ListView(padding: const EdgeInsets.fromLTRB(14, 6, 14, 32), children: [
        Text(
          'Резервные копии и отчёты в облаке по WebDAV. Яндекс Диск: на id.yandex.ru → Безопасность → «Пароли '
          'приложений» создайте пароль для «Файлов» (WebDAV) и укажите его здесь, логин — ваш логин Яндекса. '
          'Google Диск WebDAV не поддерживает — для него используйте «Поделиться» → Google Диск.',
          style: TextStyle(color: a.muted, fontSize: 13),
        ),
        const SizedBox(height: 6),
        Wrap(spacing: 6, children: [
          for (final (n, u) in Cloud.presets)
            ActionChip(label: Text(n), onPressed: () => setState(() => _url.text = u)),
        ]),
        TextField(controller: _url, decoration: const InputDecoration(labelText: 'Адрес WebDAV')),
        TextField(controller: _login, decoration: const InputDecoration(labelText: 'Логин')),
        TextField(
          controller: _pass,
          obscureText: true,
          decoration: InputDecoration(labelText: 'Пароль приложения', hintText: _hasPass ? 'сохранён — введите, чтобы заменить' : null),
        ),
        TextField(controller: _folder, decoration: const InputDecoration(labelText: 'Папка в облаке')),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.icon(
            onPressed: _busy
                ? null
                : () => _run(() async {
                      await _save();
                      await Cloud.test(s);
                      final f = await Cloud.list(s);
                      if (mounted) {
                        setState(() {
                          _files = f;
                          _msg = '✓ Подключено';
                        });
                      }
                    }),
            icon: const Icon(Icons.cloud_done),
            label: const Text('Сохранить и проверить'),
          ),
          OutlinedButton.icon(
            onPressed: _busy
                ? null
                : () => _run(() async {
                      await _save();
                      final n = await Cloud.backupNow(s);
                      final f = await Cloud.list(s);
                      if (mounted) {
                        setState(() {
                          _files = f;
                          _msg = '✓ Копия отправлена: $n';
                        });
                      }
                    }),
            icon: const Icon(Icons.backup),
            label: const Text('Копия сейчас'),
          ),
        ]),
        if (_busy) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
        if (_msg != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_msg!)),
        const SectionHeader('Синхронизация телефона и ПК', icon: Icons.sync),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Синхронизировать автоматически'),
          subtitle: const Text('Изменения полей, журнала, урожая и цен уходят в облако и приходят с другого устройства. '
              'По каждой записи остаётся более свежая версия. Фото не передаются.'),
          value: s.syncEnabled,
          onChanged: s.cloudLogin.isEmpty
              ? null
              : (v) async {
                  setState(() => s.syncEnabled = v);
                  await s.save();
                  SyncService.instance.settingsChanged();
                },
        ),
        if (s.syncEnabled) ...[
          TextField(
            controller: _device,
            decoration: const InputDecoration(
              labelText: 'Название этого устройства',
              hintText: 'Например: Телефон агронома, ПК в конторе',
              helperText: 'Показывается в истории изменений поля',
            ),
            onChanged: (v) {
              s.deviceName = v.trim();
              if (v.trim().isNotEmpty) FieldStore.device = v.trim();
              s.save();
            },
          ),
          const SizedBox(height: 6),
          ValueListenableBuilder<SyncStatus>(
            valueListenable: SyncService.instance.status,
            builder: (_, st, __) => Row(children: [
              const SyncStatusIcon(),
              const SizedBox(width: 8),
              Expanded(child: Text(SyncService.instance.message.isEmpty ? syncStatusText(st) : SyncService.instance.message)),
              TextButton.icon(
                onPressed: st == SyncStatus.syncing ? null : () => SyncService.instance.syncNow(manual: true),
                icon: const Icon(Icons.sync),
                label: const Text('Сейчас'),
              ),
            ]),
          ),
        ],
        const SectionHeader('Фоновые задачи', icon: Icons.network_check),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Облако — только по Wi-Fi'),
          subtitle: const Text('Синхронизация и автокопии не тратят мобильный трафик. Кнопки «Сейчас» и «Копия сейчас» работают всегда'),
          value: s.bgWifiOnly,
          onChanged: (v) {
            setState(() => s.bgWifiOnly = v);
            s.save();
          },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Только на зарядке'),
          subtitle: const Text('Фоновые проверки и копии — когда телефон заряжается'),
          value: s.bgChargingOnly,
          onChanged: (v) {
            setState(() => s.bgChargingOnly = v);
            s.save();
          },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Опасная погода и пожары — по любой сети'),
          subtitle: const Text('Предупреждения проверяются и по мобильному интернету, даже если включены ограничения выше'),
          value: s.bgAlertsAnyNet,
          onChanged: (v) {
            setState(() => s.bgAlertsAnyNet = v);
            s.save();
          },
        ),
        const SectionHeader('Автоматически', icon: Icons.schedule),
        Wrap(spacing: 6, children: [
          for (final (d, t) in [(0, 'Выключено'), (1, 'Каждый день'), (7, 'Раз в неделю')])
            ChoiceChip(
              label: Text(t),
              selected: s.cloudAutoDays == d,
              onSelected: (_) {
                setState(() => s.cloudAutoDays = d);
                s.save();
              },
            ),
        ]),
        Text(
          'Копия отправляется при запуске приложения, когда подошёл срок. Хранятся 10 последних копий. '
          '${last == null ? 'Копий в облако ещё не было.' : 'Последняя: ${last.day.toString().padLeft(2, '0')}.${last.month.toString().padLeft(2, '0')}.${last.year} ${last.hour.toString().padLeft(2, '0')}:${last.minute.toString().padLeft(2, '0')}'}',
          style: TextStyle(color: a.muted, fontSize: 12),
        ),
        if (_files != null) ...[
          const SectionHeader('Файлы в облаке', icon: Icons.folder_outlined),
          if (_files!.isEmpty) const Text('Пусто'),
          for (final (n, t, size) in _files!)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(n.endsWith('.zip') ? Icons.archive : (n.endsWith('.pdf') ? Icons.picture_as_pdf : Icons.description_outlined)),
              title: Text(n, style: const TextStyle(fontSize: 13)),
              subtitle: Text('${(size / 1024 / 1024).toStringAsFixed(1)} МБ'
                  '${t == null ? '' : ' · ${t.day.toString().padLeft(2, '0')}.${t.month.toString().padLeft(2, '0')}.${t.year}'}'),
              trailing: n.startsWith('FieldMeasure_backup_')
                  ? TextButton(onPressed: _busy ? null : () => _restore(n), child: const Text('Восстановить'))
                  : null,
            ),
        ],
      ]),
    );
  }
}
