import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/gateway.dart';
import '../playback/player.dart';
import 'style.dart';

/// Window-local UIKit points are Flutter logical pixels. Ignore a stale
/// geometry event while the two sides of a rotation catch up with each other.
class DuoViewport extends StatelessWidget {
  const DuoViewport({
    super.key,
    required this.child,
    required this.companion,
    this.regions,
  });

  final Widget child;
  final Widget companion;
  final Stream<Object?>? regions;
  static final _native = const EventChannel(
    'app.openm/display-regions',
  ).receiveBroadcastStream();

  static bool isSplit(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_DuoLayout>()?.split ?? false;

  static AxisDirection? navigationEdgeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_DuoLayout>()?.edge;

  @override
  Widget build(BuildContext context) => StreamBuilder<Object?>(
    stream: regions ?? _native,
    builder: (context, snapshot) {
      final media = MediaQuery.of(context);
      final screen = Offset.zero & media.size;
      final data = snapshot.data;
      final (fold, cameras, edge) = switch (data) {
        {
          'width': final num w,
          'height': final num h,
          'division': final division,
          'occlusions': final occlusions,
        }
            when (media.size.width - w).abs() < 1 &&
                (media.size.height - h).abs() < 1 =>
          (
            _rect(division),
            occlusions,
            switch (data['verticalBar']) {
              'left' => AxisDirection.left,
              'right' => AxisDirection.right,
              _ => null,
            },
          ),
        _ => (null, null, null),
      };
      final panes = _divide(screen, fold, media.viewInsets.bottom, edge);
      final secondary = panes.secondary;

      Widget pane(Rect area, Widget content) {
        final local = media
            .removeDisplayFeatures(area)
            .copyWith(size: area.size);
        return Positioned.fromRect(
          rect: area,
          child: ClipRect(
            child: MediaQuery(
              data: _avoidCameras(local, cameras, area),
              child: content,
            ),
          ),
        );
      }

      // Keep the Navigator at the same element path, even while a dialog or
      // keyboard is open. Overlays use the same local bounds as their route.
      return ColoredBox(
        color: Theme.of(context).colorScheme.surface,
        child: Stack(
          children: [
            pane(
              panes.primary,
              _DuoLayout(split: secondary != null, edge: edge, child: child),
            ),
            if (secondary != null)
              pane(secondary, Material(child: SafeArea(child: companion))),
          ],
        ),
      );
    },
  );
}

class _DuoLayout extends InheritedWidget {
  const _DuoLayout({
    required this.split,
    required this.edge,
    required super.child,
  });
  final bool split;
  final AxisDirection? edge;

  @override
  bool updateShouldNotify(_DuoLayout oldWidget) =>
      split != oldWidget.split || edge != oldWidget.edge;
}

Rect? _rect(Object? raw) {
  if (raw case [final num x, final num y, final num r, final num b]) {
    final rect = Rect.fromLTRB(
      x.toDouble(),
      y.toDouble(),
      r.toDouble(),
      b.toDouble(),
    );
    if (rect.isFinite && !rect.isEmpty) return rect;
  }
  return null;
}

({Rect primary, Rect? secondary}) _divide(
  Rect screen,
  Rect? fold,
  double ime,
  AxisDirection? edge,
) {
  final flat = (primary: screen, secondary: null);
  if (fold == null || !screen.overlaps(fold)) return flat;
  final band = screen.intersect(fold);
  final vertical = band.height > band.width;
  final a = vertical
      ? Rect.fromLTRB(0, 0, band.left, screen.bottom)
      : Rect.fromLTRB(0, 0, screen.right, band.top);
  final b = vertical
      ? Rect.fromLTRB(band.right, 0, screen.right, screen.bottom)
      : Rect.fromLTRB(0, band.bottom, screen.right, screen.bottom);
  // Follow the system bar in book pose and prefer the bottom face in desk
  // pose. Avoid a keyboard-covered pane or a sliver in Split View.
  final useFirst = vertical
      ? (edge == AxisDirection.left && a.width >= 320) ||
            (b.width < 320 && a.width > b.width)
      : (ime > 0 && a.height >= 320) || (b.height < 360 && a.height > b.height);
  final primary = useFirst ? a : b;
  final other = useFirst ? b : a;
  if (primary.isEmpty) return flat;
  return (
    primary: primary,
    secondary: other.shortestSide >= 160 ? other : null,
  );
}

MediaQueryData _avoidCameras(MediaQueryData media, Object? cameras, Rect area) {
  if (cameras is! List || cameras.isEmpty) return media;
  var safe = media.viewPadding;
  for (final value in cameras) {
    final camera = _rect(value);
    if (camera == null || !safe.deflateRect(area).overlaps(camera)) continue;
    final r = camera.intersect(area);
    final top = r.bottom - area.top;
    final left = r.right - area.left;
    final bottom = area.bottom - r.top;
    final right = area.right - r.left;
    final shortest = math.min(math.min(top, bottom), math.min(left, right));
    if (shortest == top) {
      safe = safe.copyWith(top: math.max(top, safe.top));
    } else if (shortest == bottom) {
      safe = safe.copyWith(bottom: math.max(bottom, safe.bottom));
    } else if (shortest == left) {
      safe = safe.copyWith(left: math.max(left, safe.left));
    } else {
      safe = safe.copyWith(right: math.max(right, safe.right));
    }
  }
  if (safe == media.viewPadding) return media;
  return media.copyWith(
    viewPadding: safe,
    padding: EdgeInsets.only(
      left: math.max(0, safe.left - media.viewInsets.left),
      top: math.max(0, safe.top - media.viewInsets.top),
      right: math.max(0, safe.right - media.viewInsets.right),
      bottom: math.max(0, safe.bottom - media.viewInsets.bottom),
    ),
  );
}

/// Decorative face only. The interactive player remains the sole owner of
/// playback commands, position subscriptions and the accessibility controls.
class DuoArtwork extends StatelessWidget {
  const DuoArtwork({super.key, required this.player, required this.gateway});
  final Player player;
  final Gateway? Function() gateway;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final song = player.current;
        return LayoutBuilder(
          builder: (context, box) {
            final labels =
                song != null &&
                box.maxHeight >= 300 &&
                MediaQuery.textScalerOf(context).scale(18) <= 34;
            final extent = math.min(
              440.0,
              math.min(box.maxWidth - 48, box.maxHeight - (labels ? 154 : 48)),
            );
            if (extent < 48) return const SizedBox.shrink();
            return Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (song == null)
                  DefaultCover(size: extent)
                else
                  Cover(song, gateway: gateway(), size: extent),
                if (labels) ...[
                  const SizedBox(height: 16),
                  for (final text in [song.title, song.artist])
                    if (text.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: Text(
                          text,
                          style: Theme.of(context).textTheme.titleMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                ],
              ],
            );
          },
        );
      },
    ),
  );
}
