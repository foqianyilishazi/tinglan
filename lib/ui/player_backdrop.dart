import 'package:flutter/material.dart';

import '../core/app_preferences.dart';
import '../core/gateway.dart';
import '../core/track.dart';
import 'style.dart';

/// Sample the cached cover once per song, never on progress ticks. Local
/// artwork uses exactly the palette painted on its corresponding sleeve.
class PlayerBackdrop extends StatefulWidget {
  const PlayerBackdrop({
    super.key,
    required this.track,
    required this.gateway,
    required this.child,
  });

  final Track? track;
  final Gateway gateway;
  final Widget child;

  @override
  State<PlayerBackdrop> createState() => _PlayerBackdropState();
}

class _PlayerBackdropState extends State<PlayerBackdrop> {
  late List<Color> _colors;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void didUpdateWidget(PlayerBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track != widget.track ||
        oldWidget.gateway != widget.gateway) {
      _refresh();
    }
  }

  void _refresh() {
    final revision = ++_revision;
    final track = widget.track;
    _colors = RecordArt.forId(track?.key ?? '').colors;
    if (track != null &&
        track.source != MusicSource.local &&
        widget.gateway.canAccess(track)) {
      _sample(track, revision);
    }
  }

  Future<void> _sample(Track track, int revision) async {
    try {
      final bytes = await widget.gateway.artwork(track);
      if (!mounted || revision != _revision || bytes == null || bytes.isEmpty) {
        return;
      }
      final scheme = await ColorScheme.fromImageProvider(
        provider: ResizeImage(MemoryImage(bytes), width: 48, height: 48),
      );
      if (!mounted || revision != _revision) return;
      setState(
        () => _colors = [
          scheme.primary,
          scheme.tertiary,
          scheme.primaryContainer,
        ],
      );
    } catch (_) {
      // Missing or invalid artwork should not affect playback or controls.
    }
  }

  @override
  Widget build(BuildContext context) {
    final base = context.colors.surface;
    final solid =
        MediaQuery.highContrastOf(context) ||
        !context.prefs.dynamicPlayerBackdrop;
    final dark = context.colors.brightness == Brightness.dark;
    final duration = solid || MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 580);
    final wide = MediaQuery.sizeOf(context).width >= 680;
    final glow = _colors[1];
    // Put the strongest light behind the cover, not under the lyrics.
    // No continuously animated filter or full-resolution background bitmap.
    return AnimatedContainer(
      curve: Curves.easeOutCubic,
      duration: duration,
      decoration: BoxDecoration(
        color: base,
        gradient: solid
            ? null
            : LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.lerp(base, _colors[0], dark ? .32 : .17)!,
                  Color.lerp(base, _colors[1], .06)!,
                  base,
                  Color.lerp(base, _colors[2], dark ? .12 : .24)!,
                ],
                stops: const [0, .35, .7, 1],
              ),
      ),
      child: AnimatedContainer(
        curve: Curves.easeOutCubic,
        duration: duration,
        decoration: BoxDecoration(
          gradient: solid
              ? null
              : RadialGradient(
                  center: wide
                      ? const Alignment(-.48, .04)
                      : const Alignment(0, -.44),
                  radius: .8,
                  colors: [
                    glow.withValues(alpha: dark ? .32 : .24),
                    glow.withValues(alpha: 0),
                  ],
                ),
        ),
        child: widget.child,
      ),
    );
  }
}
