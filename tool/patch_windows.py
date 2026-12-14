"""Донастройка Windows-версии после `flutter create --platforms=windows`:
иконка с трактором, заголовок окна «Замер полей», название программы."""
import pathlib, re, shutil

root = pathlib.Path(__file__).resolve().parent.parent
win = root / 'windows' / 'runner'

# Иконка
shutil.copy(root / 'tool' / 'windows' / 'app_icon.ico', win / 'resources' / 'app_icon.ico')

# Заголовок окна (кириллица через \u, чтобы не зависеть от кодировки компилятора) и размер окна
main = win / 'main.cpp'
s = main.read_text(encoding='utf-8')
title = ''.join('\\u%04x' % ord(c) if ord(c) > 127 else c for c in 'Замер полей')
s = re.sub(r'window\.Create\(L"[^"]*"', lambda m: f'window.Create(L"{title}"', s)
s = s.replace('Win32Window::Size size(1280, 720);', 'Win32Window::Size size(1360, 860);')
main.write_text(s, encoding='utf-8')

# Свойства файла .exe
rc = win / 'Runner.rc'
r = rc.read_text(encoding='utf-8', errors='ignore')
r = re.sub(r'VALUE "FileDescription", "[^"]*"', 'VALUE "FileDescription", "Field Measure"', r)
r = re.sub(r'VALUE "ProductName", "[^"]*"', 'VALUE "ProductName", "Field Measure"', r)
r = re.sub(r'VALUE "CompanyName", "[^"]*"', 'VALUE "CompanyName", "KFH Osenov"', r)
rc.write_text(r, encoding='utf-8')
print('Windows настроен')
