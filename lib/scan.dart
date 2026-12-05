import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';

import 'main.dart';

const ch = MethodChannel('shield/native');

enum Level { safe, medium, high }

class Finding {
  Finding(this.name, this.id, {required this.app, required this.score, required this.reasons, this.sha});
  final String name, id;
  final bool app;
  int score;
  final List<String> reasons;
  String? sha, vt;
  bool busy = false;
  Level get level => score >= 7 ? Level.high : (score >= 4 ? Level.medium : Level.safe);
}

// ───────────────────────── فحص التطبيقات ─────────────────────────

const _trusted = <String>{
  'com.android.vending',
  'com.sec.android.app.samsungapps',
  'com.huawei.appmarket',
  'com.xiaomi.mipicks',
  'com.xiaomi.market',
  'com.heytap.market',
  'com.oppo.market',
  'com.vivo.appstore',
  'com.amazon.venezia',
};

const _sms = <String>{'READ_SMS', 'RECEIVE_SMS', 'SEND_SMS', 'RECEIVE_MMS', 'RECEIVE_WAP_PUSH'};

Finding? rateApp(Map m) {
  final pkg = m['package'] as String;
  if (pkg == 'com.shield.shield_app') return null;
  final perms = (m['perms'] as List).map((e) => e.toString().split('.').last).toSet();
  var s = 0;
  final r = <String>[];
  void add(int p, String t) {
    s += p;
    r.add(t);
  }

  if (m['accessibility'] == true) add(4, 'يستخدم خدمة إمكانية الوصول (يقدر يراقب الشاشة ويتحكم فيها)');
  if (m['admin'] == true) add(3, 'مسجل كمسؤول جهاز (يصعّب حذفه)');
  if (m['notif'] == true) add(2, 'يقرأ إشعاراتك');
  if (perms.contains('SYSTEM_ALERT_WINDOW')) add(2, 'يرسم فوق التطبيقات الثانية');
  if (perms.any((p) => _sms.contains(p))) add(3, 'يطلب صلاحيات الرسائل SMS');
  if (perms.contains('READ_CALL_LOG')) add(2, 'يقرأ سجل المكالمات');
  if (perms.contains('REQUEST_INSTALL_PACKAGES')) add(2, 'يقدر يثبت تطبيقات ثانية');
  if (perms.contains('MANAGE_EXTERNAL_STORAGE')) add(1, 'وصول كامل لكل الملفات');
  if (perms.contains('RECORD_AUDIO')) add(1, 'يستخدم المايك');
  if (perms.contains('READ_CONTACTS')) add(1, 'يقرأ جهات الاتصال');
  if (perms.contains('ACCESS_BACKGROUND_LOCATION')) add(1, 'يتتبع الموقع بالخلفية');
  final inst = m['installer'] as String?;
  if (inst == null || !_trusted.contains(inst)) add(2, 'غير مثبت من متجر معروف');

  return Finding(m['name'] as String, pkg,
      app: true, score: s, reasons: r, sha: m['sha'] as String?);
}

Future<(int, List<Finding>)> scanApps() async {
  final raw = await ch.invokeListMethod<Map>('getApps') ?? <Map>[];
  final out = <Finding>[];
  var n = 0;
  for (final m in raw) {
    if (m['system'] == true) continue;
    n++;
    final f = rateApp(m);
    if (f != null && f.score >= 4) out.add(f);
  }
  return (n, out);
}

// ───────────────────────── فحص الملفات ─────────────────────────

const _exeExt = <String>{'exe', 'bat', 'cmd', 'scr', 'vbs', 'jar', 'msi', 'com', 'ps1', 'sh', 'apk', 'dex'};
const _media = <String>{'jpg', 'jpeg', 'png', 'gif', 'webp', 'pdf', 'mp3', 'mp4'};
final _dbl = RegExp(
    r'\.(jpe?g|png|gif|pdf|docx?|xlsx?|pptx?|mp[34]|txt|zip|rar|heic|webp)\.(apk|exe|bat|cmd|scr|js|vbs|jar|sh|msi|com|ps1)$');

Future<List<int>> _head(File f, int n) async {
  final raf = await f.open();
  try {
    return await raf.read(n);
  } finally {
    await raf.close();
  }
}

Future<Finding?> _checkFile(File file) async {
  final path = file.path;
  final name = path.split('/').last;
  final low = name.toLowerCase();
  final dot = low.lastIndexOf('.');
  final ext = dot > 0 ? low.substring(dot + 1) : '';
  var s = 0;
  final r = <String>[];
  try {
    if (low.contains('eicar') || ext == 'com' || ext == 'txt') {
      if (await file.length() <= 1024) {
        final t = String.fromCharCodes(await file.readAsBytes());
        if (t.contains('EICAR-STANDARD-ANTIVIRUS-TEST-FILE')) {
          s += 10;
          r.add('ملف اختبار EICAR (ملف تجريبي تتعرف عليه برامج الحماية)');
        }
      }
    }
    if (_dbl.hasMatch(low)) {
      s += 8;
      r.add('امتداد مزدوج مخادع (يبين كملف عادي وهو برنامج)');
    } else if (_exeExt.contains(ext)) {
      s += 4;
      r.add(ext == 'apk'
          ? 'ملف تثبيت APK، تأكد إنه من مصدر موثوق'
          : 'ملف قابل للتنفيذ وما له استخدام عادي على الجوال');
    }
    if (_media.contains(ext)) {
      final h = await _head(file, 4);
      if (h.length >= 2 && h[0] == 0x4D && h[1] == 0x5A) {
        s += 8;
        r.add('ملف تنفيذي (Windows) متخفي بامتداد ملف عادي');
      } else if (h.length >= 4 && h[0] == 0x7F && h[1] == 0x45 && h[2] == 0x4C && h[3] == 0x46) {
        s += 8;
        r.add('ملف تنفيذي (ELF) متخفي بامتداد ملف عادي');
      }
    }
  } catch (_) {}
  if (s < 4) return null;
  return Finding(name, path, app: false, score: s, reasons: r);
}

Future<void> scanFiles({
  required bool Function() cancelled,
  required void Function(int, String) onProgress,
  required void Function(Finding) onFound,
}) async {
  final root = Directory('/storage/emulated/0');
  if (!await root.exists()) throw 'تعذر الوصول إلى التخزين';
  var n = 0;
  await for (final e in root.list(recursive: true, followLinks: false).handleError((_) {})) {
    if (cancelled()) break;
    if (e is! File) continue;
    n++;
    if (n % 40 == 0) onProgress(n, e.path);
    final f = await _checkFile(e);
    if (f != null) onFound(f);
  }
  onProgress(n, '');
}

// ───────────────────────── VirusTotal ─────────────────────────

Future<String> sha256File(String path) async {
  final d = await sha256.bind(File(path).openRead()).first;
  return d.toString();
}

Future<(String, bool)> vtLookup(String hash, String key) async {
  final r = await http
      .get(Uri.parse('https://www.virustotal.com/api/v3/files/$hash'), headers: {'x-apikey': key})
      .timeout(const Duration(seconds: 25));
  if (r.statusCode == 404) return ('غير معروف عند VirusTotal (ما انرفع قبل)', false);
  if (r.statusCode == 401 || r.statusCode == 403) return ('مفتاح VirusTotal غير صحيح', false);
  if (r.statusCode == 429) return ('وصلت حد الطلبات، جرب بعد دقيقة', false);
  if (r.statusCode != 200) return ('خطأ من VirusTotal (${r.statusCode})', false);
  final j = jsonDecode(r.body) as Map;
  final st = j['data']['attributes']['last_analysis_stats'] as Map;
  int v(String k) => (st[k] as num?)?.toInt() ?? 0;
  final mal = v('malicious');
  final total = mal + v('suspicious') + v('harmless') + v('undetected');
  if (mal > 0) return ('⚠️ $mal محرك من $total يكتشفه كفيروس', true);
  return ('نظيف حسب $total محرك', false);
}

// ───────────────────────── الواجهة ─────────────────────────

class ScanPage extends StatefulWidget {
  const ScanPage({super.key});
  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  bool busy = false, cancel = false, done = false;
  String status = '';
  int appsCount = 0, filesCount = 0;
  final results = <Finding>[];

  void _snack(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t)));
  }

  Future<bool> _perm() async {
    if (await Permission.manageExternalStorage.request().isGranted) return true;
    return await Permission.storage.request().isGranted;
  }

  Future<void> _scan({required bool apps, required bool files}) async {
    if (busy) return;
    var doFiles = files;
    if (doFiles && !await _perm()) {
      _snack('لازم تعطي صلاحية الوصول لكل الملفات عشان نفحصها');
      if (!apps) return;
      doFiles = false;
    }
    setState(() {
      busy = true;
      cancel = false;
      done = false;
      results.clear();
      appsCount = 0;
      filesCount = 0;
      status = 'جاري التحضير...';
    });
    try {
      if (apps) {
        setState(() => status = 'جاري فحص التطبيقات...');
        final (n, found) = await scanApps();
        appsCount = n;
        results.addAll(found);
      }
      if (doFiles && !cancel) {
        await scanFiles(
          cancelled: () => cancel,
          onProgress: (n, p) {
            if (!mounted) return;
            setState(() {
              filesCount = n;
              status = p.isEmpty ? 'تم فحص $n ملف' : 'تم فحص $n ملف\n$p';
            });
          },
          onFound: results.add,
        );
      }
    } catch (e) {
      _snack('صار خطأ أثناء الفحص: $e');
    }
    results.sort((a, b) => b.score.compareTo(a.score));
    if (mounted) {
      setState(() {
        busy = false;
        done = true;
        status = '';
      });
    }
  }

  Future<void> _vt(Finding f) async {
    final key = prefs.getString('vt_key') ?? '';
    if (key.isEmpty) {
      _snack('ضيف مفتاح VirusTotal من الإعدادات أولًا');
      return;
    }
    setState(() => f.busy = true);
    try {
      f.sha ??= await sha256File(f.id);
      try {
        final r = await vtLookup(f.sha!, key);
        f.vt = r.$1;
        if (r.$2) f.score = 10;
      } catch (_) {
        f.vt = 'تعذر الاتصال بـ VirusTotal، تأكد من الإنترنت';
      }
    } catch (_) {
      f.vt = 'تعذر قراءة الملف';
    }
    if (mounted) setState(() => f.busy = false);
  }

  Future<void> _delete(Finding f) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('حذف الملف'),
        content: Text('راح يتحذف نهائيًا:\n${f.name}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('احذف')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await File(f.id).delete();
      if (mounted) setState(() => results.remove(f));
    } catch (e) {
      _snack('تعذر حذف الملف: $e');
    }
  }

  Future<void> _uninstall(Finding f) async {
    try {
      await ch.invokeMethod('uninstall', {'package': f.id});
      _snack('أكمل الإزالة من النافذة اللي ظهرت');
    } catch (e) {
      _snack('تعذر فتح نافذة الإزالة');
    }
  }

  Widget _card(Finding f) {
    final dim = Theme.of(context).colorScheme.onSurface.withOpacity(.7);
    final col = f.level == Level.high ? Colors.red.shade400 : Colors.orange.shade600;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Glass(
        radius: 20,
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            GlassIcon(f.app ? Icons.android : Icons.insert_drive_file_outlined, size: 22, color: col),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(f.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                Text(f.level == Level.high ? 'خطر عالي' : 'مشبوه',
                    style: TextStyle(color: col, fontSize: 12, fontWeight: FontWeight.bold)),
              ]),
            ),
          ]),
          const SizedBox(height: 8),
          Text(f.id,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textDirection: TextDirection.ltr,
              style: TextStyle(fontSize: 11, color: dim)),
          const SizedBox(height: 4),
          for (final r in f.reasons) Text('• $r', style: TextStyle(fontSize: 12.5, color: dim)),
          if (f.vt != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(f.vt!, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            ),
          const SizedBox(height: 4),
          Row(children: [
            if (!f.app || f.sha != null)
              TextButton.icon(
                onPressed: f.busy ? null : () => _vt(f),
                icon: f.busy
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.travel_explore, size: 18),
                label: const Text('VirusTotal'),
              ),
            const Spacer(),
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: Colors.red.shade400),
              onPressed: () => f.app ? _uninstall(f) : _delete(f),
              icon: const Icon(Icons.delete_outline, size: 18),
              label: Text(f.app ? 'إزالة' : 'حذف'),
            ),
          ]),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final g = Gx.of(context);
    final dim = Theme.of(context).colorScheme.onSurface.withOpacity(.7);
    String title, sub;
    IconData icon;
    Color col;
    final anyHigh = results.any((r) => r.level == Level.high);
    if (busy) {
      title = 'جاري الفحص...';
      sub = status;
      icon = Icons.radar;
      col = g.accent;
    } else if (done && results.isEmpty) {
      title = 'جهازك نظيف';
      sub = 'تم فحص $appsCount تطبيق و $filesCount ملف وما لقينا شي مشبوه';
      icon = Icons.verified_user_outlined;
      col = Colors.green.shade400;
    } else if (done) {
      title = 'لقينا ${results.length} عنصر مشبوه';
      sub = 'تم فحص $appsCount تطبيق و $filesCount ملف';
      icon = Icons.gpp_maybe_outlined;
      col = anyHigh ? Colors.red.shade400 : Colors.orange.shade600;
    } else {
      title = 'جاهز للفحص';
      sub = 'افحص تطبيقاتك وملفاتك بضغطة وحدة';
      icon = Icons.shield_outlined;
      col = g.accent;
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 120),
      children: [
        const Header('درع الحماية', Icons.shield_outlined),
        const SizedBox(height: 14),
        Glass(
          radius: 28,
          padding: const EdgeInsets.all(22),
          child: SizedBox(
            width: double.infinity,
            child: Column(children: [
              GlassIcon(icon, size: 54, color: col),
              const SizedBox(height: 12),
              Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Text(sub,
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: dim)),
              if (busy)
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(color: col, minHeight: 6),
                  ),
                ),
            ]),
          ),
        ),
        const SizedBox(height: 12),
        if (busy)
          GlassButton('إيقاف الفحص', Icons.stop_circle_outlined, () => cancel = true,
              color: Colors.red.shade400)
        else ...[
          GlassButton('فحص شامل (تطبيقات + ملفات)', Icons.radar,
              () => _scan(apps: true, files: true)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
                child: GlassButton('التطبيقات', Icons.apps, () => _scan(apps: true, files: false))),
            const SizedBox(width: 10),
            Expanded(
                child: GlassButton(
                    'الملفات', Icons.folder_open, () => _scan(apps: false, files: true))),
          ]),
        ],
        const SizedBox(height: 10),
        Text(
          'الفحص يعتمد على تحليل الصلاحيات والسلوك وكشف الملفات المتنكرة، '
          'ومطابقة VirusTotal اختيارية (تحتاج مفتاحك من الإعدادات).',
          style: TextStyle(fontSize: 11.5, color: dim),
        ),
        const SizedBox(height: 14),
        ...results.map(_card),
      ],
    );
  }
}
