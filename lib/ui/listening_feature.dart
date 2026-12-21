import 'package:flutter/material.dart';

import '../core/gateway.dart';
import '../core/track.dart';
import 'record_sleeve.dart';
import 'style.dart';

/// Browsing the selection is independent of playback. The shell owns both the
/// selected index and the queue; this view only plays on an explicit tap.
class ListeningFeature extends StatelessWidget {
  const ListeningFeature({
    super.key,
    required this.song,
    required this.gateway,
    required this.caption,
    required this.action,
    required this.onPlay,
    this.playing = false,
    this.progress,
    this.resumePosition,
    this.onBrowse,
  });

  final Track song;
  final Gateway gateway;
  final String caption;
  final String action;
  final VoidCallback onPlay;
  final bool playing;
  final String? progress;
  final Duration? resumePosition;
  final ValueChanged<int>? onBrowse;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final width = box.maxWidth;
      final wide = width >= 550;
      final scale = MediaQuery.textScalerOf(context);
      final stacked = width < 490 + scale.scale(16) * 7;
      if (stacked && resumePosition != null) {
        final elapsed = resumePosition!.inMilliseconds;
        final total = song.duration?.inMilliseconds ?? 0;
        final coverSize = (width * .24).clamp(56.0, 96.0);
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                caption,
                style: context.type.labelLarge?.copyWith(
                  color: context.colors.primary,
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Cover(song, gateway: gateway, size: coverSize),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          song.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.type.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                            height: 1.15,
                          ),
                        ),
                        if (song.artist.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            song.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.type.bodyMedium?.copyWith(
                              color: context.colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (elapsed > 0 && elapsed < total) ...[
                LinearProgressIndicator(
                  value: elapsed / total,
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 12),
              ],
              FilledButton.icon(
                onPressed: onPlay,
                style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text(action),
              ),
              if (progress != null) ...[
                const SizedBox(height: 8),
                Text(
                  progress!,
                  textAlign: TextAlign.center,
                  style: context.type.bodySmall,
                ),
              ],
            ],
          ),
        );
      }
      final dark = context.colors.brightness == Brightness.dark;
      final contrast = MediaQuery.highContrastOf(context);
      final inset = wide ? 32.0 : 18.0;
      final size = (width * (wide ? .23 : .26)).clamp(64.0, 186.0);
      final browse = onBrowse;
      final controls = Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton.icon(
            onPressed: onPlay,
            style: FilledButton.styleFrom(
              textStyle: context.type.labelLarge?.copyWith(
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
              backgroundColor: Colors.white,
              foregroundColor: const Color(0xff172554),
              minimumSize: const Size(92, 44),
              padding: EdgeInsets.symmetric(
                horizontal: wide ? 21 : 14,
                vertical: 10,
              ),
            ),
            icon: Icon(
              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: 23,
            ),
            label: Text(action),
          ),
          if (browse != null)
            for (final direction in [-1, 1])
              IconButton(
                tooltip: direction < 0 ? '浏览上一首推荐' : '浏览下一首推荐',
                onPressed: () => browse(direction),
                style: IconButton.styleFrom(
                  backgroundColor: contrast
                      ? const Color(0xff172554)
                      : const Color(0x4010214b),
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Color(0x5effffff)),
                ),
                icon: Icon(
                  direction < 0
                      ? Icons.chevron_left_rounded
                      : Icons.chevron_right_rounded,
                ),
              ),
        ],
      );
      final secondary = [
        if (song.artist.isNotEmpty) song.artist,
        if (wide && song.album.isNotEmpty) song.album,
      ].join('  ·  ');
      final info = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(
                Icons.graphic_eq_rounded,
                color: Colors.white,
                size: 18,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  caption,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: wide ? 12 : 7),
          Text(
            song.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: wide ? 36 : 24,
              fontWeight: FontWeight.w800,
              height: 1.18,
            ),
          ),
          if (secondary.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              secondary,
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
              style: TextStyle(
                fontSize: wide ? 16 : 14,
                color: const Color(0xffedf2ff),
              ),
            ),
          ],
          if (!stacked) ...[
            if (progress != null) ...[
              const SizedBox(height: 6),
              Text(progress!),
            ],
            const SizedBox(height: 22),
            controls,
          ],
        ],
      );
      final record = Transform.rotate(
        angle: -.09,
        child: RecordSleeve(
          size: size,
          child: AnimatedSwitcher(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 200),
            child: Cover(
              song,
              key: ValueKey(song.key),
              gateway: gateway,
              size: size,
            ),
          ),
        ),
      );
      double distance = 0;
      return GestureDetector(
        onHorizontalDragStart: browse == null ? null : (_) => distance = 0,
        onHorizontalDragUpdate: browse == null
            ? null
            : (event) => distance += event.delta.dx,
        onHorizontalDragEnd: browse == null
            ? null
            : (event) {
                final velocity = event.primaryVelocity ?? 0;
                if (distance.abs() >= 48 || velocity.abs() >= 90) {
                  final direction = distance.abs() >= 48 ? distance : velocity;
                  browse(direction < 0 ? 1 : -1);
                }
              },
        child: ClipRRect(
          borderRadius: BorderRadius.circular(wide ? 24 : 20),
          child: CustomPaint(
            painter: _Tide(dark, contrast),
            child: Material(
              type: MaterialType.transparency,
              child: DefaultTextStyle(
                style: context.type.bodyMedium!.copyWith(color: Colors.white),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    inset,
                    wide ? 30 : 20,
                    wide ? 44 : 18,
                    wide ? 30 : 16,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(child: info),
                          const SizedBox(width: 12),
                          record,
                        ],
                      ),
                      if (stacked) ...[
                        if (progress != null) ...[
                          const SizedBox(height: 12),
                          Text(progress!),
                        ],
                        const SizedBox(height: 16),
                        controls,
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// Silkscreen waves echo the curves of the app icon. Keep the left half
/// quiet for text and place the brightest reflections behind the record.
class _Tide extends CustomPainter {
  const _Tide(this.dark, this.contrast);
  final bool dark;
  final bool contrast;

  @override
  void paint(Canvas canvas, Size size) {
    final area = Offset.zero & size;
    if (contrast) {
      canvas.drawColor(const Color(0xff14224d), BlendMode.srcOver);
      return;
    }
    final paint = Paint();
    canvas.drawRect(
      area,
      paint
        ..shader = LinearGradient(
          begin: const Alignment(-1, .3),
          end: const Alignment(1, -.4),
          colors: dark
              ? const [
                  Color(0xff111f51),
                  Color(0xff283c87),
                  Color(0xff705ba8),
                  Color(0xffb48090),
                ]
              : const [
                  Color(0xff142978),
                  Color(0xff304eb9),
                  Color(0xff877ade),
                  Color(0xffffbf9b),
                ],
          stops: const [0, .43, .77, 1],
        ).createShader(area),
    );
    final w = size.width;
    final h = size.height;
    final swell = Path()
      ..moveTo(0, .95 * h)
      ..cubicTo(.44 * w, 1.17 * h, .65 * w, -.04 * h, w, .29 * h)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(
      swell,
      paint
        ..shader = const LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomCenter,
          colors: [Color(0xbb85e8ff), Color(0x003e45de)],
        ).createShader(area),
    );
    paint
      ..style = PaintingStyle.stroke
      ..strokeWidth = .8
      ..shader = const LinearGradient(
        colors: [Color(0x00ffffff), Color(0x22ffffff), Color(0x88ffffff)],
        stops: [0, .54, 1],
      ).createShader(area);
    for (var i = 0; i < 26; i++) {
      final d = i / 25;
      canvas.drawPath(
        Path()
          ..moveTo(0, (.62 + d * .52) * h)
          ..cubicTo(
            .43 * w,
            (1.38 - d * .66) * h,
            .49 * w,
            (.01 + d * 1.7) * h,
            w,
            (.65 - d * .55) * h,
          ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_Tide oldDelegate) =>
      oldDelegate.dark != dark || oldDelegate.contrast != contrast;
}
