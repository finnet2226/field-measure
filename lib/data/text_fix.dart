import 'dart:convert';

/// Кодировки при импорте и починка «сломанных» названий.
///
/// Причины «???» и «РџРѕР»Рµ» в названиях:
/// * файл в Windows-1251 прочитан как UTF-8 (или наоборот);
/// * программа, сохранившая файл, уже заменила русские буквы знаками «?» — такие буквы не восстановить,
///   их можно взять из исходного файла заново или задать вручную.

const _cp1251High = 'ЂЃ‚ѓ„…†‡€‰Љ‹ЊЌЋЏђ‘’“”•–—�™љ›њќћџ ЎўЈ¤Ґ¦§Ё©Є«¬­®Ї°±Ііґµ¶·ё№є»јЅѕїАБВГДЕЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯабвгдежзийклмнопрстуфхцчшщъыьэюя';

String cp1251Decode(List<int> b) {
  final s = StringBuffer();
  for (final c in b) {
    s.write(c < 0x80 ? String.fromCharCode(c) : _cp1251High[c - 0x80]);
  }
  return s.toString();
}

/// Строка → байты Windows-1251 (null, если есть символы вне кодировки).
List<int>? cp1251Encode(String s) {
  final out = <int>[];
  for (final r in s.runes) {
    if (r < 0x80) {
      out.add(r);
      continue;
    }
    final i = _cp1251High.indexOf(String.fromCharCode(r));
    if (i < 0) return null;
    out.add(0x80 + i);
  }
  return out;
}

String _utf16(List<int> b, bool little) {
  final units = <int>[];
  for (var i = 0; i + 1 < b.length; i += 2) {
    units.add(little ? b[i] | (b[i + 1] << 8) : (b[i] << 8) | b[i + 1]);
  }
  return String.fromCharCodes(units);
}

/// Текст XML-файла (KML, GPX): метка порядка байтов, объявленная кодировка, затем UTF-8 или Windows-1251.
String decodeXmlBytes(List<int> bytes) {
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) return _utf16(bytes.sublist(2), true);
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) return _utf16(bytes.sublist(2), false);
  var b = bytes;
  if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) b = b.sublist(3);
  final head = ascii.decode(b.take(200).toList(), allowInvalid: true).toLowerCase();
  final m = RegExp(r'encoding\s*=\s*"([^"]+)"').firstMatch(head) ?? RegExp(r"encoding\s*=\s*'([^']+)'").firstMatch(head);
  final enc = m?.group(1) ?? '';
  if (enc.contains('1251') || enc.contains('cp1251')) return cp1251Decode(b);
  try {
    return utf8.decode(b);
  } catch (_) {
    return cp1251Decode(b);
  }
}

/// Ссылки на символы XML (&amp; &#1055; &#x41F;) → символы.
String unescapeXml(String s) {
  if (!s.contains('&')) return s;
  return s.replaceAllMapped(RegExp(r'&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos);'), (m) {
    final v = m.group(1)!;
    if (v.startsWith('#x')) return String.fromCharCode(int.parse(v.substring(2), radix: 16));
    if (v.startsWith('#')) return String.fromCharCode(int.parse(v.substring(1)));
    return const {'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'"}[v]!;
  });
}

final _cyr = RegExp('[А-Яа-яЁё]');

/// Название выглядит испорченным: знаки «?», «�» или «кракозябры».
bool looksBroken(String s) {
  if (s.contains('�')) return true;
  if (RegExp(r'\?{2,}').hasMatch(s) || (s.contains('?') && !_cyr.hasMatch(s))) return true;
  return fixMojibake(s) != null;
}

/// Починка «кракозябр»: UTF-8, прочитанный как Windows-1251 («РџРѕР»Рµ») или как Latin-1 («ÐŸÐ¾Ð»Ðµ»).
/// null — починить нечего или нельзя.
String? fixMojibake(String s) {
  // UTF-8 → Windows-1251: много пар «Р» или «С» со вторым символом
  if (RegExp('[РС][\u0080-ӿ]').allMatches(s).length >= 2) {
    final b = cp1251Encode(s);
    if (b != null) {
      try {
        final t = utf8.decode(b);
        if (_cyr.hasMatch(t) && t != s) return t;
      } catch (_) {}
    }
  }
  // UTF-8 → Latin-1: «Ð», «Ñ» с последующим символом 0x80–0xBF
  if (RegExp('[ÐÑ][\u0080-¿]').hasMatch(s) && s.runes.every((r) => r < 256)) {
    try {
      final t = utf8.decode(s.runes.toList());
      if (_cyr.hasMatch(t) && t != s) return t;
    } catch (_) {}
  }
  return null;
}
