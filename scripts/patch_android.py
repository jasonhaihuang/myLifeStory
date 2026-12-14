"""CI 里 flutter create 生成安卓工程后，补上权限、App 名称和最低版本。"""
import pathlib
import re

manifest = pathlib.Path("android/app/src/main/AndroidManifest.xml")
m = manifest.read_text(encoding="utf-8")
perms = (
    '    <uses-permission android:name="android.permission.INTERNET"/>\n'
    '    <uses-permission android:name="android.permission.RECORD_AUDIO"/>\n'
)
if "RECORD_AUDIO" not in m:
    m = m.replace("    <application", perms + "    <application", 1)
m = re.sub(r'android:label="[^"]*"', 'android:label="人生故事"', m, count=1)
if "usesCleartextTraffic" not in m:
    m = m.replace("<application", '<application\n        android:usesCleartextTraffic="true"', 1)
if "TTS_SERVICE" not in m:
    m = m.replace(
        "</manifest>",
        '    <queries>\n        <intent>\n            <action android:name="android.intent.action.TTS_SERVICE"/>\n'
        "        </intent>\n    </queries>\n</manifest>",
    )
manifest.write_text(m, encoding="utf-8")

for name in ("build.gradle.kts", "build.gradle"):
    g = pathlib.Path("android/app") / name
    if g.exists():
        t = g.read_text(encoding="utf-8")
        t = t.replace("minSdk = flutter.minSdkVersion", "minSdk = 24")
        t = t.replace("minSdkVersion flutter.minSdkVersion", "minSdkVersion 24")
        g.write_text(t, encoding="utf-8")
print("android project patched")
