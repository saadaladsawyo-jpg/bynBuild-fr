import pathlib
import re

manifest = pathlib.Path('android/app/src/main/AndroidManifest.xml')
s = manifest.read_text(encoding='utf-8')

perms = [
    '<uses-permission android:name="android.permission.INTERNET"/>',
    '<uses-permission android:name="android.permission.READ_MEDIA_IMAGES"/>',
    '<uses-permission android:name="android.permission.READ_MEDIA_AUDIO"/>',
    '<uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32"/>',
    '<uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE" android:maxSdkVersion="29"/>',
    '<uses-permission android:name="android.permission.ACCESS_MEDIA_LOCATION"/>',
    '<uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE"/>',
    '<uses-permission android:name="android.permission.QUERY_ALL_PACKAGES"/>',
    '<uses-permission android:name="android.permission.REQUEST_DELETE_PACKAGES"/>',
]

s = re.sub(r'(<manifest[^>]*>)',
           lambda m: m.group(1) + '\n    ' + '\n    '.join(perms),
           s, count=1)
s = s.replace('<application', '<application android:requestLegacyExternalStorage="true"', 1)
s = re.sub(r'android:label="[^"]*"', 'android:label="المكافح"', s, count=1)
manifest.write_text(s, encoding='utf-8')

# رفع إصدار Kotlin لتوافق المكتبات الحديثة
for name in ('android/settings.gradle', 'android/build.gradle'):
    p = pathlib.Path(name)
    if not p.exists():
        continue
    t = p.read_text(encoding='utf-8')
    t = re.sub(r'(org\.jetbrains\.kotlin\.android"\s*version\s*")[\d.]+', r'\g<1>1.9.24', t)
    t = re.sub(r"(kotlin_version\s*=\s*')[\d.]+(')", r'\g<1>1.9.24\g<2>', t)
    p.write_text(t, encoding='utf-8')
