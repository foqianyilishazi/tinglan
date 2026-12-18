import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../core/gateway.dart';
import '../core/track.dart';

ThemeData playerTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final paper = dark ? const Color(0xff091221) : const Color(0xfff4f7fc);
  final accent = dark ? const Color(0xff90bcff) : const Color(0xff2857ed);
  final panel = dark ? const Color(0xff162439) : Colors.white;
  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff285bfa),
        brightness: brightness,
      ).copyWith(
        primary: accent,
        onPrimary: dark ? const Color(0xff061633) : Colors.white,
        primaryContainer: dark
            ? const Color(0xff213864)
            : const Color(0xffdfeaff),
        onPrimaryContainer: dark
            ? const Color(0xffdceaff)
            : const Color(0xff1746c4),
        secondary: dark ? const Color(0xff5fe1d4) : const Color(0xff007878),
        surface: paper,
        surfaceContainerLowest: panel,
        surfaceContainerLow: panel,
        surfaceContainer: dark
            ? const Color(0xff1b2a40)
            : const Color(0xffe7edf6),
        surfaceContainerHigh: dark
            ? const Color(0xff213249)
            : const Color(0xffeff4fc),
        onSurface: dark ? const Color(0xfff2f7ff) : const Color(0xff101c33),
        onSurfaceVariant: dark
            ? const Color(0xffa5b6cf)
            : const Color(0xff56667f),
        outlineVariant: dark
            ? const Color(0xff2a3b54)
            : const Color(0xffdfe6f1),
      );
  final outline = OutlineInputBorder(
    borderRadius: BorderRadius.circular(17),
    borderSide: BorderSide(color: scheme.outlineVariant),
  );
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: paper,
    appBarTheme: AppBarTheme(
      backgroundColor: paper,
      surfaceTintColor: Colors.transparent,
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
          '听澜',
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

/// The artwork stays on the trailing edge, independent of text height.
class TideBanner extends StatelessWidget {
  const TideBanner({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const shade = Color(0xff163bbc);
    return ClipRRect(
      borderRadius: BorderRadius.circular(26),
      child: ColoredBox(
        color: shade,
        child: Stack(
          children: [
            Positioned.fill(
              child: Align(
                alignment: Alignment.centerRight,
                child: AspectRatio(
                  aspectRatio: 1.88,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Image.asset(
                        'assets/brand/tide.jpg',
                        alignment: const Alignment(0, .1),
                        fit: BoxFit.cover,
                        excludeFromSemantics: true,
                      ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [shade, shade.withValues(alpha: .22)],
                            stops: const [0, .72],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            child,
          ],
        ),
      ),
    );
  }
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

class Cover extends StatelessWidget {
  const Cover(this.track, {super.key, this.gateway, this.size = 50});
  final Track track;
  final Gateway? gateway;
  final double size;

  @override
  Widget build(BuildContext context) {
    final fallback = Sleeve(track.key, size: size);
    final service = gateway;
    if (track.source == MusicSource.local ||
        service == null ||
        !service.configured) {
      return fallback;
    }
    final pixels = (size * MediaQuery.devicePixelRatioOf(context))
        .round()
        .clamp(48, 840);
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size > 100 ? 22 : 11),
        child: FutureBuilder<Uint8List?>(
          future: service.artwork(track),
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
              errorBuilder: (_, error, stack) => fallback,
            );
          },
        ),
      ),
    );
  }
}

/// A deterministic record sleeve. Use the same artwork from thumbnail to player.
class Sleeve extends StatelessWidget {
  const Sleeve(this.id, {super.key, this.size = 50});
  final String id;
  final double size;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(size > 100 ? 22 : 11),
    child: CustomPaint(size: Size.square(size), painter: RecordArt.forId(id)),
  );
}

class RecordArt extends CustomPainter {
  const RecordArt(this.seed);
  factory RecordArt.forId(String id) =>
      RecordArt(id.codeUnits.fold(0, (a, b) => (a * 31 + b) & 0x7fffffff));
  List<Color> get colors => swatches[seed % swatches.length];
  final int seed;
  // A miniature landscape of light, sun and flowing ribbons. Each song keeps
  // the same palette and composition at thumbnail and now-playing sizes.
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
    final p = Paint();
    canvas.scale(size.width / 300, size.height / 300);
    canvas.drawRect(
      rect,
      p
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ).createShader(rect),
    );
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
