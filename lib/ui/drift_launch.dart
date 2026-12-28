import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/l10n.dart';
import 'style.dart';

/// App entry only, not a route. The audio session and database start once,
/// concurrently with the animation, and must be ready even if the user skips.
class DriftLaunch extends StatefulWidget {
  const DriftLaunch({super.key, required this.initialize});
  final Future<Widget> Function() initialize;

  @override
  State<DriftLaunch> createState() => _DriftLaunchState();
}

class _DriftLaunchState extends State<DriftLaunch>
    with SingleTickerProviderStateMixin {
  late final Future<Widget> _ready = Future.sync(widget.initialize);
  late final _motion =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1350),
      )..addStatusListener((state) {
        if (state == AnimationStatus.completed) {
          setState(() => _finished = true);
        }
      });
  bool _finished = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Decode only the current local artwork, without gating initialization.
    if (!_finished) precacheImage(horizonArt(context), context);
    if (MediaQuery.disableAnimationsOf(context)) {
      _finished = true;
      _motion.stop();
    } else if (!_finished && !_motion.isAnimating) {
      _motion.forward();
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    return FutureBuilder<Widget>(
      future: _ready,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Scaffold(
            body: SafeArea(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    context.l10n.startupError,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
          );
        }
        final splash = _DriftScene(
          motion: reduced ? const AlwaysStoppedAnimation(1.0) : _motion,
          waiting: _finished && !snapshot.hasData,
          skip: _finished ? null : () => _motion.value = 1,
        );
        final reveal = _finished && snapshot.hasData;
        // Let the session restore while the animation plays, without giving
        // it focus or remounting it when the launch surface fades away.
        return TweenAnimationBuilder<double>(
          duration: reduced ? Duration.zero : const Duration(milliseconds: 280),
          curve: Curves.easeOut,
          tween: Tween(end: reveal ? 1.0 : 0.0),
          child: snapshot.data,
          builder: (context, opacity, child) => Stack(
            fit: StackFit.expand,
            children: [
              if (opacity < 1) IgnorePointer(ignoring: reveal, child: splash),
              if (child != null)
                Visibility(
                  key: const ValueKey('active-session'),
                  visible: reveal,
                  maintainState: true,
                  child: Opacity(opacity: opacity, child: child),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _DriftScene extends StatelessWidget {
  const _DriftScene({
    required this.motion,
    required this.waiting,
    required this.skip,
  });
  final Animation<double> motion;
  final bool waiting;
  final VoidCallback? skip;

  @override
  Widget build(BuildContext context) {
    // Match the iOS launch storyboard even while saved preferences load.
    final ios = Theme.of(context).platform == TargetPlatform.iOS;
    final dark =
        (ios
            ? MediaQuery.platformBrightnessOf(context)
            : context.colors.brightness) ==
        Brightness.dark;
    final background = ios
        ? (dark ? const Color(0xff1f2027) : const Color(0xfff8f5f2))
        : (dark ? const Color(0xff091832) : const Color(0xffeaf5ff));
    final shadow = ios ? const Color(0xff006b64) : const Color(0xff005aff);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Semantics(
        label: waiting ? '听澜，正在准备音乐库' : '听澜，跳过启动动画',
        button: skip != null,
        child: GestureDetector(
          onTap: skip,
          behavior: HitTestBehavior.opaque,
          child: ExcludeSemantics(
            child: Scaffold(
              backgroundColor: background,
              body: LayoutBuilder(
                builder: (context, bounds) {
                  final compact = bounds.maxHeight < 430;
                  final lift = compact ? 32.0 : 58.0;
                  final size = compact ? 66.0 : 94.0;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      CustomPaint(painter: _Swell(motion, dark)),
                      Center(
                        child: AnimatedBuilder(
                          animation: motion,
                          child: BrandMark(size: size),
                          builder: (context, mark) {
                            final t = motion.value;
                            final rise = Curves.easeOutCubic.transform(
                              (t * 1.55).clamp(0.0, 1.0),
                            );
                            final bob = math.sin(t * math.pi * 2);
                            return Transform.translate(
                              offset: Offset(4 * bob, -lift * rise - 6 * bob),
                              child: Transform.rotate(
                                angle: bob * .045,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(
                                      size * .235,
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color: shadow.withValues(
                                          alpha: .24 * rise,
                                        ),
                                        blurRadius: 32,
                                        offset: const Offset(0, 12),
                                      ),
                                    ],
                                  ),
                                  child: mark,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      Positioned(
                        top: bounds.maxHeight / 2 + (compact ? 9 : 13),
                        left: 16,
                        right: 16,
                        child: FadeTransition(
                          opacity: motion.drive(
                            CurveTween(
                              curve: const Interval(
                                .22,
                                .64,
                                curve: Curves.easeOut,
                              ),
                            ),
                          ),
                          child: Column(
                            children: [
                              Text(
                                '听澜',
                                textScaler: TextScaler.noScaling,
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: compact ? 26 : 35,
                                  letterSpacing: 4,
                                  height: 1.25,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                waiting ? '正在准备音乐库…' : 'TINGLAN',
                                textScaler: TextScaler.noScaling,
                                style: TextStyle(
                                  color: context.colors.primary,
                                  fontSize: waiting ? 14 : 12,
                                  letterSpacing: waiting ? 1 : 4,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Layered transparent waves share one short-lived ticker with the logo.
/// Straight from the native launch color at t=0; no perpetual idle animation.
class _Swell extends CustomPainter {
  _Swell(this.motion, this.dark) : super(repaint: motion);
  final Animation<double> motion;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final t = motion.value;
    final rise = Curves.easeOutCubic.transform(t);
    final w = size.width;
    final h = size.height;
    final paint = Paint();
    final box = Offset.zero & size;
    final crest = dark ? const Color(0xff54dcff) : Colors.white;
    final blue = dark ? const Color(0xff104df5) : const Color(0xff2356fa);
    final cyan = dark ? const Color(0xff0195ea) : const Color(0xff32d5ff);
    paint.shader = RadialGradient(
      center: const Alignment(0, -.2),
      radius: .92,
      colors: [
        (dark ? const Color(0xff1854aa) : Colors.white).withValues(
          alpha: .76 * rise,
        ),
        cyan.withValues(alpha: .08 * rise),
      ],
    ).createShader(box);
    canvas.drawRect(box, paint);
    paint.shader = null;
    final amplitude = math.min(h * .085, w * .118);
    for (var i = 0; i < 4; i++) {
      final y = h * (1.15 - rise * (.44 - .061 * i));
      final phase = i * 1.82 + t * (i.isEven ? 2.8 : -2.2);
      final path = Path();
      for (var step = 0; step <= 96; step++) {
        final x = step / 96;
        final point =
            y +
            amplitude *
                (math.sin(5.5 * x + phase) + .28 * math.sin(9 * x + phase + t));
        if (step == 0) {
          path.moveTo(0, point);
        } else {
          path.lineTo(w * x, point);
        }
      }
      final surface = Path.from(path)
        ..lineTo(w, h)
        ..lineTo(0, h)
        ..close();
      paint
        ..style = PaintingStyle.fill
        ..shader = LinearGradient(
          begin: i.isOdd ? Alignment.topRight : Alignment.topLeft,
          end: Alignment.bottomCenter,
          colors: [
            crest.withValues(alpha: .55),
            cyan.withValues(alpha: .34),
            blue.withValues(alpha: .38 + .14 * i),
          ],
        ).createShader(surface.getBounds());
      canvas.drawPath(surface, paint);
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..shader = null
        ..color = crest.withValues(alpha: .78);
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_Swell old) => dark != old.dark || motion != old.motion;
}
