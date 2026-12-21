import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/gateway.dart';
import '../core/l10n.dart';
import '../core/library.dart';
import '../core/track.dart';
import '../playback/player.dart';
import 'style.dart';
import 'tracks.dart';

String queueLengthLabel(Player player) {
  final more = player is PagedPlayer && player.hasQueueTail;
  return '${player.tracks.length}${more ? '+' : ''}';
}

class QueueButton extends StatelessWidget {
  const QueueButton(
    this.player,
    this.gateway,
    this.library, {
    super.key,
    this.expanded = false,
  });

  final Player player;
  final Gateway gateway;
  final Library library;
  final bool expanded;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: '播放队列',
    icon: Icon(
      Icons.queue_music_rounded,
      color: context.colors.onSurfaceVariant,
    ),
    onPressed: () async {
      final owner = ModalRoute.of(context);
      final clear = await showModalBottomSheet<bool>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
        ),
        backgroundColor: context.colors.surface,
        builder: (_) => FractionallySizedBox(
          heightFactor: .76,
          child: SafeArea(
            top: false,
            child: _PlaybackQueue(
              player: player,
              gateway: gateway,
              library: library,
            ),
          ),
        ),
      );
      if (clear == true) await player.stop();
      if (expanded && player.current == null && owner?.isCurrent == true) {
        owner!.navigator?.pop();
      }
    },
  );
}

class _PlaybackQueue extends StatefulWidget {
  const _PlaybackQueue({
    required this.player,
    required this.gateway,
    required this.library,
  });
  final Library library;

  final Player player;
  final Gateway gateway;

  @override
  State<_PlaybackQueue> createState() => _PlaybackQueueState();
}

class _PlaybackQueueState extends State<_PlaybackQueue> {
  ScrollController? _scroll;
  bool _offline = false;
  final _missing = <String>{};

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  // Both open and locate use a fixed, dynamically scaled row extent so a
  // 10,000-song queue jumps directly to the selection without building past rows.
  double _offset(double height, double extent) {
    final player = widget.player;
    return ((player.index + .5) * extent - height / 2).clamp(
      0.0,
      math.max(0.0, player.tracks.length * extent - height),
    );
  }

  Widget _offlineList(List<Track> tracks, double extent) {
    // Match the loaded queue only. No pagination, stream or artwork requests.
    final indices = [
      for (final (i, song) in tracks.indexed)
        if (widget.library.hasOfflineCopy(song) && !_missing.contains(song.key))
          i,
    ];
    if (indices.isEmpty) {
      return Center(
        child: Text(
          _missing.isEmpty
              ? context.l10n.noOfflineSongs
              : context.l10n.offlineFileGone,
          textAlign: TextAlign.center,
        ),
      );
    }
    return ListView.builder(
      key: const ValueKey('offlineQueue'),
      itemCount: indices.length,
      itemExtent: extent,
      itemBuilder: (context, row) {
        final index = indices[row];
        final song = tracks[index];
        return SongRow(
          song: song,
          selected: index == widget.player.index,
          leading: SizedBox(
            width: 44,
            child: Center(
              child: Text(
                '${index + 1}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          onTap: () {
            final player = widget.player;
            if (index >= player.tracks.length ||
                !identical(player.tracks[index], song)) {
              return;
            }
            final path = song.source == MusicSource.local
                ? song.path
                : widget.library.cachedPath(song);
            if (path == null || !File(path).existsSync()) {
              setState(() => _missing.add(song.key));
              return;
            }
            player.skipToQueueItem(index);
            Navigator.pop(context);
          },
        );
      },
    );
  }

  void _locate(double extent) {
    if (_offline) {
      setState(() => _offline = false);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _locate(extent);
      });
      return;
    }
    final scroll = _scroll;
    if (scroll == null || !scroll.hasClients) return;
    final to = _offset(scroll.position.viewportDimension, extent);
    if (MediaQuery.disableAnimationsOf(context) ||
        (to - scroll.offset).abs() > scroll.position.viewportDimension * 2) {
      scroll.jumpTo(to);
    } else {
      scroll.animateTo(
        to,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final scaler = MediaQuery.textScalerOf(context);
    final extent = math.max(
      78.0,
      (scaler.scale(16) + scaler.scale(14)) * 1.6 + 24,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: ListenableBuilder(
        listenable: Listenable.merge([player, if (_offline) widget.library]),
        builder: (context, _) {
          return Column(
            children: [
              Row(
                children: [
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '播放队列 · ${queueLengthLabel(player)}',
                      style: context.type.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: '定位当前歌曲',
                    icon: const Icon(Icons.my_location_rounded),
                    onPressed: player.current == null
                        ? null
                        : () => _locate(extent),
                  ),
                  IconButton(
                    tooltip: '停止并清空',
                    icon: const Icon(Icons.stop_circle_outlined),
                    onPressed: () => Navigator.pop(context, true),
                  ),
                  IconButton(
                    tooltip: '关闭队列',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: FilterChip(
                  selected: _offline,
                  avatar: const Icon(Icons.offline_pin_outlined),
                  label: Text(
                    context.l10n.offlineOnly,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onSelected: (value) => setState(() {
                    _offline = value;
                    _missing.clear();
                  }),
                ),
              ),
              const Divider(height: 12),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) => _list(box.maxHeight, extent),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _list(double height, double extent) {
    final player = widget.player;
    final tracks = player.tracks;
    if (_offline) return _offlineList(tracks, extent);
    if (tracks.isEmpty) return const Center(child: Text('队列已清空'));
    final scroll = _scroll ??= ScrollController(
      initialScrollOffset: _offset(height, extent),
    );
    Widget row(BuildContext context, int i) => SongRow(
      // A queue can contain the very same Track object several times.
      key: ValueKey((tracks[i], i)),
      song: tracks[i],
      gateway: widget.gateway,
      selected: i == player.index,
      leading: i != player.index || player is! QueuePlayer
          ? null
          : SizedBox.square(
              dimension: 50,
              child: Icon(
                Icons.equalizer_rounded,
                color: context.colors.primary,
              ),
            ),
      onTap: () {
        player.skipToQueueItem(i);
        Navigator.pop(context);
      },
      trailing: player is QueuePlayer ? _actions(player, i) : null,
    );
    if (player is! QueuePlayer) {
      return ListView.builder(
        controller: scroll,
        itemCount: tracks.length,
        itemExtent: extent,
        itemBuilder: row,
      );
    }
    return ReorderableListView.builder(
      scrollController: scroll,
      buildDefaultDragHandles: false,
      itemExtent: extent,
      itemCount: tracks.length,
      itemBuilder: row,
      onReorder: (from, to) {
        if (from < to) to--;
        if (from != to) player.move(from, to);
      },
    );
  }

  Widget _actions(QueuePlayer editor, int index) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      IconButton(
        onPressed: () async {
          final sheet = ModalRoute.of(context);
          await editor.removeAt(index);
          if (editor.tracks.isEmpty && sheet?.isCurrent == true) {
            sheet!.navigator?.pop();
          }
        },
        tooltip: '从队列移除',
        icon: const Icon(Icons.remove_circle_outline_rounded, size: 21),
        color: context.colors.onSurfaceVariant,
      ),
      ReorderableDragStartListener(
        index: index,
        child: Tooltip(
          message: '拖动排序',
          child: MouseRegion(
            cursor: SystemMouseCursors.grab,
            child: SizedBox.square(
              dimension: 48,
              child: Icon(
                Icons.drag_handle_rounded,
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    ],
  );
}
