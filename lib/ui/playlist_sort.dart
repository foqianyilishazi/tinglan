import 'package:flutter/material.dart';

import '../core/playlist_order.dart';
import '../core/track.dart';
import 'style.dart';

extension on PlaylistOrder {
  String get label => switch (this) {
    PlaylistOrder.original => '原始顺序',
    PlaylistOrder.added => '按添加时间排序',
    PlaylistOrder.newest => '按添加时间倒序',
    PlaylistOrder.track => '按音轨号排序',
    PlaylistOrder.title => '按歌曲名排序',
    PlaylistOrder.titleDescending => '按歌曲名倒序',
    PlaylistOrder.album => '按专辑名排序',
    PlaylistOrder.albumDescending => '按专辑名倒序',
    PlaylistOrder.artist => '按艺术家排序',
    PlaylistOrder.artistDescending => '按艺术家倒序',
  };

  IconData get icon => switch (this) {
    PlaylistOrder.original => Icons.queue_music_rounded,
    PlaylistOrder.added => Icons.schedule_rounded,
    PlaylistOrder.track => Icons.tag_rounded,
    PlaylistOrder.title => Icons.music_note_rounded,
    PlaylistOrder.album => Icons.album_rounded,
    PlaylistOrder.artist => Icons.person_rounded,
    _ => Icons.south_rounded,
  };
}

class PlaylistSortButton extends StatelessWidget {
  const PlaylistSortButton({
    required this.order,
    required this.songs,
    required this.local,
    required this.onChanged,
    super.key,
  });

  final PlaylistOrder order;
  final List<Track> songs;
  final bool local;
  final ValueChanged<PlaylistOrder> onChanged;

  @override
  Widget build(BuildContext context) => Semantics(
    value: order.label,
    child: IconButton(
      tooltip: '歌单排序',
      isSelected: order != PlaylistOrder.original,
      style: IconButton.styleFrom(
        backgroundColor: order == PlaylistOrder.original
            ? null
            : context.colors.primaryContainer,
        foregroundColor: context.colors.primary,
      ),
      onPressed: () => _choose(context),
      icon: const Icon(Icons.sort_rounded),
    ),
  );

  Future<void> _choose(BuildContext context) async {
    final panel = _SortPanel(
      current: order,
      numbered: songs.any((song) => song.trackNumber != null),
      explainSequence: !local && !PlaylistOrder.hasEntryDates(songs),
    );
    final PlaylistOrder? selected;
    if (MediaQuery.sizeOf(context).width >= 720) {
      selected = await showGeneralDialog<PlaylistOrder>(
        context: context,
        barrierDismissible: true,
        barrierLabel: MaterialLocalizations.of(
          context,
        ).modalBarrierDismissLabel,
        transitionDuration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 220),
        pageBuilder: (context, _, _) => Align(
          alignment: Alignment.centerRight,
          child: SizedBox(
            width: 390,
            height: double.infinity,
            child: Material(color: context.colors.surface, child: panel),
          ),
        ),
        transitionBuilder: (_, animation, _, child) => SlideTransition(
          position: Tween(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(animation),
          child: child,
        ),
      );
    } else {
      selected = await showModalBottomSheet<PlaylistOrder>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: context.colors.surface,
        builder: (_) => FractionallySizedBox(heightFactor: .89, child: panel),
      );
    }
    if (context.mounted && selected != null && selected != order) {
      onChanged(selected);
    }
  }
}

class _SortPanel extends StatelessWidget {
  const _SortPanel({
    required this.current,
    required this.numbered,
    required this.explainSequence,
  });
  final PlaylistOrder current;
  final bool numbered;
  final bool explainSequence;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 8, 10, 8),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    '请选择排序方式',
                    style: context.type.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              const CloseButton(),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(8),
            children: [
              if (explainSequence)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  child: Text(
                    '添加时间不全，时间排序将沿用歌单原序或倒序。',
                    style: context.type.bodySmall?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                ),
              for (final mode in PlaylistOrder.values) _option(context, mode),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _option(BuildContext context, PlaylistOrder mode) {
    final selected = mode == current;
    final available = mode != PlaylistOrder.track || numbered;
    return ListTile(
      minTileHeight: 50,
      selected: selected,
      selectedTileColor: context.colors.primaryContainer,
      selectedColor: context.colors.onPrimaryContainer,
      enabled: available,
      leading: Icon(mode.icon),
      title: Text(mode.label),
      subtitle: available ? null : const Text('此歌单没有音轨号'),
      trailing: selected ? const Icon(Icons.check_rounded) : null,
      onTap: available ? () => Navigator.pop(context, mode) : null,
    );
  }
}
