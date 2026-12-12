"""Донастройка Android-проекта после `flutter create`:
1) разрешения и имя приложения в AndroidManifest;
2) принудительный compileSdk 36 для всех плагинов (старые плагины собраны под 34)."""
import pathlib
import re

COMPILE_SDK = 36

# ---------- AndroidManifest ----------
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
print("AndroidManifest: OK")

# ---------- compileSdk для плагинов ----------
kts = pathlib.Path("android/build.gradle.kts")
groovy = pathlib.Path("android/build.gradle")
marker = "// field_measure: force compileSdk"

if kts.exists():
    g = kts.read_text(encoding="utf-8")
    if marker not in g:
        g = f"""{marker}
subprojects {{
    afterEvaluate {{
        val ext = extensions.findByName("android")
        ext?.javaClass?.methods
            ?.firstOrNull {{ it.name == "setCompileSdk" && it.parameterCount == 1 }}
            ?.invoke(ext, {COMPILE_SDK})
        // отключаем lintVital при release-сборке (сбоит на части плагинов)
        val lint = ext?.javaClass?.methods?.firstOrNull {{ it.name == "getLint" && it.parameterCount == 0 }}?.invoke(ext)
        lint?.javaClass?.methods?.firstOrNull {{ it.name == "setCheckReleaseBuilds" && it.parameterCount == 1 }}?.invoke(lint, false)
        lint?.javaClass?.methods?.firstOrNull {{ it.name == "setAbortOnError" && it.parameterCount == 1 }}?.invoke(lint, false)
    }}
}}

""" + g
        kts.write_text(g, encoding="utf-8")
    print("build.gradle.kts: OK")
elif groovy.exists():
    g = groovy.read_text(encoding="utf-8")
    if marker not in g:
        g = f"""{marker}
subprojects {{
    afterEvaluate {{ proj ->
        def ext = proj.extensions.findByName("android")
        if (ext != null) {{
            ext.compileSdkVersion({COMPILE_SDK})
            ext.lintOptions {{ checkReleaseBuilds false; abortOnError false }}
        }}
    }}
}}

""" + g
        groovy.write_text(g, encoding="utf-8")
    print("build.gradle: OK")
else:
    print("WARNING: android/build.gradle(.kts) не найден")
