import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';

import 'main.dart';

class SorterPage extends StatefulWidget {
  const SorterPage({super.key});
  @override
  State<SorterPage> createState() => _SorterState();
}

class _SorterState extends State<SorterPage> with SingleTickerProviderStateMixin {
  final queue = <AssetEntity>[];
  final kept = <String>{};
  final trash = <String>{};
  final history = <(AssetEntity, bool)>[];
  final cache = <String, Uint8List>{};
  AssetPathEntity? path;
  int page = 0, total = 0;
  bool more = true, loading = true, noPerm = false, locked = false, _filling = false;
  Offset drag = Offset.zero, _from = Offset.zero, _to = Offset.zero;
  Timer? _t;

  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..addListener(() {
      setState(() => drag = Offset.lerp(_from, _to, Curves.easeOut.transform(_c.value))!);
    });

  @override
  void initState() {
    super.initState();
    _sync();
    _load();
  }

  @override
  void dispose() {
    _t?.cancel();
    _flush();
    _c.dispose();
    super.dispose();
  }

  void _sync() {
    kept
      ..clear()
      ..addAll(prefs.getStringList('kept') ?? []);
    trash
      ..clear()
      ..addAll(prefs.getStringList('trash') ?? []);
  }

  void _flush() {
    prefs.setStringList('kept', kept.toList());
    prefs.setStringList('trash', trash.toList());
  }

  void _dirty() {
    _t?.cancel();
    _t = Timer(const Duration(milliseconds: 700), _flush);
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      noPerm = false;
    });
    try {
      final ps = await PhotoManager.requestPermissionExtend();
      if (!ps.hasAccess) {
        if (mounted) {
          setState(() {
            noPerm = true;
            loading = false;
          });
        }
        return;
      }
      final paths = await PhotoManager.getAssetPathList(
        onlyAll: true,
        type: RequestType.image,
        filterOption: FilterOptionGroup(
          orders: [const OrderOption(type: OrderOptionType.createDate, asc: false)],
        ),
      );
      queue.clear();
      history.clear();
      page = 0;
      more = true;
      if (paths.isEmpty) {
        more = false;
        path = null;
        total = 0;
      } else {
        path = paths.first;
        total = await path!.assetCountAsync;
        await _fill();
      }
    } catch (_) {
      more = false;
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> _fill() async {
    if (_filling) return;
    _filling = true;
    try {
      while (queue.length < 8 && more && path != null) {
        final l = await path!.getAssetListPaged(page: page, size: 120);
        page++;
        if (l.length < 120) more = false;
        queue.addAll(l.where((a) => !kept.contains(a.id) && !trash.contains(a.id)));
      }
    } catch (_) {
      more = false;
    }
    _filling = false;
    for (final a in queue.take(3)) {
      _thumb(a);
    }
    if (mounted) setState(() {});
  }

  Future<Uint8List?> _thumb(AssetEntity a) async {
    final c = cache[a.id];
    if (c != null) return c;
    final d = await a.thumbnailDataWithSize(const ThumbnailSize(900, 900));
    if (d != null) cache[a.id] = d;
    return d;
  }

  void _decide(bool keep) {
    if (queue.isEmpty || locked) return;
    locked = true;
    _from = drag;
    _to = Offset(keep ? 700 : -700, drag.dy);
    _c.forward(from: 0).then((_) {
      final a = queue.removeAt(0);
      (keep ? kept : trash).add(a.id);
      history.add((a, keep));
      cache.remove(a.id);
      drag = Offset.zero;
      locked = false;
      _dirty();
      if (mounted) setState(() {});
      if (queue.length < 8) _fill();
    });
  }

  void _undo() {
    if (history.isEmpty || locked) return;
    final (a, keep) = history.removeLast();
    (keep ? kept : trash).remove(a.id);
    queue.insert(0, a);
    _dirty();
    setState(() {});
  }

  void _release() {
    if (locked) return;
    if (drag.dx > 110) {
      _decide(true);
    } else if (drag.dx < -110) {
      _decide(false);
    } else {
      locked = true;
      _from = drag;
      _to = Offset.zero;
      _c.forward(from: 0).then((_) {
        locked = false;
      });
    }
  }

  Future<void> _openTrash() async {
    _t?.cancel();
    _flush();
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TrashPage()));
    if (!mounted) return;
    setState(_sync);
  }

  // ───────────── واجهة ─────────────

  Widget _stat(String label, int n, Color c) => Column(children: [
        Text('$n', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: c)),
        Text(label, style: const TextStyle(fontSize: 11)),
      ]);

  Widget _act(IconData icon, String label, Color c, VoidCallback onTap) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          GlassIcon(icon, size: 30, color: c),
          const SizedBox(height: 4),
          Text(label, style: const TextStyle(fontSize: 12)),
        ]),
      );

  Widget _tag(String text, IconData icon, Color c, double o) => Opacity(
        opacity: o,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(color: c.withOpacity(.88), borderRadius: BorderRadius.circular(14)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, color: Colors.white, size: 20),
            const SizedBox(width: 6),
            Text(text, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          ]),
        ),
      );

  Widget _card(AssetEntity a) {
    final g = Gx.of(context);
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        color: g.dark ? const Color(0x33000000) : const Color(0x99FFFFFF),
        border: Border.all(color: g.border, width: 1.2),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Container(
          color: const Color(0x22000000),
          child: FutureBuilder<Uint8List?>(
            future: _thumb(a),
            initialData: cache[a.id],
            builder: (c, s) => s.data == null
                ? const Center(child: CircularProgressIndicator())
                : Image.memory(s.data!, fit: BoxFit.contain, gaplessPlayback: true),
          ),
        ),
      ),
    );
  }

  Widget _stack() {
    final p = (drag.dx.abs() / 110).clamp(0.0, 1.0);
    return Stack(fit: StackFit.expand, children: [
      if (queue.length > 1)
        Transform.scale(scale: .94 + .06 * p, child: _card(queue[1])),
      GestureDetector(
        onPanUpdate: (d) {
          if (!locked) setState(() => drag += d.delta);
        },
        onPanEnd: (_) => _release(),
        child: Transform.translate(
          offset: drag,
          child: Transform.rotate(
            angle: drag.dx / 1200,
            child: Stack(fit: StackFit.expand, children: [
              _card(queue.first),
              Positioned(
                  top: 22,
                  left: 22,
                  child: _tag('احتفظ', Icons.check, Colors.green.shade600, drag.dx > 0 ? p : 0)),
              Positioned(
                  top: 22,
                  right: 22,
                  child: _tag('حذف', Icons.close, Colors.red.shade600, drag.dx < 0 ? p : 0)),
            ]),
          ),
        ),
      ),
    ]);
  }

  Widget _body() {
    final dim = Theme.of(context).colorScheme.onSurface.withOpacity(.7);
    if (loading) return const Center(child: CircularProgressIndicator());
    if (noPerm) {
      return Center(
        child: Glass(
          radius: 24,
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const GlassIcon(Icons.lock_outline, size: 36),
            const SizedBox(height: 12),
            const Text('نحتاج صلاحية الوصول للصور',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 14),
            GlassButton('إعادة المحاولة', Icons.refresh, _load),
            const SizedBox(height: 8),
            GlassButton('فتح الإعدادات', Icons.settings, PhotoManager.openSetting),
          ]),
        ),
      );
    }
    if (queue.isEmpty) {
      return Center(
        child: Glass(
          radius: 24,
          padding: const EdgeInsets.all(22),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const GlassIcon(Icons.done_all, size: 40),
            const SizedBox(height: 12),
            const Text('خلصت كل الصور 🎉',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Text('راجع المحذوفات وتأكد قبل الحذف النهائي',
                style: TextStyle(fontSize: 12.5, color: dim)),
            const SizedBox(height: 14),
            GlassButton('المحذوفات (${trash.length})', Icons.delete_outline, _openTrash,
                color: Colors.red.shade400),
          ]),
        ),
      );
    }
    return _stack();
  }

  @override
  Widget build(BuildContext context) {
    final g = Gx.of(context);
    final remaining = (total - kept.length - trash.length).clamp(0, 1 << 30);
    final showActions = !loading && !noPerm && queue.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 112),
      child: Column(children: [
        Row(children: [
          const Expanded(child: Header('فرز الصور', Icons.photo_library_outlined)),
          GestureDetector(
            onTap: _openTrash,
            child: Stack(clipBehavior: Clip.none, children: [
              GlassIcon(Icons.delete_outline, size: 22, color: Colors.red.shade400),
              if (trash.isNotEmpty)
                Positioned(
                  top: -4,
                  left: -4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                        color: Colors.red.shade600, borderRadius: BorderRadius.circular(10)),
                    child: Text('${trash.length}',
                        style: const TextStyle(fontSize: 10, color: Colors.white)),
                  ),
                ),
            ]),
          ),
        ]),
        const SizedBox(height: 10),
        Glass(
          radius: 16,
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
            _stat('المتبقي', remaining, g.accent),
            _stat('محفوظة', kept.length, Colors.green.shade500),
            _stat('محذوفات', trash.length, Colors.red.shade400),
          ]),
        ),
        const SizedBox(height: 12),
        Expanded(child: _body()),
        if (showActions) ...[
          const SizedBox(height: 12),
          Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            _act(Icons.close, 'حذف', Colors.red.shade400, () => _decide(false)),
            _act(Icons.undo, 'تراجع', g.accent, _undo),
            _act(Icons.check, 'احتفظ', Colors.green.shade500, () => _decide(true)),
          ]),
        ],
      ]),
    );
  }
}

// ───────────────────────── شاشة المحذوفات ─────────────────────────

class TrashPage extends StatefulWidget {
  const TrashPage({super.key});
  @override
  State<TrashPage> createState() => _TrashState();
}

class _TrashState extends State<TrashPage> {
  final items = <AssetEntity>[];
  final sel = <String>{};
  final thumbs = <String, Future<Uint8List?>>{};
  bool loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final ids = prefs.getStringList('trash') ?? [];
    try {
      final r = await Future.wait(ids.map((id) => AssetEntity.fromId(id)));
      items
        ..clear()
        ..addAll(r.whereType<AssetEntity>());
      _saveTrash();
    } catch (_) {}
    if (mounted) setState(() => loading = false);
  }

  void _saveTrash() => prefs.setStringList('trash', items.map((e) => e.id).toList());

  List<AssetEntity> get _target =>
      sel.isEmpty ? List.of(items) : items.where((a) => sel.contains(a.id)).toList();

  void _snack(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t)));
  }

  void _restore() {
    final t = _target;
    if (t.isEmpty) return;
    final ids = t.map((a) => a.id).toSet();
    final kept = (prefs.getStringList('kept') ?? []).toSet()..addAll(ids);
    prefs.setStringList('kept', kept.toList());
    setState(() {
      items.removeWhere((a) => ids.contains(a.id));
      sel.clear();
    });
    _saveTrash();
    _snack('تم استرجاع ${ids.length} صورة');
  }

  Future<void> _delete() async {
    final t = _target;
    if (t.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('حذف نهائي'),
        content: Text('راح تنحذف ${t.length} صورة من الجهاز نهائيًا. متأكد؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('احذف')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final done = (await PhotoManager.editor.deleteWithIds(t.map((a) => a.id).toList())).toSet();
      setState(() {
        items.removeWhere((a) => done.contains(a.id));
        sel.removeAll(done);
      });
      _saveTrash();
      _snack(done.isEmpty ? 'ما انحذف شي' : 'تم حذف ${done.length} صورة');
    } catch (e) {
      _snack('تعذر الحذف: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final g = Gx.of(context);
    final n = _target.length;
    return Bg(
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          title: Text('المحذوفات (${items.length})'),
          actions: [
            IconButton(
              tooltip: 'تحديد الكل',
              icon: const Icon(Icons.select_all),
              onPressed: () => setState(() {
                if (sel.length == items.length) {
                  sel.clear();
                } else {
                  sel.addAll(items.map((a) => a.id));
                }
              }),
            ),
          ],
        ),
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : items.isEmpty
                ? const Center(child: Text('سلة المحذوفات فاضية'))
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 6,
                      crossAxisSpacing: 6,
                    ),
                    itemCount: items.length,
                    itemBuilder: (c, i) {
                      final a = items[i];
                      final s = sel.contains(a.id);
                      return GestureDetector(
                        onTap: () => setState(() => s ? sel.remove(a.id) : sel.add(a.id)),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: Stack(fit: StackFit.expand, children: [
                            FutureBuilder<Uint8List?>(
                              future: thumbs.putIfAbsent(
                                  a.id, () => a.thumbnailDataWithSize(const ThumbnailSize(300, 300))),
                              builder: (c, sn) => sn.data == null
                                  ? Container(color: const Color(0x22888888))
                                  : Image.memory(sn.data!, fit: BoxFit.cover),
                            ),
                            if (s)
                              Container(
                                color: g.accent.withOpacity(.4),
                                child: const Icon(Icons.check_circle, color: Colors.white, size: 32),
                              ),
                          ]),
                        ),
                      );
                    },
                  ),
        bottomNavigationBar: items.isEmpty
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                  child: Row(children: [
                    Expanded(
                      child: GlassButton('استرجاع ($n)', Icons.restore, _restore,
                          color: Colors.green.shade500),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: GlassButton('حذف نهائي ($n)', Icons.delete_forever, _delete,
                          color: Colors.red.shade400),
                    ),
                  ]),
                ),
              ),
      ),
    );
  }
}
