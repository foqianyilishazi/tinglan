import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../playback/player.dart';
import 'style.dart';
import 'tracks.dart';

bool isDesktopPlayer(BuildContext context) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => true,
      _ => false,
    };

// The keyboard must never advance past a disabled skip button.
bool canSkipTrack(Player player, {required bool forward}) =>
    (forward && player is PagedPlayer && player.hasQueueTail) ||
    player.repeat == RepeatMode.all ||
    (player.repeat == RepeatMode.shuffle && player.tracks.length > 1) ||
    (forward ? player.index + 1 < player.tracks.length : player.index > 0);

Future<void> _adjust(BuildContext context, Future<void> action) async {
  try {
    await action;
  } catch (_) {
    if (context.mounted) notice(context, '音量调节失败，请重试');
  }
}

/// Scoped to the library and full player routes, never the entire app.
class DesktopPlaybackShortcuts extends StatelessWidget {
  const DesktopPlaybackShortcuts({
    super.key,
    required this.player,
    required this.child,
  });

  final Player player;
  final Widget child;

  KeyEventResult _handle(BuildContext context, KeyEvent event) {
    final focus = FocusManager.instance.primaryFocus?.context;
    if (event is KeyUpEvent ||
        player.current == null ||
        ModalRoute.isCurrentOf(context) != true ||
        focus?.findAncestorWidgetOfExactType<EditableText>() != null) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    final mac = Theme.of(context).platform == TargetPlatform.macOS;
    final key = event.logicalKey;
    if (keys.isAltPressed ||
        (mac ? keys.isControlPressed : keys.isMetaPressed)) {
      return KeyEventResult.ignored;
    }
    final command = mac ? keys.isMetaPressed : keys.isControlPressed;
    if (!command) {
      if (key != LogicalKeyboardKey.space || keys.isShiftPressed) {
        return KeyEventResult.ignored;
      }
      if (event is KeyDownEvent) player.manualToggle();
      return KeyEventResult.handled;
    }
    final audio = player;
    if (keys.isShiftPressed) {
      if (key != LogicalKeyboardKey.keyM || audio is! VolumePlayer) {
        return KeyEventResult.ignored;
      }
      if (event is KeyDownEvent) _adjust(context, audio.toggleMute());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      final next = key == LogicalKeyboardKey.arrowRight;
      if (event is KeyDownEvent && canSkipTrack(player, forward: next)) {
        next ? player.skipToNext() : player.skipToPrevious();
      }
      return KeyEventResult.handled;
    }
    if (audio is VolumePlayer &&
        (key == LogicalKeyboardKey.arrowUp ||
            key == LogicalKeyboardKey.arrowDown)) {
      final step = key == LogicalKeyboardKey.arrowUp ? 5 : -5;
      final percent = (audio.volume * 100).round() + step;
      _adjust(context, audio.setVolume(percent.clamp(0, 100) / 100));
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) => !isDesktopPlayer(context)
      ? child
      : FocusScope(
          autofocus: true,
          onKeyEvent: (_, event) => _handle(context, event),
          child: child,
        );
}

IconData _speaker(double level) => level == 0
    ? Icons.volume_off_rounded
    : level < .5
    ? Icons.volume_down_rounded
    : Icons.volume_up_rounded;

class DesktopVolumeButton extends StatelessWidget {
  const DesktopVolumeButton(this.player, {super.key});

  final VolumePlayer player;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    style: MenuStyle(
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      padding: const WidgetStatePropertyAll(EdgeInsets.all(8)),
    ),
    menuChildren: [SizedBox(width: 252, child: DesktopVolumeSlider(player))],
    builder: (context, controller, _) => StreamBuilder<double>(
      stream: player.volumeStream,
      initialData: player.volume,
      builder: (context, snapshot) => Semantics(
        value: '${(snapshot.requireData * 100).round()}%',
        child: IconButton(
          tooltip: '音量',
          icon: Icon(_speaker(snapshot.requireData)),
          onPressed: controller.isOpen ? controller.close : controller.open,
        ),
      ),
    ),
  );
}

class DesktopVolumeSlider extends StatelessWidget {
  const DesktopVolumeSlider(this.player, {super.key});

  final VolumePlayer player;

  @override
  Widget build(BuildContext context) => StreamBuilder<double>(
    stream: player.volumeStream,
    initialData: player.volume,
    builder: (context, snapshot) {
      final volume = snapshot.requireData.clamp(0.0, 1.0);
      String percent(double value) => '${(value * 100).round()}%';
      return Row(
        children: [
          IconButton(
            tooltip: volume == 0 ? '取消静音' : '静音',
            onPressed: () => _adjust(context, player.toggleMute()),
            icon: Icon(_speaker(volume), size: 21),
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                trackShape: const RoundedRectSliderTrackShape(),
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                activeTrackColor: context.colors.onSurfaceVariant,
                thumbColor: context.colors.onSurfaceVariant,
                inactiveTrackColor: context.colors.onSurface.withValues(
                  alpha: .13,
                ),
              ),
              child: Semantics(
                label: '播放音量',
                child: SizedBox(
                  height: 40,
                  child: Slider(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    value: volume,
                    semanticFormatterCallback: percent,
                    onChanged: (value) =>
                        _adjust(context, player.setVolume(value)),
                  ),
                ),
              ),
            ),
          ),
          SizedBox(
            width: 52,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                percent(volume),
                style: context.type.labelMedium?.copyWith(
                  color: context.colors.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}
