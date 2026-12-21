import 'package:flutter/material.dart';

import '../core/gateway.dart';
import '../core/track.dart';
import '../playback/player.dart';
import 'style.dart';

/// Preview the actual, account-specific history. Playing from here keeps
/// the remainder of the immutable list, including titles not on screen.
class RecentShelf extends StatelessWidget {
  const RecentShelf({
    super.key,
    required this.songs,
    required this.player,
    required this.gateway,
    required this.open,
  });

  final List<Track> songs;
  final Player player;
  final Gateway gateway;
  final VoidCallback open;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final scale = MediaQuery.textScalerOf(context);
      final columns = (box.maxWidth / (148 + scale.scale(14) * 5))
          .floor()
          .clamp(1, 4);
      const gap = 12.0;
      final width = (box.maxWidth - gap * (columns - 1)) / columns;
      final count = songs.length.clamp(0, columns == 1 ? 2 : columns);
      return Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '最近播放',
                  style: context.type.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    fontSize: box.maxWidth >= 550 ? 22 : 19,
                  ),
                ),
                TextButton.icon(
                  onPressed: open,
                  iconAlignment: IconAlignment.end,
                  label: Text('全部 ${songs.length} 首'),
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (var i = 0; i < count; i++)
                  SizedBox(width: width, child: _item(context, i)),
              ],
            ),
          ],
        ),
      );
    },
  );

  Widget _item(BuildContext context, int i) {
    final song = songs[i];
    final active = player.current?.key == song.key;
    final colors = context.colors;
    return Material(
      color: active ? colors.primaryContainer : colors.surfaceContainer,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => active ? player.manualToggle() : player.start(songs, i),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 12, 8),
          child: Row(
            children: [
              Cover(song, gateway: gateway, size: 54),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      song.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.type.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      song.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.type.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (active)
                Icon(
                  player.playing
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  color: colors.primary,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
