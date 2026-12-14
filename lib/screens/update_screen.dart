import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/secure.dart';
import '../data/storage.dart';
import '../data/updater.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import '../version.dart';

/// Настройки → Обновление: проверка релизов GitHub, загрузка и установка новой версии.
class UpdatePage extends StatefulWidget {
  final AppSettings settings;
  final UpdateInfo? found; // уже найденный релиз (из автопроверки)
  const UpdatePage({super.key, required this.settings, this.found});

  @override
  State<UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends State<UpdatePage> with SafeSetState {
  AppSettings get s => widget.settings;
  late final _repo = TextEditingController(text: s.updateRepo);
  final _token = TextEditingController();
  bool _hasToken = false;
  bool _busy = false;
  String _status = '';
  late UpdateInfo? _info = widget.found;
  bool _latest = false;
  double? _progress;
  File? _file;

  @override
  void initState() {
    super.initState();
    Secure.read(Updater.tokenKey).then((t) {
      if (mounted) setState(() => _hasToken = (t ?? '').isNotEmpty);
    });
  }

  @override
  void dispose() {
    _repo.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _saveSource() async {
    s.updateRepo = _repo.text.trim();
    await s.save();
    if (_token.text.trim().isNotEmpty) {
      await Secure.write(Updater.tokenKey, _token.text.trim());
      _token.clear();
      _hasToken = true;
    }
  }

  Future<void> _check() async {
    await _saveSource();
    setState(() {
      _busy = true;
      _status = 'Проверка…';
      _info = null;
      _latest = false;
      _file = null;
    });
    try {
      final u = await Updater.check(s);
      setState(() {
        _info = u;
        _latest = u == null;
        _status = u == null ? 'У вас последняя версия: ${Updater.pretty(appVersion)}' : 'Доступна версия ${Updater.pretty(u.version)}';
      });
    } catch (e) {
      setState(() => _status = '$e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _download() async {
    final u = _info;
    if (u == null) return;
    final a = await Updater.pickAsset(u);
    if (a == null) {
      setState(() => _status = 'В релизе нет файла для этого устройства — откройте страницу релиза');
      return;
    }
    setState(() {
      _busy = true;
      _progress = 0;
      _status = 'Загрузка ${a.name}…';
    });
    try {
      final f = await Updater.download(a, (p) => setState(() => _progress = p));
      setState(() {
        _file = f;
        _status = 'Загружено: ${a.name}';
      });
      if (Platform.isAndroid || f.path.toLowerCase().endsWith('.exe')) await _install();
    } catch (e) {
      setState(() => _status = 'Ошибка загрузки: $e');
    } finally {
      setState(() {
        _busy = false;
        _progress = null;
      });
    }
  }

  Future<void> _install() async {
    final f = _file;
    if (f == null) return;
    if (!Platform.isAndroid && !f.path.toLowerCase().endsWith('.exe')) {
      // Windows, архив: открыть папку — распаковать поверх старой папки программы
      await launchUrl(Uri.file(f.parent.path));
      return;
    }
    final r = await Updater.install(f);
    if (!mounted) return;
    if (r == 'ok') {
      setState(() => _status = 'Подтвердите установку в окне Android. Данные сохранятся.');
    } else if (r == 'perm') {
      setState(() => _status = 'Разрешите «Установку из этого источника» для «Замер полей», '
          'вернитесь сюда и нажмите «Установить».');
    } else {
      setState(() => _status = 'Не удалось запустить установку: $r');
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = Agro.of(context);
    final u = _info;
    return Scaffold(
      appBar: AppBar(title: const Text('Обновление')),
      body: AgroBackground(
        child: ListView(padding: const EdgeInsets.all(14), children: [
          AgroBox(
            title: 'Установлена версия ${Updater.pretty(appVersion)}',
            icon: Icons.system_update,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (_busy && _progress == null) const LinearProgressIndicator(),
              if (_progress != null) ...[
                LinearProgressIndicator(value: _progress),
                const SizedBox(height: 4),
                Text('${(_progress! * 100).toStringAsFixed(0)} %', textAlign: TextAlign.center),
              ],
              if (_status.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(_status,
                      style: TextStyle(color: _latest ? a.good : null, fontWeight: _latest ? FontWeight.w600 : null)),
                ),
              FilledButton.icon(
                onPressed: _busy ? null : _check,
                icon: const Icon(Icons.refresh),
                label: const Text('Проверить обновления'),
              ),
            ]),
          ),
          if (u != null)
            AgroBox(
              title: 'Новая версия ${Updater.pretty(u.version)}',
              icon: Icons.new_releases,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (u.date != null)
                  Text('Выпущена ${u.date!.toLocal().day.toString().padLeft(2, '0')}.'
                      '${u.date!.toLocal().month.toString().padLeft(2, '0')}.${u.date!.toLocal().year}',
                      style: TextStyle(color: a.muted)),
                if (u.notes.trim().isNotEmpty)
                  Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(u.notes.trim())),
                if (_file == null)
                  FilledButton.icon(
                    onPressed: _busy ? null : _download,
                    icon: const Icon(Icons.download),
                    label: const Text('Скачать и установить'),
                  )
                else
                  FilledButton.icon(
                    onPressed: _busy ? null : _install,
                    icon: Icon(Platform.isAndroid ? Icons.install_mobile : Icons.folder_open),
                    label: Text(Platform.isAndroid ? 'Установить' : 'Открыть папку с архивом'),
                  ),
                TextButton.icon(
                  onPressed: () => launchUrl(Uri.parse(u.pageUrl), mode: LaunchMode.externalApplication),
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Страница релиза на GitHub'),
                ),
                if (u.version != s.updateSkip)
                  TextButton(
                    onPressed: () async {
                      s.updateSkip = u.version;
                      await s.save();
                      setState(() => _status = 'Версия ${u.version} не будет предлагаться автоматически');
                    },
                    child: const Text('Пропустить эту версию'),
                  ),
                if (!Platform.isAndroid)
                  Text('Windows: установщик закроет программу и поставит новую версию поверх. Поля и настройки сохранятся.',
                      style: TextStyle(color: a.muted, fontSize: 12)),
              ]),
            ),
          AgroBox(
            title: 'Источник',
            icon: Icons.source,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Проверять при запуске'),
                subtitle: const Text('Не чаще раза в сутки'),
                value: s.updateAuto,
                onChanged: (v) async {
                  setState(() => s.updateAuto = v);
                  await s.save();
                },
              ),
              TextField(
                controller: _repo,
                decoration: const InputDecoration(
                  labelText: 'Репозиторий GitHub',
                  hintText: Updater.defaultRepo,
                  helperText: 'владелец/название; пусто — по умолчанию',
                ),
              ),
              TextField(
                controller: _token,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: 'Токен GitHub (для закрытого репозитория)',
                  hintText: _hasToken ? 'сохранён — введите, чтобы заменить' : 'github_pat_…',
                  helperText: 'Только чтение: Contents → Read-only. Хранится в защищённом хранилище',
                  helperMaxLines: 2,
                ),
              ),
              if (_hasToken)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () async {
                      await Secure.write(Updater.tokenKey, null);
                      setState(() => _hasToken = false);
                    },
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Удалить токен'),
                  ),
                ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Автопроверка обновлений после запуска: предлагает новую версию плашкой.
class UpdateWatcher extends StatefulWidget {
  final AppSettings settings;
  final Widget child;
  const UpdateWatcher({super.key, required this.settings, required this.child});

  @override
  State<UpdateWatcher> createState() => _UpdateWatcherState();
}

class _UpdateWatcherState extends State<UpdateWatcher> {
  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(seconds: 8), () async {
      final u = await Updater.autoCheck(widget.settings);
      if (u == null || !mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        duration: const Duration(seconds: 12),
        content: Text('Доступна новая версия ${Updater.pretty(u.version)}'),
        action: SnackBarAction(
          label: 'Обновить',
          onPressed: () => Navigator.push(
              context, MaterialPageRoute(builder: (_) => UpdatePage(settings: widget.settings, found: u))),
        ),
      ));
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
