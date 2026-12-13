import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/secure.dart';
import '../data/storage.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Ввод нового PIN (дважды). Возвращает PIN или null.
Future<String?> askNewPin(BuildContext context) async {
  final a = TextEditingController(), b = TextEditingController();
  String? err;
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: const Text('Новый PIN-код'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: a,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: 8,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(labelText: '4–8 цифр'),
          ),
          TextField(
            controller: b,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: 8,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: InputDecoration(labelText: 'Повторите', errorText: err),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton(
            onPressed: () {
              if (a.text.length < 4) {
                set(() => err = 'Минимум 4 цифры');
              } else if (a.text != b.text) {
                set(() => err = 'PIN не совпадает');
              } else {
                Navigator.pop(ctx, a.text);
              }
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    ),
  );
}

/// Экран входа: PIN-клавиатура и отпечаток.
class LockScreen extends StatefulWidget {
  final AppSettings settings;
  final VoidCallback onUnlocked;
  const LockScreen({super.key, required this.settings, required this.onUnlocked});

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> with SafeSetState {
  String _pin = '';
  String? _err;
  int _fails = 0;

  @override
  void initState() {
    super.initState();
    if (widget.settings.biometric) WidgetsBinding.instance.addPostFrameCallback((_) => _bio());
  }

  Future<void> _bio() async {
    if (await Secure.biometric()) widget.onUnlocked();
  }

  Future<void> _digit(String d) async {
    if (_pin.length >= 8) return;
    HapticFeedback.selectionClick();
    setState(() {
      _pin += d;
      _err = null;
    });
    if (_pin.length >= 4 && await Secure.checkPin(_pin)) {
      widget.onUnlocked();
    } else if (_pin.length == 8) {
      _wrong();
    }
  }

  void _wrong() {
    HapticFeedback.heavyImpact();
    setState(() {
      _fails++;
      _pin = '';
      _err = 'Неверный PIN';
    });
  }

  @override
  Widget build(BuildContext context) {
    Widget key(String t, {VoidCallback? onTap, IconData? icon}) => Padding(
          padding: const EdgeInsets.all(8),
          child: SizedBox(
            width: 76,
            height: 76,
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                shape: const CircleBorder(),
                foregroundColor: Colors.white,
                side: const BorderSide(color: Color(0x66FFFFFF)),
                padding: EdgeInsets.zero,
              ),
              onPressed: onTap ?? () => _digit(t),
              child: icon != null ? Icon(icon, size: 28) : Text(t, style: const TextStyle(fontSize: 28)),
            ),
          ),
        );
    return Scaffold(
      backgroundColor: Brand.deep,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ClipRRect(borderRadius: BorderRadius.circular(22), child: Image.asset('assets/logo_round.png', width: 96)),
              const SizedBox(height: 14),
              const Text('ЗАМЕР ПОЛЕЙ',
                  style: TextStyle(color: Colors.white, fontSize: 22, letterSpacing: 5, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              const Text('Введите PIN-код', style: TextStyle(color: Color(0xFFD3ECD2))),
              const SizedBox(height: 16),
              Row(mainAxisSize: MainAxisSize.min, children: [
                for (var i = 0; i < 4 || i < _pin.length; i++)
                  Container(
                    margin: const EdgeInsets.all(6),
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: i < _pin.length ? Brand.gold : Colors.transparent,
                      border: Border.all(color: Brand.gold, width: 2),
                    ),
                  ),
              ]),
              SizedBox(height: 22, child: Text(_err ?? '', style: const TextStyle(color: Brand.badLight))),
              for (final row in [
                ['1', '2', '3'],
                ['4', '5', '6'],
                ['7', '8', '9'],
              ])
                Row(mainAxisSize: MainAxisSize.min, children: [for (final d in row) key(d)]),
              Row(mainAxisSize: MainAxisSize.min, children: [
                widget.settings.biometric ? key('', icon: Icons.fingerprint, onTap: _bio) : const SizedBox(width: 92),
                key('0'),
                key('', icon: Icons.backspace_outlined, onTap: () => setState(() => _pin = _pin.isEmpty ? '' : _pin.substring(0, _pin.length - 1))),
              ]),
              if (_fails >= 5)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('Забыли PIN? Переустановка приложения удалит данные — заранее делайте резервную копию.',
                      textAlign: TextAlign.center, style: TextStyle(color: Color(0xFFD3ECD2), fontSize: 12)),
                ),
              TextButton(
                onPressed: _pin.length >= 4 ? () async {
                  if (await Secure.checkPin(_pin)) {
                    widget.onUnlocked();
                  } else {
                    _wrong();
                  }
                } : null,
                child: const Text('Войти', style: TextStyle(color: Brand.goldLight, fontSize: 18)),
              ),
              const SizedBox(height: 8),
              const Text('Разработано К(Ф)Х Осёнов', style: TextStyle(color: Color(0xB3D3ECD2), fontSize: 12)),
            ]),
          ),
        ),
      ),
    );
  }
}
