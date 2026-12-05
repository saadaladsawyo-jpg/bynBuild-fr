import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/material.dart';

import 'main.dart';
import 'scan.dart';

class Cat {
  const Cat(this.key, this.label, this.icon, this.safe, this.hint);
  final String key, label, hint;
  final IconData icon;
  final bool safe;
}

const cats = <Cat>[
  Cat('cache', 'كاش ومؤقتة', Icons.auto_delete_rounded, true,
      'ملفات مؤقتة وكاش تنعاد تلقائيًا، آمن حذفها'),
  Cat('leftover', 'بقايا تطبيقات', Icons.layers_clear_rounded, true,
      'مجلدات تطبيقات انحذفت وبقيت بياناتها'),
  Cat('apk', 'ملفات APK', Icons.android_rounded, true,
      'ملفات تثبيت قديمة، غالبًا ما تحتاجها بعد التثبيت'),
  Cat('hidden', 'ملفات مخفية كبيرة', Icons.visibility_off_rounded, false,
      'ملفات عميقة ومخفية تاخذ مساحة، راجعها قبل الحذف'),
  Cat('big', 'ملفات كبيرة', Icons.storage_rounded, false,
      'ملفات كبيرة (فيديوهات، تحميلات...)، راجعها قبل الحذف'),
];

Cat catOf(String k) => cats.firstWhere((c) => c.key == k);

class Item {
  Item(this.cat, this.path, this.size, this.isDir, this.mod);
  final String cat, path;
  final int size;
  final bool isDir;
  final int mod;
  String get name => path.split('/').where((e) => e.isNotEmpty).last;
}

// ───────────────────────── المحلل (Isolate) ─────────────────────────

const _cacheDirs = <String>{
  'cache', '.cache', '.thumbnails', '.tmp', 'tmp', 'temp', '.temp', 'code_cache', 'lost.dir',
};
const _tmpExt = <String>{'tmp', 'temp', 'log', 'bak', 'old', 'cache', 'crdownload', 'part'};
final _pkg = RegExp(r'^[a-z][a-z0-9_]*(\.[a-zA-Z0-9_]+)+$');
const _root = '/storage/emulated/0';

int _dirSize(Directory d) {
  var s = 0;
  try {
    for (final e in d.listSync(recursive: true, followLinks: false)) {
      if (e is File) {
        try {
          s += e.lengthSync();
        } catch (_) {}
      }
    }
  } catch (_) {}
  return s;
}

int _modOf(FileSystemEntity e) {
  try {
    return e.statSync().modified.millisecondsSinceEpoch;
  } catch (_) {
    return 0;
  }
}

void _analyze(List a) {
  final port = a[0] as SendPort;
  final big = a[1] as int;
  final pkgs = (a[2] as List).cast<String>().toSet();
  var n = 0;

  void report(String cat, FileSystemEntity e, int size, bool dir) {
    port.send({'t': 'i', 'c': cat, 'p': e.path, 's': size, 'd': dir, 'm': _modOf(e)});
  }

  bool leftover(String parent, String name) {
    if (!_pkg.hasMatch(name) || pkgs.contains(name)) return false;
    if (parent == '$_root/Android/data' ||
        parent == '$_root/Android/media' ||
        parent == '$_root/Android/obb') {
      return true;
    }
    return false;
  }

  void walk(Directory d, bool hidden) {
    List<FileSystemEntity> l;
    try {
      l = d.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final e in l) {
      final name = e.path.split('/').last;
      final low = name.toLowerCase();
      if (e is Directory) {
        if (_cacheDirs.contains(low)) {
          final s = _dirSize(e);
          if (s > 0) report('cache', e, s, true);
          continue;
        }
        if (leftover(d.path, name)) {
          final s = _dirSize(e);
          if (s > 0) report('leftover', e, s, true);
          continue;
        }
        walk(e, hidden || name.startsWith('.'));
        continue;
      }
      if (e is! File) continue;
      n++;
      if (n % 300 == 0) port.send({'t': 'p', 'n': n});
      int size;
      try {
        size = e.lengthSync();
      } catch (_) {
        continue;
      }
      final dot = low.lastIndexOf('.');
      final ext = dot > 0 ? low.substring(dot + 1) : '';
      if ((_tmpExt.contains(ext) || low.startsWith('.thumbdata')) && size >= 100 * 1024) {
        report('cache', e, size, false);
      } else if (ext == 'apk') {
        if (size > 0) report('apk', e, size, false);
      } else if ((hidden || name.startsWith('.')) && low != '.nomedia' && size >= 5 * 1024 * 1024) {
        report('hidden', e, size, false);
      } else if (size >= big) {
        report('big', e, size, false);
      }
    }
  }

  walk(Directory(_root), false);
  port.send({'t': 'done', 'n': n});
}

// ───────────────────────── الواجهة ─────────────────────────

class CleanerPage extends StatefulWidget {
  const CleanerPage({super.key});
  @override
  State<CleanerPage> createState() => _CleanerState();
}

class _CleanerState extends State<CleanerPage> {
  final items = <Item>[];
  final sel = <String>{};
  String filter = 'all';
  bool busy = false, done = false;
  int scanned = 0;
  int total = 0, free = 0;
  Isolate? _iso;

  @override
  void initState() {
    super.initState();
    _storage();
  }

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

  Future<void> _storage() async {
    try {
      final m = await ch.invokeMapMethod<String, dynamic>('storage');
      if (m != null && mounted) {
        setState(() {
          total = (m['total'] as num).toInt();
          free = (m['free'] as num).toInt();
        });
      }
    } catch (_) {}
  }

  Future<void> _start() async {
    if (busy) return;
    if (!await askStorage()) {
      _snack('لازم تعطي صلاحية الوصول لكل الملفات عشان نحلل التخزين');
      return;
    }
    List<String> pkgs = [];
    try {
      final raw = await ch.invokeListMethod<String>('packages');
      pkgs = raw ?? [];
    } catch (_) {}
    setState(() {
      busy = true;
      done = false;
      items.clear();
      sel.clear();
      scanned = 0;
      filter = 'all';
    });
    final rp = ReceivePort();
    final fin = Completer<void>();
    try {
      _iso = await Isolate.spawn(_analyze, [rp.sendPort, bigMb * 1024 * 1024, pkgs],
          onExit: rp.sendPort);
    } catch (_) {
      rp.close();
      setState(() => busy = false);
      _snack('تعذر بدء التحليل');
      return;
    }
    rp.listen((dynamic m) {
      if (m == null) {
        if (!fin.isCompleted) fin.complete();
        return;
      }
      final t = m['t'];
      if (t == 'p') {
        if (mounted) setState(() => scanned = m['n'] as int);
      } else if (t == 'i') {
        items.add(Item(m['c'] as String, m['p'] as String, m['s'] as int, m['d'] as bool, m['m'] as int));
      } else if (t == 'done') {
        scanned = m['n'] as int;
        if (!fin.isCompleted) fin.complete();
      }
    });
    await fin.future;
    rp.close();
    _iso = null;
    items.sort((a, b) => b.size.compareTo(a.size));
    await _storage();
    if (mounted) {
      setState(() {
        busy = false;
        done = true;
      });
    }
  }

  void _stop() {
    _iso?.kill(priority: Isolate.immediate);
  }

  List<Item> get _shown => filter == 'all' ? items : items.where((i) => i.cat == filter).toList();
  int _sum(Iterable<Item> l) => l.fold(0, (a, b) => a + b.size);
  List<Item> get _selected => items.where((i) => sel.contains(i.path)).toList();

  void _selectSafe() {
    setState(() {
      for (final i in items) {
        if (catOf(i.cat).safe) sel.add(i.path);
      }
    });
  }

  Future<void> _deleteSelected() async {
    final t = _selected;
    if (t.isEmpty) return;
    final hasRisky = t.any((i) => !catOf(i.cat).safe);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('تأكيد الحذف'),
        content: Text('راح يتحذف ${t.length} عنصر (${fmtSize(_sum(t))}) نهائيًا.'
            '${hasRisky ? '\n\nفيه ملفات كبيرة أو مخفية، تأكد إنك ما تحتاجها.' : ''}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('احذف')),
        ],
      ),
    );
    if (ok != true) return;
    var okCount = 0, freed = 0, fail = 0;
    for (final i in t) {
      try {
        if (i.isDir) {
          await Directory(i.path).delete(recursive: true);
        } else {
          await File(i.path).delete();
        }
        okCount++;
        freed += i.size;
        items.remove(i);
        sel.remove(i.path);
      } catch (_) {
        fail++;
      }
    }
    await _storage();
    if (mounted) setState(() {});
    _snack(fail == 0
        ? 'تم حذف $okCount عنصر وتحرير ${fmtSize(freed)}'
        : 'تم حذف $okCount وتعذر حذف $fail (ربما محمية)');
  }

  Widget _storageCard() {
    final g = Gx.of(context);
    final dim = Theme.of(context).colorScheme.onSurface.withOpacity(.7);
    final used = total - free;
    final p = total == 0 ? 0.0 : (used / total).clamp(0.0, 1.0);
    return Glass(
      radius: 26,
      padding: const EdgeInsets.all(18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const GlassIcon(Icons.sd_storage_rounded, size: 22),
          const SizedBox(width: 12),
          const Expanded(
            child: Text('مساحة التخزين',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ),
          if (total > 0)
            Text('${(p * 100).round()}%',
                style: TextStyle(fontWeight: FontWeight.bold, color: g.accent)),
        ]),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: LinearProgressIndicator(value: total == 0 ? null : p, minHeight: 10),
        ),
        const SizedBox(height: 8),
        Text(
          total == 0
              ? 'جاري قراءة المساحة...'
              : 'مستخدم ${fmtSize(used)} من ${fmtSize(total)} • متبقي ${fmtSize(free)}',
          style: TextStyle(fontSize: 12.5, color: dim),
        ),
      ]),
    );
  }

  Widget _chips() {
    final entries = <(String, String)>[('all', 'الكل (${items.length})')];
    for (final c in cats) {
      final n = items.where((i) => i.cat == c.key).length;
      if (n > 0) entries.add((c.key, '${c.label} ($n)'));
    }
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: entries.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) => Choice(entries[i].$2, filter == entries[i].$1, () {
          setState(() => filter = entries[i].$1);
        }),
      ),
    );
  }

  Widget _tile(Item it) {
    final g = Gx.of(context);
    final dim = Theme.of(context).colorScheme.onSurface.withOpacity(.7);
    final c = catOf(it.cat);
    final s = sel.contains(it.path);
    final tag = c.safe ? Colors.green.shade500 : Colors.orange.shade600;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Glass(
        radius: 18,
        padding: const EdgeInsets.all(10),
        onTap: () => setState(() => s ? sel.remove(it.path) : sel.add(it.path)),
        child: Row(children: [
          GlassIcon(it.isDir ? Icons.folder_rounded : c.icon, size: 20, color: tag),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(it.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5)),
              const SizedBox(height: 2),
              Text(it.path.replaceFirst('$_root/', ''),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textDirection: TextDirection.ltr,
                  style: TextStyle(fontSize: 10.5, color: dim)),
              const SizedBox(height: 3),
              Text(
                '${c.label} • ${c.safe ? 'آمن للحذف' : 'راجع قبل الحذف'}'
                '${it.mod > 0 ? ' • ${fmtDate(DateTime.fromMillisecondsSinceEpoch(it.mod))}' : ''}',
                style: TextStyle(fontSize: 11, color: tag, fontWeight: FontWeight.w600),
              ),
            ]),
          ),
          const SizedBox(width: 8),
          Column(children: [
            Text(fmtSize(it.size), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            const SizedBox(height: 4),
            Icon(s ? Icons.check_circle_rounded : Icons.circle_outlined,
                color: s ? g.accent : dim, size: 22),
          ]),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dim = Theme.of(context).colorScheme.onSurface.withOpacity(.7);
    final shown = _shown;
    final selected = _selected;
    final reclaim = _sum(items);

    return Stack(children: [
      CustomScrollView(slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, selected.isEmpty ? 120 : 190),
          sliver: SliverList(
            delegate: SliverChildListDelegate([
              const Header('تنظيف التخزين', Icons.cleaning_services_rounded),
              const SizedBox(height: 14),
              _storageCard(),
              const SizedBox(height: 12),
              if (busy) ...[
                Glass(
                  radius: 20,
                  child: Column(children: [
                    Row(children: [
                      const SizedBox(
                          width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text('جاري تحليل التخزين... فُحص $scanned ملف • وُجد ${items.length} عنصر',
                            style: const TextStyle(fontSize: 13)),
                      ),
                    ]),
                  ]),
                ),
                const SizedBox(height: 10),
                GlassButton('إيقاف', Icons.stop_circle_rounded, _stop, color: Colors.red.shade400),
              ] else
                GlassButton(done ? 'إعادة التحليل' : 'ابدأ تحليل التخزين', Icons.travel_explore_rounded,
                    _start),
              const SizedBox(height: 8),
              Text(
                'يبحث عن الكاش والملفات المؤقتة، بقايا التطبيقات المحذوفة، ملفات APK القديمة، '
                'والملفات الكبيرة أو المخفية (الحد الحالي ${fmtSize(bigMb * 1024 * 1024)} ويتغير من الإعدادات). '
                'ما يتحذف شي إلا بعد موافقتك.',
                style: TextStyle(fontSize: 11.5, color: dim, height: 1.45),
              ),
              if (done && items.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 24),
                  child: Center(
                    child: Text('تخزينك مرتب، ما لقينا شي يستاهل الحذف 🎉',
                        style: TextStyle(color: dim)),
                  ),
                ),
              if (items.isNotEmpty) ...[
                const SizedBox(height: 16),
                Row(children: [
                  Expanded(
                    child: Text('تقدر تحرر ${fmtSize(reclaim)}',
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                  ),
                  TextButton(onPressed: _selectSafe, child: const Text('تحديد الآمن')),
                ]),
                const SizedBox(height: 8),
                _chips(),
                const SizedBox(height: 12),
              ],
            ]),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverList.builder(
            itemCount: shown.length,
            itemBuilder: (_, i) => _tile(shown[i]),
          ),
        ),
        SliverToBoxAdapter(child: SizedBox(height: selected.isEmpty ? 120 : 190)),
      ]),
      if (selected.isNotEmpty)
        Positioned(
          left: 16,
          right: 16,
          bottom: 100,
          child: GlassButton(
            'حذف المحدد (${selected.length}) • ${fmtSize(_sum(selected))}',
            Icons.delete_sweep_rounded,
            _deleteSelected,
            color: Colors.red.shade400,
          ),
        ),
    ]);
  }
}
