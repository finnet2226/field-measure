"""Дописывает разрешения и имя приложения в AndroidManifest после `flutter create`."""
import pathlib
import re

p = pathlib.Path("android/app/src/main/AndroidManifest.xml")
s = p.read_text(encoding="utf-8")

perms = [
    "android.permission.INTERNET",
    "android.permission.ACCESS_FINE_LOCATION",
    "android.permission.ACCESS_COARSE_LOCATION",
    "android.permission.FOREGROUND_SERVICE",
    "android.permission.FOREGROUND_SERVICE_LOCATION",
    "android.permission.POST_NOTIFICATIONS",
    "android.permission.WAKE_LOCK",
]
block = "".join(
    f'    <uses-permission android:name="{x}"/>\n' for x in perms if x not in s
)
s = re.sub(r"(<manifest[^>]*>\n?)", lambda m: m.group(1) + block, s, count=1)
s = re.sub(r'android:label="[^"]*"', 'android:label="Замер полей"', s, count=1)
p.write_text(s, encoding="utf-8")
print(s)
