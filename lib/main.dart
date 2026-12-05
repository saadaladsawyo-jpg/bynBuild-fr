import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'scan.dart';
import 'sorter.dart';

late SharedPreferences prefs;
final themeIndex = ValueNotifier<int>(0);

/// ألوان الثيم + إعدادات الزجاج
class Gx extends ThemeExtension<Gx> {
  const Gx(this.name, this.dark, this.bg1, this.bg2, this.accent, this.hi, this.lo, this.border);
  final String name;
  final bool dark;
  final Color bg1, bg2, accent, hi, lo, border;

  static Gx of(BuildContext c) => Theme.of(c).extension<Gx>()!;

  @override
  Gx copyWith() => this;

  @override
  Gx lerp(ThemeExtension<Gx>? other, double t) => other is Gx && t >= .5 ? other : this;
}

const themes = <Gx>[
  Gx('أسود', true, Color(0xFF000000), Color(0xFF17171F), Color(0xFF4FC3F7),
      Color(0x2EFFFFFF), Color(0x0DFFFFFF), Color(0x3DFFFFFF)),
  Gx('أبيض', false, Color(0xFFF5F8FC), Color(0xFFD6E2F5), Color(0xFF2962FF),
      Color(0xCCFFFFFF), Color(0x66FFFFFF), Color(0xFFFFFFFF)),
  Gx('أحمر غامق', true, Color(0xFF1A0005), Color(0xFF5A0A16), Color(0xFFFF6B6B),
      Color(0x2EFFFFFF), Color(0x0DFFFFFF), Color(0x3DFFFFFF)),
  Gx('أزرق ليلي', true, Color(0xFF050B1F), Color(0xFF123A7A), Color(0xFF6EC1FF),
      Color(0x2EFFFFFF), Color(0x0DFFFFFF), Color(0x3DFFFFFF)),
];

ThemeData buildTheme(Gx g) {
  final b = g.dark ? Brightness.dark : Brightness.light;
  return ThemeData(
    useMaterial3: true,
    brightness: b,
    colorScheme: ColorScheme.fromSeed(seedColor: g.accent, brightness: b),
    scaffoldBackgroundColor: Colors.transparent,
    extensions: [g],
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  prefs = await SharedPreferences.getInstance();
  themeIndex.value = (prefs.getInt('theme') ?? 0).clamp(0, themes.length - 1);
  runApp(const App());
}

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: themeIndex,
      builder: (_, i, __) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'درع الحماية',
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: buildTheme(themes[i]),
        home: const Shell(),
      ),
    );
  }
}

// ───────────────────────── عناصر زجاجية مشتركة ─────────────────────────

class Bg extends StatelessWidget {
  const Bg({required this.child, super.key});
  final Widget child;

  Widget _blob(Color c, double s) => Container(
        width: s,
        height: s,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [c.withOpacity(.45), c.withOpacity(0)]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final g = Gx.of(context);
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [g.bg1, g.bg2],
        ),
      ),
      child: Stack(children: [
        Positioned(top: -80, right: -60, child: _blob(g.accent, 280)),
        Positioned(bottom: 140, left: -100, child: _blob(g.accent, 320)),
        Positioned.fill(child: child),
      ]),
    );
  }
}

class Glass extends StatelessWidget {
  const Glass({
    required this.child,
    this.radius = 22,
    this.padding = const EdgeInsets.all(14),
    this.onTap,
    super.key,
  });
  final Widget child;
  final double radius;
  final EdgeInsets padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final g = Gx.of(context);
    final br = BorderRadius.circular(radius);
    final body = Container(
      decoration: BoxDecoration(
        borderRadius: br,
        boxShadow: g.dark
            ? const []
            : const [BoxShadow(color: Color(0x1A1F3A68), blurRadius: 18, offset: Offset(0, 6))],
      ),
      child: ClipRRect(
        borderRadius: br,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              borderRadius: br,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [g.hi, g.lo],
              ),
              border: Border.all(color: g.border, width: 1.2),
            ),
            child: child,
          ),
        ),
      ),
    );
    if (onTap == null) return body;
    return GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: body);
  }
}

/// أيقونة زجاجية شفافة
class GlassIcon extends StatelessWidget {
  const GlassIcon(this.icon, {this.size = 24, this.selected = false, this.color, super.key});
  final IconData icon;
  final double size;
  final bool selected;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final g = Gx.of(context);
    final c = color ?? g.accent;
    final br = BorderRadius.circular(size * .62);
    return ClipRRect(
      borderRadius: br,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Container(
          padding: EdgeInsets.all(size * .42),
          decoration: BoxDecoration(
            borderRadius: br,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: selected
                  ? [c.withOpacity(.42), c.withOpacity(.12)]
                  : [g.hi, g.lo],
            ),
            border: Border.all(color: selected ? c.withOpacity(.8) : g.border, width: 1.1),
          ),
          child: ShaderMask(
            blendMode: BlendMode.srcIn,
            shaderCallback: (r) => LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [c, c.withOpacity(.55)],
            ).createShader(r),
            child: Icon(icon, size: size, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

class GlassButton extends StatelessWidget {
  const GlassButton(this.label, this.icon, this.onTap, {this.color, super.key});
  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Gx.of(context).accent;
    return Opacity(
      opacity: onTap == null ? .5 : 1,
      child: Glass(
        radius: 18,
        padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 14),
        onTap: onTap,
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, color: c, size: 20),
          const SizedBox(width: 8),
          Flexible(
            child: Text(label,
                textAlign: TextAlign.center,
                style: TextStyle(fontWeight: FontWeight.bold, color: c)),
          ),
        ]),
      ),
    );
  }
}

class Header extends StatelessWidget {
  const Header(this.text, this.icon, {super.key});
  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      GlassIcon(icon, size: 22),
      const SizedBox(width: 12),
      Text(text, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
    ]);
  }
}

// ───────────────────────── الهيكل الرئيسي ─────────────────────────

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int i = 0;

  Widget _nav(int idx, IconData icon, String label) {
    final g = Gx.of(context);
    final sel = i == idx;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => i = idx),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        GlassIcon(icon, size: 22, selected: sel),
        const SizedBox(height: 4),
        Text(label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: sel ? FontWeight.bold : FontWeight.normal,
              color: sel ? g.accent : Theme.of(context).colorScheme.onSurface.withOpacity(.7),
            )),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final g = Gx.of(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (g.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
      ),
      child: Bg(
        child: Scaffold(
          extendBody: true,
          body: SafeArea(
            bottom: false,
            child: IndexedStack(
              index: i,
              children: const [ScanPage(), SorterPage(), SettingsPage()],
            ),
          ),
          bottomNavigationBar: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Glass(
                radius: 30,
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
                child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                  _nav(0, Icons.shield_outlined, 'الفحص'),
                  _nav(1, Icons.photo_library_outlined, 'فرز الصور'),
                  _nav(2, Icons.tune, 'الإعدادات'),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ───────────────────────── الإعدادات ─────────────────────────

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final ctl = TextEditingController(text: prefs.getString('vt_key') ?? '');
  bool hide = true;

  @override
  void dispose() {
    ctl.dispose();
    super.dispose();
  }

  void _pick(int i) {
    themeIndex.value = i;
    prefs.setInt('theme', i);
  }

  @override
  Widget build(BuildContext context) {
    final w = (MediaQuery.of(context).size.width - 32 - 12) / 2;
    final dim = Theme.of(context).colorScheme.onSurface.withOpacity(.7);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 120),
      children: [
        const Header('الإعدادات', Icons.tune),
        const SizedBox(height: 18),
        const Text('الثيم', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 10),
        Wrap(spacing: 12, runSpacing: 12, children: [
          for (var i = 0; i < themes.length; i++) _themeCard(i, w),
        ]),
        const SizedBox(height: 22),
        Glass(
          radius: 22,
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('مفتاح VirusTotal (اختياري)',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Text(
              'يُستخدم لمطابقة الملفات والتطبيقات المشبوهة مع أكثر من 70 محرك حماية. '
              'احصل على مفتاح مجاني من virustotal.com (الحساب ← API Key).',
              style: TextStyle(fontSize: 12.5, color: dim),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: ctl,
              obscureText: hide,
              autocorrect: false,
              enableSuggestions: false,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                hintText: 'الصق المفتاح هنا',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(hide ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                  onPressed: () => setState(() => hide = !hide),
                ),
              ),
              onChanged: (v) => prefs.setString('vt_key', v.trim()),
            ),
          ]),
        ),
        const SizedBox(height: 16),
        Glass(
          radius: 22,
          padding: const EdgeInsets.all(16),
          child: Text(
            'درع الحماية 1.0\nالفحص يحلل صلاحيات التطبيقات وسلوكها ويكشف الملفات المتنكرة '
            'والمشبوهة، ويطابقها مع VirusTotal عند إضافة مفتاحك.',
            style: TextStyle(fontSize: 12.5, color: dim, height: 1.5),
          ),
        ),
      ],
    );
  }

  Widget _themeCard(int i, double w) {
    final t = themes[i];
    final sel = themeIndex.value == i;
    return GestureDetector(
      onTap: () => _pick(i),
      child: Container(
        width: w,
        height: 92,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: [t.bg1, t.bg2],
          ),
          border: Border.all(color: sel ? t.accent : t.border, width: sel ? 2.5 : 1),
        ),
        child: Stack(children: [
          Center(
            child: Text(t.name,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 15,
                  color: t.dark ? Colors.white : Colors.black87,
                )),
          ),
          Positioned(
            bottom: 10,
            right: 12,
            child: Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(color: t.accent, shape: BoxShape.circle),
            ),
          ),
          if (sel)
            Positioned(
              top: 8,
              left: 8,
              child: Icon(Icons.check_circle, color: t.accent, size: 22),
            ),
        ]),
      ),
    );
  }
}
