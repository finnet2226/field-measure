import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

/// Защита данных: PIN-код, вход по отпечатку, шифрование файла замеров (AES-256).
/// Ключ шифрования хранится в защищённом хранилище Android (Keystore).
class Secure {
  static const _storage = FlutterSecureStorage(aOptions: AndroidOptions(encryptedSharedPreferences: true));
  static const _prefix = 'FMENC1:';
  static enc.Key? _key;

  static Future<enc.Key> _getKey() async {
    if (_key != null) return _key!;
    var k = await _storage.read(key: 'data_key');
    if (k == null) {
      final r = Random.secure();
      k = base64Encode(List<int>.generate(32, (_) => r.nextInt(256)));
      await _storage.write(key: 'data_key', value: k);
    }
    _key = enc.Key(base64Decode(k));
    return _key!;
  }

  static bool isEncrypted(String s) => s.startsWith(_prefix);

  static Future<String> encrypt(String plain) async {
    final key = await _getKey();
    final iv = enc.IV.fromSecureRandom(16);
    final e = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
    final c = e.encrypt(plain, iv: iv);
    return '$_prefix${base64Encode(iv.bytes)}:${c.base64}';
  }

  static Future<String> decrypt(String s) async {
    if (!isEncrypted(s)) return s;
    final key = await _getKey();
    final body = s.substring(_prefix.length);
    final i = body.indexOf(':');
    final iv = enc.IV(base64Decode(body.substring(0, i)));
    final e = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
    return e.decrypt64(body.substring(i + 1), iv: iv);
  }

  // ---------- произвольные секреты (пароль Fort Monitor) ----------
  static Future<String?> read(String key) async {
    try {
      return await _storage.read(key: key);
    } catch (_) {
      return null;
    }
  }

  static Future<void> write(String key, String? value) async {
    if (value == null || value.isEmpty) {
      await _storage.delete(key: key);
    } else {
      await _storage.write(key: key, value: value);
    }
  }

  // ---------- PIN ----------
  static String _hash(String pin, String salt) =>
      crypto.sha256.convert(utf8.encode('$salt::$pin::field_measure')).toString();

  static Future<bool> hasPin() async => (await _storage.read(key: 'pin_hash')) != null;

  static Future<void> setPin(String pin) async {
    final r = Random.secure();
    final salt = base64Encode(List<int>.generate(12, (_) => r.nextInt(256)));
    await _storage.write(key: 'pin_salt', value: salt);
    await _storage.write(key: 'pin_hash', value: _hash(pin, salt));
  }

  static Future<void> clearPin() async {
    await _storage.delete(key: 'pin_hash');
    await _storage.delete(key: 'pin_salt');
  }

  static Future<bool> checkPin(String pin) async {
    final salt = await _storage.read(key: 'pin_salt');
    final h = await _storage.read(key: 'pin_hash');
    if (salt == null || h == null) return true;
    return _hash(pin, salt) == h;
  }

  // ---------- биометрия ----------
  static final _auth = LocalAuthentication();

  static Future<bool> biometricAvailable() async {
    try {
      return await _auth.canCheckBiometrics && await _auth.isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  static Future<bool> biometric() async {
    try {
      return await _auth.authenticate(
        localizedReason: 'Вход в «Замер полей»',
        options: const AuthenticationOptions(biometricOnly: true, stickyAuth: true),
      );
    } catch (_) {
      return false;
    }
  }
}
