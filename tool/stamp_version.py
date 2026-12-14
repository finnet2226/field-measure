"""Номер сборки: каждая сборка на GitHub получает свой номер (минуты от 01.01.2024 по времени коммита).
Одинаковый для сборок APK и Windows одного коммита. Пишется в pubspec.yaml (4.7.1-b123456+123456)
и в lib/version.dart, чтобы приложение отличало новую сборку той же версии."""
import pathlib, re, subprocess, time


def stamp(root: pathlib.Path) -> str:
    try:
        ct = int(subprocess.check_output(['git', 'log', '-1', '--format=%ct'], cwd=root, text=True).strip())
    except Exception:
        ct = int(time.time())
    build = max(1, (ct - 1704067200) // 60)
    pub = root / 'pubspec.yaml'
    s = pub.read_text(encoding='utf-8')
    m = re.search(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)', s, re.M)
    base = m.group(1) if m else '0.0.0'
    full = f'{base}-b{build}'
    s = re.sub(r'^version:.*$', f'version: {full}+{build}', s, count=1, flags=re.M)
    pub.write_text(s, encoding='utf-8')
    (root / 'lib' / 'version.dart').write_text(
        '/// Версия приложения (подставляется при сборке на GitHub; по ней сравниваются релизы).\n'
        f"const appVersion = '{full}';\n", encoding='utf-8')
    print('Version:', full)
    return full


if __name__ == '__main__':
    stamp(pathlib.Path(__file__).resolve().parent.parent)
