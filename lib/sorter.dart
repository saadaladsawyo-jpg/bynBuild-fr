import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';

import 'main.dart';

String _fmtDur(int sec) => '${sec ~/ 60}:${(sec % 60).toString().padLeft(2, '0')}';

// ───────────────────────── الصفحة (صور / موسيقى) ─────────────────────────

class SorterPage extends StatefulWidget {
  const SorterPage({super.key});
  @override
  State<SorterPage> createState() => _SorterPageState();
}

class _SorterPageState extends State<SorterPage> {
  int mode = 0;
  bool audioSeen = false;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 112),
      child: Column(children: [
        Row(children: [
          const Expanded(child: Header('الفرز', Icons.swipe_rounded)),
          Choice('الصور', mode == 0, () => setState(() => mode = 0)),
          const SizedBox(width: 8),
          Choice('الموسيقى', mode == 1, () => setState(() {
                mode = 1;
                audioSeen = true;
              })),
        ]),
        const SizedBox(height: 10),
        Expanded(
          child: IndexedStack(index: mode, children: [
            SorterView(audio: false, active: mode == 0),
            audioSeen ? SorterView(audio: true, active: mode == 1) : const SizedBox.shrink(),
          ]),
        ),
      ]),
    );
  }
}

class SorterView extends StatefulWidget {
  const SorterView({required this.audio, required this.active, super.key});
  final bool audio, active;
  @override
  State<SorterView> createState() => _SorterViewState();
}

class _SorterViewState extends State<SorterView> with SingleTickerProviderStateMixin {
  final queue = <AssetEntity>[];
  final kept = <String>{};
  final trash = <String>{};
  final history = <(AssetEntity, bool)>[];
  final cache = <String, Uint8List>{};
  final drag = ValueNotifier<Offset>(Offset.zero);
  AssetPathEntity? path;
  int page = 0, total = 0;
  bool more = true, loading = true, noPerm = false, locked = false, _filling = false;
  Offset _from = Offset.zero, _to = Offset.zero;
  Timer? _t;

  // الصوت
  AudioPlayer? player;
  final _subs = <StreamSubscription>[];
  bool playing = false, audioErr = false;
  Duration pos = Duration.zero, dur = Duration.zero;

  bool get audio => widget.audio;
  String get kKept => audio ? 'kept_a' : 'kept';
  String get kTrash => audio ? 'trash_a' : 'trash';

  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 230),
  )..addListener(() {
      drag.value = Offset.lerp(_from, _to, Curves.easeOutCubic.transform(_c.value))!;
    });

  @override
  void initState() {
    super.initState();
    if (audio) {
      final p = AudioPlayer();
      player = p;
      _subs
        ..add(p.onPlayerStateChanged.listen((s) {
          if (mounted) setState(() => playing = s == PlayerState.playing);
        }))
        ..add(p.onPositionChanged.listen((d) {
          if (mounted) setState(() => pos = d);
        }))
        ..add(p.onDurationChanged.listen((d) {
          if (mounted) setState(() => dur = d);
        }))
        ..add(p.onPlayerComplete.listen((_) {
          if (mounted) {
            setState(() {
              playing = false;
              pos = Duration.zero;
            });
          }
        }));
    }
    sorterReload.addListener(_onReload);
    _sync();
    _load();
  }

  @override
  void didUpdateWidget(covariant SorterView old) {
    super.didUpdateWidget(old);
    if (!widget.active && playing) player?.pause();
  }

  @override
  void dispose() {
    sorterReload.removeListener(_onReload);
    _t?.cancel();
    _flush();
    for (final s in _subs) {
      s.cancel();
    }
    player?.dispose();
    _c.dispose();
    drag.dispose();
    super.dispose();
  }

  void _onReload() {
    _stopAudio();
    _sync();
    cache.clear();
    _load();
  }

  void _sync() {
    kept
      ..clear()
      ..addAll(prefs.getStringList(kKept) ?? []);
    trash
      ..clear()
      ..addAll(prefs.getStringList(kTrash) ?? []);
  }

  void _flush() {
    prefs.setStringList(kKept, kept.toList());
    prefs.setStringList(kTrash, trash.toList());
  }

  void _dirty() {
    _t?.cancel();
    _t = Timer(const Duration(milliseconds: 700), _flush);
  }

  void _stopAudio() {
    player?.stop();
    playing = false;
    audioErr = false;
    pos = Duration.zero;
    dur = Duration.zero;
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      noPerm = false;
    });
    try {
      final type = audio ? RequestType.audio : RequestType.image;
      final ps = await PhotoManager.requestPermissionExtend(
        requestOption: PermissionRequestOption(
          androidPermission: AndroidPermission(type: type, mediaLocation: false),
        ),
      );
      if (!ps.hasAccess) {
        if (mounted) {
          setState(() {
            noPerm = true;
            loading = false;
          });
        }
        return;
      }
      final asc = (prefs.getString('order') ?? 'new') == 'old';
      final paths = await PhotoManager.getAssetPathList(
        onlyAll: true,
        type: type,
        filterOption: FilterOptionGroup(
          orders: [OrderOption(type: OrderOptionType.createDate, asc: asc)],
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
    if (!audio) {
      for (final a in queue.take(3)) {
        _thumb(a);
      }
    }
    if (mounted) setState(() {});
  }

  Future<Uint8List?> _thumb(AssetEntity a) async {
    final c = cache[a.id];
    if (c != null) return c;
    final d = await a.thumbnailDataWithSize(const ThumbnailSize(1000, 1000));
    if (d != null) cache[a.id] = d;
    return d;
  }

  void _buzz() {
    if (hapticOn) HapticFeedback.lightImpact();
  }

  void _decide(bool keep) {
    if (queue.isEmpty || locked) return;
    locked = true;
    _buzz();
    _from = drag.value;
    _to = Offset(keep ? 700 : -700, _from.dy);
    _c.forward(from: 0).then((_) {
      final a = queue.removeAt(0);
      (keep ? kept : trash).add(a.id);
      history.add((a, keep));
      cache.remove(a.id);
      _stopAudio();
      drag.value = Offset.zero;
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
    _stopAudio();
    _dirty();
    setState(() {});
  }

  void _release(DragEndDetails d) {
    if (locked) return;
    final dx = drag.value.dx;
    final v = d.velocity.pixelsPerSecond.dx;
    if (dx > 110 || v > 900) {
      _decide(true);
    } else if (dx < -110 || v < -900) {
      _decide(false);
    } else {
      locked = true;
      _from = drag.value;
      _to = Offset.zero;
      _c.forward(from: 0).then((_) => locked = false);
    }
  }

  Future<void> _openTrash() async {
    _t?.cancel();
    _flush();
    _stopAudio();
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => TrashPage(audio: audio)));
    if (!mounted) return;
    setState(_sync);
  }

  // ───────────── الصوت ─────────────

  Future<void> _toggle(AssetEntity a) async {
    final p = player;
    if (p == null) return;
    try {
      if (playing) {
        await p.pause();
        return;
      }
      if (p.state == PlayerState.paused) {
        await p.resume();
        return;
      }
      final f = await a.originFile;
      if (f == null) throw 'no file';
      setState(() => audioErr = false);
      await p.play(DeviceFileSource(f.path));
    } catch (_) {
      if (mounted) setState(() => audioErr = true);
    }
  }

  Future<void> _skip(int sec) async {
    final p = player;
    if (p == null || (!playing && p.state != PlayerState.paused)) return;
    var t = pos + Duration(seconds: sec);
    if (t < Duration.zero) t = Duration.zero;
    if (dur > Duration.zero && t > dur) t = dur;
    await p.seek(t);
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
          GlassIcon(icon, size: 28, color: c),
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

  Widget _frame(Widget child) {
    final g = Gx.of(context);
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        color: g.dark ? const Color(0x33000000) : const Color(0x99FFFFFF),
        border: Border.all(color: g.border, width: 1.2),
      ),
      child: ClipRRect(borderRadius: BorderRadius.circular(22), child: child),
    );
  }

  Widget _imageCard(AssetEntity a) => _frame(Container(
        color: const Color(0x22000000),
        child: FutureBuilder<Uint8List?>(
          future: _thumb(a),
          initialData: cache[a.id],
          builder: (c, s) => s.data == null
              ? const Center(child: CircularProgressIndicator())
              : Image.memory(s.data!, fit: BoxFit.contain, gaplessPlayback: true),
        ),
      ));

  Widget _audioCard(AssetEntity a, {required bool top}) {
    final g = Gx.of(context);
    final dim = Theme.of(context).colorScheme.onSurface.withOpacity(.7);
    final prog = dur.inMilliseconds == 0 ? 0.0 : (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0);
    return _frame(Container(
      color: g.dark ? const Color(0x22FFFFFF) : const Color(0x22000000),
      padding: const EdgeInsets.all(20),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        GlassIcon(Icons.music_note_rounded, size: 64, selected: top && playing),
        const SizedBox(height: 22),
        FutureBuilder<String?>(
          future: a.titleAsync,
          builder: (c, s) => Text(s.data ?? '...',
              maxLines: 3,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
        ),
        const SizedBox(height: 6),
        Text('المدة ${_fmtDur(a.duration)} • ${fmtDate(a.createDateTime)}',
            style: TextStyle(fontSize: 12.5, color: dim)),
        if (top) ...[
          const SizedBox(height: 22),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(value: prog, minHeight: 6),
          ),
          const SizedBox(height: 6),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text(_fmtDur(pos.inSeconds), style: TextStyle(fontSize: 11, color: dim)),
            Text(_fmtDur(dur.inSeconds == 0 ? a.duration : dur.inSeconds),
                style: TextStyle(fontSize: 11, color: dim)),
          ]),
          const SizedBox(height: 10),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton(
                onPressed: () => _skip(-10),
                icon: Icon(Icons.replay_10_rounded, color: g.accent, size: 30)),
            const SizedBox(width: 10),
            GestureDetector(
              onTap: () => _toggle(a),
              child: GlassIcon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: 34, selected: true),
            ),
            const SizedBox(width: 10),
            IconButton(
                onPressed: () => _skip(10),
                icon: Icon(Icons.forward_10_rounded, color: g.accent, size: 30)),
          ]),
          if (audioErr)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('تعذر تشغيل هذا الملف', style: TextStyle(color: Colors.red.shade400)),
            ),
        ],
      ]),
    ));
  }

  Widget _card(AssetEntity a, {required bool top}) => audio ? _audioCard(a, top: top) : _imageCard(a);

  Widget _stack() {
    return ValueListenableBuilder<Offset>(
      valueListenable: drag,
      builder: (context, d, _) {
        final p = (d.dx.abs() / 110).clamp(0.0, 1.0);
        return Stack(fit: StackFit.expand, children: [
          if (queue.length > 1)
            Transform.scale(
                scale: .94 + .06 * p,
                child: Opacity(opacity: .6 + .4 * p, child: _card(queue[1], top: false))),
          GestureDetector(
            onPanUpdate: (u) {
              if (!locked) drag.value += u.delta;
            },
            onPanEnd: _release,
            child: Transform.translate(
              offset: d,
              child: Transform.rotate(
                angle: d.dx / 1400,
                child: Stack(fit: StackFit.expand, children: [
                  _card(queue.first, top: true),
                  Positioned(
                      top: 22,
                      left: 22,
                      child: _tag('احتفظ', Icons.check_rounded, Colors.green.shade600, d.dx > 0 ? p : 0)),
                  Positioned(
                      top: 22,
                      right: 22,
                      child: _tag('حذف', Icons.close_rounded, Colors.red.shade600, d.dx < 0 ? p : 0)),
                ]),
              ),
            ),
          ),
        ]);
      },
    );
  }

  Widget _body() {
    final dim = Theme.of(context).colorScheme.onSurface.withOpacity(.7);
    final what = audio ? 'الموسيقى' : 'الصور';
    if (loading) return const Center(child: CircularProgressIndicator());
    if (noPerm) {
      return Center(
        child: Glass(
          radius: 24,
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const GlassIcon(Icons.lock_outline_rounded, size: 36),
            const SizedBox(height: 12),
            Text('نحتاج صلاحية الوصول إلى $what',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 14),
            GlassButton('إعادة المحاولة', Icons.refresh_rounded, _load),
            const SizedBox(height: 8),
            GlassButton('فتح الإعدادات', Icons.settings_rounded, PhotoManager.openSetting),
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
            const GlassIcon(Icons.done_all_rounded, size: 40),
            const SizedBox(height: 12),
            Text(total == 0 ? 'ما لقينا ملفات $what' : 'خلصت كل $what 🎉',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Text('راجع المحذوفات وتأكد قبل الحذف النهائي',
                style: TextStyle(fontSize: 12.5, color: dim)),
            const SizedBox(height: 14),
            GlassButton('المحذوفات (${trash.length})', Icons.delete_outline_rounded, _openTrash,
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
    return Column(children: [
      Row(children: [
        Expanded(
          child: Glass(
            radius: 16,
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
              _stat('المتبقي', remaining, g.accent),
              _stat('محفوظة', kept.length, Colors.green.shade500),
              _stat('محذوفات', trash.length, Colors.red.shade400),
            ]),
          ),
        ),
        const SizedBox(width: 10),
        GestureDetector(
          onTap: _openTrash,
          child: Stack(clipBehavior: Clip.none, children: [
            GlassIcon(Icons.delete_outline_rounded, size: 24, color: Colors.red.shade400),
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
      const SizedBox(height: 12),
      Expanded(child: _body()),
      if (showActions) ...[
        const SizedBox(height: 12),
        Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          _act(Icons.close_rounded, 'حذف', Colors.red.shade400, () => _decide(false)),
          _act(Icons.undo_rounded, 'تراجع', g.accent, _undo),
          _act(Icons.check_rounded, 'احتفظ', Colors.green.shade500, () => _decide(true)),
        ]),
      ],
    ]);
  }
}

// ───────────────────────── شاشة المحذوفات ─────────────────────────

class TrashPage extends StatefulWidget {
  const TrashPage({required this.audio, super.key});
  final bool audio;
  @override
  State<TrashPage> createState() => _TrashState();
}

class _TrashState extends State<TrashPage> {
  final items = <AssetEntity>[];
  final sel = <String>{};
  final thumbs = <String, Future<Uint8List?>>{};
  bool loading = true;

  String get kKept => widget.audio ? 'kept_a' : 'kept';
  String get kTrash => widget.audio ? 'trash_a' : 'trash';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final ids = prefs.getStringList(kTrash) ?? [];
    try {
      final r = await Future.wait(ids.map((id) => AssetEntity.fromId(id)));
      items
        ..clear()
        ..addAll(r.whereType<AssetEntity>());
      _saveTrash();
    } catch (_) {}
    if (mounted) setState(() => loading = false);
  }

  void _saveTrash() => prefs.setStringList(kTrash, items.map((e) => e.id).toList());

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
    final kept = (prefs.getStringList(kKept) ?? []).toSet()..addAll(ids);
    prefs.setStringList(kKept, kept.toList());
    setState(() {
      items.removeWhere((a) => ids.contains(a.id));
      sel.clear();
    });
    _saveTrash();
    _snack('تم استرجاع ${ids.length}');
  }

  Future<void> _delete() async {
    final t = _target;
    if (t.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('حذف نهائي'),
        content: Text('راح ينحذف ${t.length} ${widget.audio ? 'ملف صوتي' : 'صورة'} من الجهاز نهائيًا. متأكد؟'),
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
      _snack(done.isEmpty ? 'ما انحذف شي' : 'تم حذف ${done.length}');
    } catch (e) {
      _snack('تعذر الحذف: $e');
    }
  }

  void _toggleSel(String id) => setState(() => sel.contains(id) ? sel.remove(id) : sel.add(id));

  Widget _grid(Gx g) => GridView.builder(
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
            onTap: () => _toggleSel(a.id),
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
                    child: const Icon(Icons.check_circle_rounded, color: Colors.white, size: 32),
                  ),
              ]),
            ),
          );
        },
      );

  Widget _list(Gx g) {
    final dim = Theme.of(context).colorScheme.onSurface.withOpacity(.7);
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      itemCount: items.length,
      itemBuilder: (c, i) {
        final a = items[i];
        final s = sel.contains(a.id);
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Glass(
            radius: 18,
            padding: const EdgeInsets.all(10),
            onTap: () => _toggleSel(a.id),
            child: Row(children: [
              const GlassIcon(Icons.music_note_rounded, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  FutureBuilder<String?>(
                    future: a.titleAsync,
                    builder: (c, sn) => Text(sn.data ?? '...',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
                  Text('${_fmtDur(a.duration)} • ${fmtDate(a.createDateTime)}',
                      style: TextStyle(fontSize: 11.5, color: dim)),
                ]),
              ),
              Icon(s ? Icons.check_circle_rounded : Icons.circle_outlined,
                  color: s ? g.accent : dim),
            ]),
          ),
        );
      },
    );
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
          title: Text('${widget.audio ? 'محذوفات الموسيقى' : 'محذوفات الصور'} (${items.length})'),
          actions: [
            IconButton(
              tooltip: 'تحديد الكل',
              icon: const Icon(Icons.select_all_rounded),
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
                : (widget.audio ? _list(g) : _grid(g)),
        bottomNavigationBar: items.isEmpty
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                  child: Row(children: [
                    Expanded(
                      child: GlassButton('استرجاع ($n)', Icons.restore_rounded, _restore,
                          color: Colors.green.shade500),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: GlassButton('حذف نهائي ($n)', Icons.delete_forever_rounded, _delete,
                          color: Colors.red.shade400),
                    ),
                  ]),
                ),
              ),
      ),
    );
  }
}
