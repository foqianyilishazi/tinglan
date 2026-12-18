import 'package:flutter/material.dart';

/// A record partly slipped out of a square jacket. No spinning or per-frame
/// effects: the record is purely decorative, even when music is playing.
class RecordSleeve extends StatelessWidget {
  const RecordSleeve({super.key, required this.size, required this.child});
  final double size;
  final Widget child;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size * 1.52,
    height: size,
    child: Stack(
      alignment: Alignment.centerRight,
      children: [
        SizedBox.square(
          dimension: size * .96,
          child: const CustomPaint(painter: _Vinyl()),
        ),
        Positioned(
          left: 0,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(size * .10),
              boxShadow: [
                BoxShadow(
                  color: const Color(0x65061125),
                  blurRadius: size * .14,
                  offset: Offset(size * .05, size * .06),
                ),
              ],
            ),
            child: SizedBox.square(dimension: size, child: child),
          ),
        ),
      ],
    ),
  );
}

class _Vinyl extends CustomPainter {
  const _Vinyl();

  @override
  void paint(Canvas canvas, Size size) {
    final radius = size.width / 2;
    final center = size.center(Offset.zero);
    const ink = Color(0xff0c0d12);
    const sheen = Color(0xff555860);
    final paint = Paint()
      ..shader = const SweepGradient(
        colors: [
          ink,
          sheen,
          ink,
          Color(0xff19191f),
          ink,
          sheen,
          ink,
          Color(0xff19191f),
          ink,
        ],
        stops: [0, .105, .18, .3, .5, .605, .68, .8, 1],
        transform: GradientRotation(-1.2),
      ).createShader(Offset.zero & size);
    canvas.drawCircle(center, radius, paint);
    paint
      ..shader = null
      ..style = PaintingStyle.stroke
      ..strokeWidth = .65;
    for (int groove = 1; groove <= 31; groove++) {
      paint.color = groove % 8 == 0 ? ink : const Color(0x24ffffff);
      canvas.drawCircle(center, radius * (1 - groove * .02), paint);
    }
    paint.style = PaintingStyle.fill;
    canvas.drawCircle(
      center,
      radius * .32,
      paint..color = const Color(0xffffd9a5),
    );
    canvas.drawCircle(center, radius * .064, paint..color = ink);
  }

  @override
  bool shouldRepaint(_Vinyl oldDelegate) => false;
}
