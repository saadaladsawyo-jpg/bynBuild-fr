import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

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

Future<bool> askStorage() async {
  if (await Permission.manageExternalStorage.request().isGranted) return true;
  return await Permission.storage.request().isGranted;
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

// ───────────────────────── فحص الملفات (في Isolate منفصل) ─────────────────────────

const _exeExt = <String>{'exe', 'bat', 'cmd', 'scr', 'vbs', 'jar', 'msi', 'com', 'ps1', 'sh', 'apk', 'dex'};
const _media = <String>{'jpg', 'jpeg', 'png', 'gif', 'webp', 'pdf', 'mp3', 'mp4'};
final _dbl = RegExp(
    r'\.(jpe?g|png|gif|pdf|docx?|xlsx?|pptx?|mp[34]|txt|zip|rar|heic|webp)\.(apk|exe|bat|cmd|scr|js|vbs|jar|sh|msi|com|ps1)$');

List<int> _head(File f) {
  final raf = f.openSync();
  try {
    return raf.readSync(4);
  } finally {
    raf.closeSync();
  }
}

Map<String, Object>? _checkSync(File file) {
  final path = file.path;
  final name = path.split('/').last;
  final low = name.toLowerCase();
  final dot = low.lastIndexOf('.');
  final ext = dot > 0 ? low.substring(dot + 1) : '';
  var s = 0;
  final r = <String>[];
  try {
    if (low.contains('eicar') || ext == 'com' || ext == 'txt') {
      if (file.lengthSync() <= 1024) {
        final t = String.fromCharCodes(file.readAsBytesSync());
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
      final h = _head(file);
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
  return {'name': name, 'id': path, 'score': s, 'reasons': r};
}

void _scanWorker(SendPort port) {
  var n = 0;
  void walk(Directory d) {
    List<FileSystemEntity> l;
    try {
      l = d.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final e in l) {
      if (e is Directory) {
        walk(e);
        continue;
      }
      if (e is! File) continue;
      n++;
      if (n % 300 == 0) port.send({'t': 'p', 'n': n, 'p': e.path});
      final f = _checkSync(e);
      if (f != null) port.send({'t': 'f', ...f});
    }
  }

  walk(Directory('/storage/emulated/0'));
  port.send({'t': 'done', 'n': n});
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
  Isolate? _iso;

  @override
  void dispose() {
    _iso?.kill(priority: Isolate.immediate);
    super.dispose();
  }

  void _snack(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _runFiles(Set<String> ignored) async {
    final rp = ReceivePort();
    final fin = Completer<void>();
    try {
      _iso = await Isolate.spawn(_scanWorker, rp.sendPort, onExit: rp.sendPort);
    } catch (_) {
      rp.close();
      _snack('تعذر بدء فحص الملفات');
      return;
    }
    rp.listen((dynamic m) {
      if (m == null) {
        if (!fin.isCompleted) fin.complete();
        return;
      }
      final t = m['t'];
      if (t == 'p') {
        if (mounted) {
          setState(() {
            filesCount = m['n'] as int;
            status = 'تم فحص $filesCount ملف\n${m['p']}';
          });
        }
      } else if (t == 'f') {
        final f = Finding(m['name'] as String, m['id'] as String,
            app: false, score: m['score'] as int, reasons: List<String>.from(m['reasons'] as List));
        if (!ignored.contains(f.id)) results.add(f);
      } else if (t == 'done') {
        filesCount = m['n'] as int;
        if (!fin.isCompleted) fin.complete();
      }
    });
    await fin.future;
    rp.close();
    _iso = null;
  }

  Future<void> _scan({required bool apps, required bool files}) async {
    if (busy) return;
    var doFiles = files;
    if (doFiles && !await askStorage()) {
      _snack('لازم تعطي صلاحية الوصول لكل الملفات عشان نفحصها');
      if (!apps) return;
      doFiles = false;
    }
    final ignored = (prefs.getStringList('ignored') ?? []).toSet();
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
        results.addAll(found.where((f) => !ignored.contains(f.id)));
      }
      if (doFiles && !cancel) await _runFiles(ignored);
    } catch (e) {
      _snack('صار خطأ أثناء الفحص: $e');
    }
    results.sort((a, b) => b.score.compareTo(a.score));
    if (!cancel) {
      prefs.setString('last_scan',
          '${fmtDateTime(DateTime.now())}|${results.length}|$appsCount|$filesCount');
    }
    if (mounted) {
      setState(() {
        busy = false;
        done = true;
        status = '';
      });
    }
  }

  void _stop() {
    cancel = true;
    _iso?.kill(priority: Isolate.immediate);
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

  void _ignore(Finding f) {
    final l = prefs.getStringList('ignored') ?? [];
    if (!l.contains(f.id)) l.add(f.id);
    prefs.setStringList('ignored', l);
    setState(() => results.remove(f));
    _snack('انضاف للقائمة البيضاء، ما راح يظهر بالفحص الجاي');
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
            GlassIcon(f.app ? Icons.android_rounded : Icons.insert_drive_file_rounded,
                size: 22, color: col),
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
          Wrap(spacing: 4, children: [
            if (!f.app || f.sha != null)
              TextButton.icon(
                onPressed: f.busy ? null : () => _vt(f),
                icon: f.busy
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.travel_explore_rounded, size: 18),
                label: const Text('VirusTotal'),
              ),
            TextButton.icon(
              onPressed: () => _ignore(f),
              icon: const Icon(Icons.verified_user_outlined, size: 18),
              label: const Text('تجاهل'),
            ),
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: Colors.red.shade400),
              onPressed: () => f.app ? _uninstall(f) : _delete(f),
              icon: const Icon(Icons.delete_outline_rounded, size: 18),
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
    Color col;
    final anyHigh = results.any((r) => r.level == Level.high);
    final last = (prefs.getString('last_scan') ?? '').split('|');
    if (busy) {
      title = 'جاري الفحص...';
      sub = status;
      col = g.accent;
    } else if (done && results.isEmpty) {
      title = 'جهازك نظيف';
      sub = 'تم فحص $appsCount تطبيق و $filesCount ملف وما لقينا شي مشبوه';
      col = Colors.green.shade400;
    } else if (done) {
      title = 'لقينا ${results.length} عنصر مشبوه';
      sub = 'تم فحص $appsCount تطبيق و $filesCount ملف';
      col = anyHigh ? Colors.red.shade400 : Colors.orange.shade600;
    } else {
      title = 'جاهز للفحص';
      sub = last.length == 4
          ? 'آخر فحص: ${last[0]}\nالنتيجة: ${last[1]} عنصر مشبوه'
          : 'افحص تطبيقاتك وملفاتك بضغطة وحدة';
      col = g.accent;
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 120),
      children: [
        const Text(appName, style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
        const SizedBox(height: 14),
        Glass(
          radius: 28,
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
          child: SizedBox(
            width: double.infinity,
            child: Column(children: [
              Image.asset('assets/logo.png', width: 130, height: 130, cacheWidth: 390),
              const SizedBox(height: 14),
              Text(title,
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: col)),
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
          GlassButton('إيقاف الفحص', Icons.stop_circle_rounded, _stop, color: Colors.red.shade400)
        else ...[
          GlassButton('فحص شامل (تطبيقات + ملفات)', Icons.radar_rounded,
              () => _scan(apps: true, files: true)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
                child: GlassButton(
                    'التطبيقات', Icons.apps_rounded, () => _scan(apps: true, files: false))),
            const SizedBox(width: 10),
            Expanded(
                child: GlassButton(
                    'الملفات', Icons.folder_open_rounded, () => _scan(apps: false, files: true))),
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
        const SizedBox(height: 18),
        Center(
          child: Text('© سعد حمود',
              style: TextStyle(fontSize: 11.5, color: dim, fontWeight: FontWeight.w600)),
        ),
      ],
    );
  }
}
