"""Донастройка Android-проекта после `flutter create`:
1) разрешения и имя приложения в AndroidManifest;
2) принудительный compileSdk 36 для всех плагинов (старые плагины собраны под 34);
3) свой MainActivity (Bluetooth GPS, сигнал, вход по отпечатку);
4) иконка приложения и заставка."""
import pathlib
import re
import shutil

COMPILE_SDK = 36

# ---------- номер сборки ----------
import stamp_version
stamp_version.stamp(pathlib.Path(".").resolve())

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
    "android.permission.BLUETOOTH_CONNECT",
    "android.permission.BLUETOOTH_SCAN",
    "android.permission.USE_BIOMETRIC",
    "android.permission.VIBRATE",
    "android.permission.REQUEST_INSTALL_PACKAGES",
    "android.permission.ACCESS_NETWORK_STATE",
]
legacy_bt = [
    "android.permission.BLUETOOTH",
    "android.permission.BLUETOOTH_ADMIN",
]
block = "".join(
    f'    <uses-permission android:name="{x}"/>\n' for x in perms if f'"{x}"' not in s
) + "".join(
    f'    <uses-permission android:name="{x}" android:maxSdkVersion="30"/>\n' for x in legacy_bt if f'"{x}"' not in s
)
s = re.sub(r"(<manifest[^>]*>\n?)", lambda m: m.group(1) + block, s, count=1)
s = re.sub(r'android:label="[^"]*"', 'android:label="Замер полей"', s, count=1)
# FileProvider для установки обновлений (класс объявлен в MainActivity.kt)
_kt = list(pathlib.Path("android/app/src/main").rglob("MainActivity.kt"))
_m = re.search(r"^package\s+([\w.]+)", _kt[0].read_text(encoding="utf-8"), re.M) if _kt else None
_pkg = _m.group(1) if _m else "kz.fieldmeasure.field_measure"
if "fm_update" not in s:
    provider = (
        f'        <provider android:name="{_pkg}.UpdateFileProvider"\n'
        '            android:authorities="${applicationId}.fm_update"\n'
        '            android:exported="false" android:grantUriPermissions="true">\n'
        '            <meta-data android:name="android.support.FILE_PROVIDER_PATHS" android:resource="@xml/fm_update_paths"/>\n'
        '        </provider>\n'
    )
    s = s.replace("</application>", provider + "    </application>", 1)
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

# ---------- MainActivity ----------
kt = list(pathlib.Path("android/app/src/main").rglob("MainActivity.kt"))
if kt:
    old = kt[0].read_text(encoding="utf-8")
    m = re.search(r"^package\s+([\w.]+)", old, re.M)
    pkg = m.group(1) if m else "kz.fieldmeasure.field_measure"
    tpl = pathlib.Path("tool/MainActivity.kt").read_text(encoding="utf-8")
    kt[0].write_text(tpl.replace("PACKAGE_NAME", pkg), encoding="utf-8")
    print("MainActivity:", pkg)
else:
    print("WARNING: MainActivity.kt не найден")

# ---------- иконка и заставка ----------
res = pathlib.Path("android/app/src/main/res")
for src in pathlib.Path("tool/android_res").rglob("*"):
    if src.is_file():
        dst = res / src.relative_to("tool/android_res")
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dst)
print("Ресурсы: OK")

# ---------- androidx.core для FileProvider (обновление приложения) ----------
app_kts0 = pathlib.Path("android/app/build.gradle.kts")
app_groovy0 = pathlib.Path("android/app/build.gradle")
if app_kts0.exists():
    g = app_kts0.read_text(encoding="utf-8")
    if "androidx.core:core" not in g:
        g += '\ndependencies {\n    implementation("androidx.core:core:1.13.1")\n}\n'
        app_kts0.write_text(g, encoding="utf-8")
elif app_groovy0.exists():
    g = app_groovy0.read_text(encoding="utf-8")
    if "androidx.core:core" not in g:
        g += "\ndependencies {\n    implementation 'androidx.core:core:1.13.1'\n}\n"
        app_groovy0.write_text(g, encoding="utf-8")
print("androidx.core: OK")

# ---------- подпись своим ключом (если сборка положила android/key.properties) ----------
app_kts = pathlib.Path("android/app/build.gradle.kts")
app_groovy = pathlib.Path("android/app/build.gradle")
if pathlib.Path("android/key.properties").exists():
    if app_kts.exists():
        g = app_kts.read_text(encoding="utf-8")
        if "field_measure_signing" not in g:
            block = """    // field_measure_signing
    signingConfigs {
        create("release") {
            val kp = rootProject.file("key.properties").readLines().filter { "=" in it }
                .associate { it.substringBefore("=").trim() to it.substringAfter("=").trim() }
            storeFile = file(kp["storeFile"]!!)
            storePassword = kp["storePassword"]
            keyAlias = kp["keyAlias"]
            keyPassword = kp["keyPassword"]
        }
    }

    buildTypes {"""
            g = g.replace("    buildTypes {", block, 1)
            g = re.sub(r'signingConfig\s*=\s*signingConfigs\.getByName\("debug"\)',
                       'signingConfig = signingConfigs.getByName("release")', g)
            app_kts.write_text(g, encoding="utf-8")
        print("Подпись: свой ключ (kts)")
    elif app_groovy.exists():
        g = app_groovy.read_text(encoding="utf-8")
        if "field_measure_signing" not in g:
            block = """    // field_measure_signing
    signingConfigs {
        release {
            def kp = new Properties()
            kp.load(new FileInputStream(rootProject.file("key.properties")))
            storeFile file(kp["storeFile"])
            storePassword kp["storePassword"]
            keyAlias kp["keyAlias"]
            keyPassword kp["keyPassword"]
        }
    }

    buildTypes {"""
            g = g.replace("    buildTypes {", block, 1)
            g = g.replace("signingConfig signingConfigs.debug", "signingConfig signingConfigs.release")
            app_groovy.write_text(g, encoding="utf-8")
        print("Подпись: свой ключ (groovy)")
else:
    print("Подпись: отладочный ключ (секрет KEYSTORE_BASE64 не задан)")
