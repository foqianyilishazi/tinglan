import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../core/app_preferences.dart';
import '../core/gateway.dart';
import '../core/l10n.dart';
import '../core/track.dart';

double _contrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final bright = math.max(l1, l2);
  final dark = math.min(l1, l2);
  return (bright + 0.05) / (dark + 0.05);
}

/// Ensure accent colors stay legible even on saturated custom canvas surfaces.
Color _legibleAccent(Color accent, Color surface, bool dark) {
  if (_contrastRatio(accent, surface) >= 3.2) return accent;
  final target = dark ? const Color(0xfff5f8ff) : const Color(0xff101828);
  for (final step in const [0.18, 0.34, 0.5, 0.66]) {
    final candidate = Color.lerp(accent, target, step)!;
    if (_contrastRatio(candidate, surface) >= 3.4) return candidate;
  }
  return Color.lerp(accent, target, 0.72)!;
}

ThemeData playerTheme(
  Brightness brightness, {
  AppThemePreset preset = AppThemePreset.ocean,
  Color? backgroundColor,
}) {
  final dark = brightness == Brightness.dark;
  final customBg = backgroundColor == null
      ? null
      : Color(backgroundColor.toARGB32() | 0xff000000);
  final isDefaultOcean = preset == AppThemePreset.ocean && customBg == null;

  final paper = customBg ?? (dark ? preset.darkSurface : preset.lightSurface);
  final rawAccent = dark ? preset.darkPrimary : preset.lightPrimary;
  final accent = customBg == null
      ? rawAccent
      : _legibleAccent(rawAccent, paper, dark);
  final onPrimary =
      ThemeData.estimateBrightnessForColor(accent) == Brightness.dark
      ? Colors.white
      : const Color(0xff061633);

  final Color panel;
  final Color container;
  final Color containerHigh;
  final Color containerHighest;
  final Color onSurface;
  final Color onSurfaceVariant;
  final Color outlineVariant;
  final Color primaryContainer;
  final Color onPrimaryContainer;

  if (isDefaultOcean) {
    // The default theme is intentionally warm and atmospheric rather than a
    // flat blue/white canvas. Keep surfaces opaque; glass is reserved for
    // navigation and transient controls to avoid excessive blur work.
    panel = dark ? const Color(0xff1f2027) : const Color(0xfffffcfa);
    container = dark ? const Color(0xff282932) : const Color(0xfff2ece9);
    containerHigh = dark ? const Color(0xff31323d) : const Color(0xfff8f2f0);
    containerHighest = dark ? const Color(0xff3b3c48) : const Color(0xffebe2df);
    onSurface = dark ? const Color(0xfffbf7f6) : const Color(0xff211b20);
    onSurfaceVariant = dark ? const Color(0xffc8bdc5) : const Color(0xff6e626b);
    outlineVariant = dark ? const Color(0xff45424b) : const Color(0xffe5d9d7);
    primaryContainer = dark
        ? preset.darkPrimaryContainer
        : preset.lightPrimaryContainer;
    onPrimaryContainer = dark
        ? preset.darkOnPrimaryContainer
        : preset.lightOnPrimaryContainer;
  } else if (dark) {
    panel = Color.lerp(paper, Colors.white, 0.068)!;
    container = Color.lerp(paper, Colors.white, 0.115)!;
    containerHigh = Color.lerp(paper, Colors.white, 0.16)!;
    containerHighest = Color.lerp(paper, Colors.white, 0.21)!;
    onSurface = const Color(0xfff2f7ff);
    onSurfaceVariant = Color.lerp(onSurface, paper, 0.28)!;
    outlineVariant = Color.lerp(paper, Colors.white, 0.19)!;
    primaryContainer = customBg == null
        ? preset.darkPrimaryContainer
        : Color.lerp(paper, accent, 0.24)!;
    onPrimaryContainer = preset.darkOnPrimaryContainer;
  } else {
    panel = paper.computeLuminance() > 0.94
        ? Colors.white
        : Color.lerp(paper, Colors.white, 0.62)!;
    container = Color.lerp(paper, const Color(0xff182032), 0.055)!;
    containerHigh = Color.lerp(paper, const Color(0xff182032), 0.085)!;
    containerHighest = Color.lerp(paper, const Color(0xff182032), 0.125)!;
    onSurface = const Color(0xff151721);
    onSurfaceVariant = Color.lerp(onSurface, paper, 0.34)!;
    outlineVariant = Color.lerp(paper, const Color(0xff151721), 0.13)!;
    primaryContainer = customBg == null
        ? preset.lightPrimaryContainer
        : Color.lerp(paper, accent, 0.16)!;
    onPrimaryContainer = preset.lightOnPrimaryContainer;
  }

  final scheme =
      ColorScheme.fromSeed(
        seedColor: preset.seed,
        brightness: brightness,
      ).copyWith(
        primary: accent,
        onPrimary: onPrimary,
        primaryContainer: primaryContainer,
        onPrimaryContainer: onPrimaryContainer,
        secondary: dark ? preset.darkSecondary : preset.lightSecondary,
        surface: paper,
        surfaceContainerLowest: panel,
        surfaceContainerLow: panel,
        surfaceContainer: container,
        surfaceContainerHigh: containerHigh,
        surfaceContainerHighest: containerHighest,
        onSurface: onSurface,
        onSurfaceVariant: onSurfaceVariant,
        outlineVariant: outlineVariant,
      );
  final outline = OutlineInputBorder(
    borderRadius: BorderRadius.circular(17),
    borderSide: BorderSide(color: scheme.outlineVariant),
  );
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: paper,
    canvasColor: paper,
    appBarTheme: AppBarTheme(
      backgroundColor: paper,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
    ),
    cardTheme: CardThemeData(
      color: panel,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: panel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: panel,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: panel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    dividerTheme: DividerThemeData(
      thickness: .7,
      space: 1,
      color: scheme.outlineVariant,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: panel,
      border: outline,
      enabledBorder: outline,
      focusedBorder: outline.copyWith(
        borderSide: BorderSide(color: accent, width: 1.6),
      ),
      prefixIconColor: scheme.onSurfaceVariant,
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: accent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    tabBarTheme: TabBarThemeData(
      dividerColor: Colors.transparent,
      labelColor: accent,
      unselectedLabelColor: scheme.onSurfaceVariant,
      labelStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
      unselectedLabelStyle: const TextStyle(
        fontWeight: FontWeight.w500,
        fontSize: 15,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.transparent,
      elevation: 0,
      indicatorColor: scheme.primaryContainer,
      height: 66,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: states.contains(WidgetState.selected)
              ? accent
              : scheme.onSurfaceVariant,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          color: states.contains(WidgetState.selected)
              ? accent
              : scheme.onSurfaceVariant,
        ),
      ),
    ),
  );
}

AssetImage horizonArt(BuildContext context) =>
    context.colors.brightness == Brightness.dark
    ? const AssetImage('assets/brand/cove-night.jpg')
    : const AssetImage('assets/brand/cove.jpg');

class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 40});
  final double size;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(size * .235),
    child: Image.asset(
      'assets/brand/tinglan.png',
      width: size,
      height: size,
      cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).ceil(),
      excludeFromSemantics: true,
    ),
  );
}

class Wordmark extends StatelessWidget {
  const Wordmark({super.key, this.size = 36, this.color});
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: Alignment.centerLeft,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        BrandMark(size: size),
        SizedBox(width: size * .28),
        Text(
          context.l10n.appName,
          style: TextStyle(
            fontSize: size * .68,
            color: color ?? context.colors.onSurface,
            fontWeight: FontWeight.w800,
            letterSpacing: 1,
          ),
        ),
      ],
    ),
  );
}

extension Palette on BuildContext {
  ColorScheme get colors => Theme.of(this).colorScheme;
  TextTheme get type => Theme.of(this).textTheme;
}

String clock(Duration? duration) {
  if (duration == null) return '–:––';
  final seconds = duration.inSeconds.clamp(0, 86400);
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

class Cover extends StatefulWidget {
  const Cover(this.track, {super.key, this.gateway, this.size = 50});
  final Track track;
  final Gateway? gateway;
  final double size;

  @override
  State<Cover> createState() => _CoverState();
}

class _CoverState extends State<Cover> {
  // A tall window can hold more rows than the gateway's 12-cover LRU.
  // Don't refetch every visible cover when only the controls have changed.
  (Gateway, String, String, String?)? _source;
  Future<Uint8List?>? _art;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(Cover oldWidget) {
    super.didUpdateWidget(oldWidget);
    _bind();
  }

  void _bind() {
    final service = widget.gateway;
    final track = widget.track;
    if (track.source == MusicSource.local ||
        service == null ||
        !service.canAccessArtwork(track)) {
      _source = null;
      _art = null;
      return;
    }
    final source = (service, service.address(), track.key, track.artworkId);
    if (_source == source) return;
    _source = source;
    _art = service.artwork(track);
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final fallback = DefaultCover(size: size);
    if (_art == null) return fallback;
    final pixels = (size * MediaQuery.devicePixelRatioOf(context))
        .round()
        .clamp(48, 840);
    return FutureBuilder<Uint8List?>(
      future: _art,
      builder: (context, snapshot) {
        final data = snapshot.connectionState == ConnectionState.done
            ? snapshot.data
            : null;
        if (data == null || data.isEmpty) return fallback;
        return Image.memory(
          data,
          width: size,
          height: size,
          fit: BoxFit.cover,
          cacheWidth: pixels,
          cacheHeight: pixels,
          excludeFromSemantics: true,
          frameBuilder: (_, child, frame, _) => frame == null
              ? fallback
              : ClipRRect(borderRadius: _coverRadius(size), child: child),
          errorBuilder: (_, error, stack) => fallback,
        );
      },
    );
  }
}

BorderRadius _coverRadius(double size) =>
    BorderRadius.circular(size > 100 ? 22 : 11);

/// Shared by song thumbnails, the full player and the appearance preview.
class DefaultCover extends StatelessWidget {
  const DefaultCover({super.key, required this.size});
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      borderRadius: _coverRadius(size),
      color: context.colors.brightness == Brightness.dark
          ? const Color(0xff414348)
          : const Color(0xffe4e5e8),
    ),
    child: BrandMark(size: size * .5),
  );
}

/// Decorative artwork for playlist and collection shortcuts, not song covers.
class Sleeve extends StatelessWidget {
  const Sleeve(this.id, {super.key, this.size = 50});
  final String id;
  final double size;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: _coverRadius(size),
    child: CustomPaint(size: Size.square(size), painter: RecordArt.forId(id)),
  );
}

class RecordArt extends CustomPainter {
  const RecordArt(this.seed);
  factory RecordArt.forId(String id) =>
      RecordArt(id.codeUnits.fold(0, (a, b) => (a * 31 + b) & 0x7fffffff));
  List<Color> get colors => swatches[seed % swatches.length];
  final int seed;
  // PlayerBackdrop also uses these swatches before sampling real artwork.
  static const swatches = [
    [Color(0xff2333be), Color(0xff43bfff), Color(0xffa7fff2)],
    [Color(0xff811758), Color(0xffff6e81), Color(0xffffdeb1)],
    [Color(0xff0d4069), Color(0xff0bb7ab), Color(0xffcbffad)],
    [Color(0xff322370), Color(0xff8c68fa), Color(0xfffbc5ff)],
    [Color(0xff8f2a34), Color(0xffff903f), Color(0xffffebab)],
    [Color(0xff171a44), Color(0xff5a65ae), Color(0xfff1b4be)],
  ];

  @override
  void paint(Canvas canvas, Size size) {
    const rect = Rect.fromLTWH(0, 0, 300, 300);
    canvas.scale(size.width / 300, size.height / 300);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors,
        ).createShader(rect),
    );
    // Vary layout independently from the palette, even for consecutive IDs.
    switch ((seed + seed ~/ 37) % 4) {
      case 0:
        _sunset(canvas);
      case 1:
        _peaks(canvas);
      case 2:
        _orbit(canvas);
      default:
        _surf(canvas);
    }
  }

  void _sunset(Canvas canvas) {
    final x = 104.0 + seed ~/ 13 % 96;
    canvas.drawCircle(Offset(x, 144), 90, Paint()..color = colors.last);
    const sea = Rect.fromLTWH(0, 164, 300, 136);
    canvas.drawRect(
      sea,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [colors[1], colors.first],
        ).createShader(sea),
    );
    final glint = Paint()..color = colors.last;
    for (var i = 0; i < 9; i++) {
      final width = 134.0 - i * 14;
      final dx = 14 * math.sin(i * 5 + seed);
      canvas.drawRect(
        Rect.fromLTWH(x + dx - width / 2, 174 + i * 13, width, 6 - i / 2),
        glint,
      );
    }
  }

  void _peaks(Canvas canvas) {
    canvas.drawCircle(
      Offset(210, 70.0 + seed ~/ 17 % 45),
      34,
      Paint()..color = colors.last,
    );
    final x = 75.0 + seed ~/ 7 % 65;
    final ridge = Path()
      ..moveTo(0, 202)
      ..lineTo(x, 54)
      ..lineTo(226, 196)
      ..lineTo(300, 141)
      ..lineTo(300, 300)
      ..lineTo(0, 300)
      ..close();
    canvas.drawPath(
      ridge,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [colors.first, colors[1]],
        ).createShader(ridge.getBounds()),
    );
    canvas.drawPath(
      Path()
        ..moveTo(x, 54)
        ..lineTo(x - 15, 140)
        ..lineTo(x, 126)
        ..lineTo(x + 12, 160)
        ..lineTo(226, 196)
        ..close(),
      Paint()..color = colors.last,
    );
    canvas.drawPath(
      Path()
        ..moveTo(0, 208)
        ..lineTo(98, 257)
        ..lineTo(300, 156)
        ..lineTo(300, 300)
        ..lineTo(0, 300)
        ..close(),
      Paint()..color = colors.first,
    );
  }

  void _orbit(Canvas canvas) {
    const center = Offset(150, 150);
    final ink = Paint()
      ..color = colors.first
      ..style = PaintingStyle.stroke;
    final start = (seed % 360) * math.pi / 180;
    for (var i = 0; i < 7; i++) {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: 43 + 16.0 * i),
        start + i * .47,
        math.pi * 1.52,
        false,
        ink..strokeWidth = 15.0 - i,
      );
    }
    canvas.drawCircle(center, 25, Paint()..color = colors.last);
  }

  void _surf(Canvas canvas) {
    final p = Paint();
    final x = 70.0 + (seed ~/ 7 % 165);
    final y = 76.0 + (seed ~/ 31 % 60);
    canvas.drawCircle(
      Offset(x, y),
      42 + (seed % 36).toDouble(),
      p
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.white, colors.last.withValues(alpha: .28)],
        ).createShader(Rect.fromLTWH(x - 60, y - 60, 120, 120)),
    );
    for (int i = 0; i < 4; i++) {
      final top = 135.0 + i * 36;
      final phase = seed % 10 + i * .8;
      final wave = Path()
        ..moveTo(0, top)
        ..cubicTo(
          130,
          top + 160 * math.cos(phase),
          170,
          top + 150 * math.sin(phase),
          300,
          top - 50 * math.cos(phase),
        )
        ..lineTo(300, 300)
        ..lineTo(0, 300)
        ..close();
      p.shader = LinearGradient(
        begin: i.isOdd ? Alignment.topRight : Alignment.topLeft,
        end: i.isOdd ? Alignment.bottomLeft : Alignment.bottomRight,
        colors: [colors.last, colors[1].withValues(alpha: .6), colors[0]],
      ).createShader(wave.getBounds());
      canvas.drawPath(wave, p);
    }
  }

  @override
  bool shouldRepaint(RecordArt oldDelegate) => seed != oldDelegate.seed;
}
