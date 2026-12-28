import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/gateway.dart';
import '../core/l10n.dart';
import '../core/library.dart';
import '../core/track.dart';
import '../playback/player.dart';
import 'playlist_filter.dart';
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
    tooltip: context.l10n.queueTitle,
    icon: Icon(
      Icons.queue_music_rounded,
      color: context.colors.onSurfaceVariant,
    ),
    onPressed: () async {
      final owner = ModalRoute.of(context);
      await showModalBottomSheet<void>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
        ),
        backgroundColor: context.colors.surface,
        builder: (context) {
          final keyboard = MediaQuery.viewInsetsOf(context).bottom;
          return Padding(
            padding: EdgeInsets.only(bottom: keyboard),
            child: FractionallySizedBox(
              heightFactor: keyboard > 0 ? 1 : .76,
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
        },
      );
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

enum _QueueAction { next, remove }

class _PlaybackQueueState extends State<_PlaybackQueue> {
  ScrollController? _scroll;
  final _input = TextEditingController();
  bool _searching = false;
  bool _offline = false;
  final _missing = <String>{};
  late List<Track> _offlineTracks;
  bool _hasMissingMatch = false;
  late List<Track> _tracks = widget.player.tracks;
  List<int>? _indices;
  bool get _filtered => _searching || _offline;

  @override
  void initState() {
    super.initState();
    _offlineTracks = widget.library.tracks;
    widget.player.addListener(_playerChanged);
    widget.library.addListener(_libraryChanged);
  }

  @override
  void dispose() {
    widget.player.removeListener(_playerChanged);
    widget.library.removeListener(_libraryChanged);
    _input.dispose();
    _scroll?.dispose();
    super.dispose();
  }

  void _playerChanged() {
    setState(() {
      // Playback updates reuse the same immutable queue. Only rescan on edits
      // and page arrivals, not when the cursor or playback state changes.
      if (!identical(_tracks, widget.player.tracks)) _filter();
    });
  }

  void _libraryChanged() {
    // History and progress notifications don't change offline availability.
    if (identical(_offlineTracks, widget.library.tracks)) return;
    _offlineTracks = widget.library.tracks;
    _missing.clear();
    if (_offline) setState(_filter);
  }

  void _filter() {
    _tracks = widget.player.tracks;
    final query = _input.text.trim();
    final matches = query.isEmpty ? null : trackMatcher(query);
    _hasMissingMatch = false;
    if (!_offline && matches == null) {
      _indices = null;
      return;
    }
    final indices = <int>[];
    for (final (i, song) in _tracks.indexed) {
      if (_offline && !widget.library.hasOfflineCopy(song)) continue;
      if (matches != null && !matches(song)) continue;
      if (_offline && _missing.contains(song.key)) {
        _hasMissingMatch = true;
      } else {
        indices.add(i);
      }
    }
    _indices = indices;
  }

  void _update({bool? search, bool? offline, bool clear = false}) {
    setState(() {
      _searching = search ?? _searching;
      _offline = offline ?? _offline;
      if (!_searching || clear) _input.clear();
      _filter();
    });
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

  void _locate(double extent) {
    if (_filtered) {
      _update(search: false, offline: false);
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

  void _play(List<Track> tracks, int index) {
    if (!identical(tracks, widget.player.tracks)) return;
    if (_offline) {
      // Only touch the filesystem for the chosen row, never during a scan.
      final song = tracks[index];
      final path = song.source == MusicSource.local
          ? song.path
          : widget.library.cachedPath(song);
      if (path == null || !File(path).existsSync()) {
        setState(() {
          _missing.add(song.key);
          _filter();
        });
        return;
      }
    }
    widget.player.skipToQueueItem(index);
    Navigator.pop(context);
  }

  Future<void> _remove(List<Track> tracks, {int? slot}) async {
    final player = widget.player;
    final sheet = ModalRoute.of(context);
    if (tracks.isEmpty || !identical(tracks, player.tracks)) return;
    if (slot == null || tracks.length == 1) {
      final strings = context.l10n;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(strings.queueStopTitle),
          content: Text(strings.queueStopWarning),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(strings.cancel),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: context.colors.error,
                foregroundColor: context.colors.onError,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(strings.queueStop),
            ),
          ],
        ),
      );
      // A replacement queue can contain the exact same songs. Validate the
      // snapshot here, without another await between the check and stop().
      if (confirmed != true ||
          !mounted ||
          sheet?.isCurrent != true ||
          !identical(tracks, player.tracks)) {
        return;
      }
    }
    if (slot == null) {
      await player.stop();
    } else {
      await (player as QueuePlayer).removeAt(slot);
    }
    if (player.tracks.isEmpty && sheet?.isCurrent == true) {
      sheet!.navigator?.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final extent = math.max(
      78.0,
      (scaler.scale(16) + scaler.scale(14)) * 1.6 + 24,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: LayoutBuilder(
        builder: (context, box) => Column(
          children: [
            // Reserve one full result when possible. On short landscape
            // screens, allow both the controls and the list to scroll.
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: (box.maxHeight - extent).clamp(
                  box.maxHeight * .45,
                  box.maxHeight * .7,
                ),
              ),
              child: SingleChildScrollView(
                primary: false,
                child: _header(
                  extent,
                  compact: _searching && box.maxHeight < 3 * extent,
                ),
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) => _list(box.maxHeight, extent),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(double extent, {required bool compact}) {
    final strings = context.l10n;
    final player = widget.player;
    final tracks = _tracks;
    final total = queueLengthLabel(player);
    return Column(
      children: [
        Row(
          children: [
            if (_searching) ...[
              IconButton(
                tooltip: strings.queueSearchClose,
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => _update(search: false),
              ),
              Expanded(child: _searchField(compact)),
            ] else ...[
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${strings.queueTitle} · $total',
                  style: context.type.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            IconButton(
              tooltip: strings.queueLocate,
              icon: const Icon(Icons.my_location_rounded),
              onPressed: player.current == null ? null : () => _locate(extent),
            ),
            if (!_searching) ...[
              IconButton(
                tooltip: strings.queueStop,
                icon: const Icon(Icons.stop_circle_outlined),
                onPressed: tracks.isEmpty ? null : () => _remove(tracks),
              ),
              IconButton(
                tooltip: strings.queueClose,
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ],
        ),
        if (_searching) SizedBox(height: compact ? 4 : 6),
        _filterBar(total, compact: compact),
        Divider(height: compact ? 6 : 12),
      ],
    );
  }

  Widget _searchField(bool compact) {
    final strings = context.l10n;
    return TextField(
      controller: _input,
      autofocus: true,
      textInputAction: TextInputAction.search,
      onChanged: (_) => _update(),
      decoration: InputDecoration(
        hintText: strings.queueSearchHint,
        hintMaxLines: 1,
        isDense: true,
        contentPadding: EdgeInsets.symmetric(
          horizontal: 14,
          vertical: compact ? 4 : 12,
        ),
        filled: true,
        fillColor: context.colors.surfaceContainerHigh,
        suffixIcon: _input.text.isEmpty
            ? null
            : IconButton(
                tooltip: strings.queueSearchClear,
                onPressed: () => _update(clear: true),
                icon: const Icon(Icons.cancel_rounded, size: 20),
              ),
      ),
    );
  }

  Widget _filterBar(String total, {required bool compact}) {
    final strings = context.l10n;
    final chip = FilterChip(
      selected: _offline,
      avatar: const Icon(Icons.offline_pin_outlined),
      tooltip: compact ? strings.offlineOnly : null,
      padding: compact ? const EdgeInsets.all(4) : null,
      labelStyle: compact ? context.type.labelMedium : null,
      label: compact
          ? FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                strings.queueOffline,
                semanticsLabel: strings.offlineOnly,
              ),
            )
          : Text(
              strings.offlineOnly,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
      onSelected: (value) => _update(offline: value),
    );
    final count = FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        '${_indices?.length ?? _tracks.length} / $total',
        style: context.type.labelMedium?.copyWith(
          color: context.colors.onSurfaceVariant,
        ),
      ),
    );
    if (compact) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(child: chip),
          const SizedBox(width: 8),
          Flexible(child: count),
        ],
      );
    }
    return Row(
      children: [
        Expanded(
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [chip, if (_filtered) count],
          ),
        ),
        if (!_searching)
          IconButton(
            tooltip: strings.queueSearch,
            icon: const Icon(Icons.search_rounded),
            onPressed: () => _update(search: true),
          ),
      ],
    );
  }

  Widget _list(double height, double extent) {
    final player = widget.player;
    final tracks = _tracks;
    final indices = _indices;
    final filtered = _filtered;
    final count = indices?.length ?? tracks.length;
    if (count == 0) {
      final strings = context.l10n;
      final message = tracks.isEmpty
          ? strings.queueEmpty
          : _hasMissingMatch
          ? strings.offlineFileGone
          : _input.text.trim().isNotEmpty
          ? strings.queueNoMatch
          : strings.noOfflineSongs;
      return Center(
        child: SingleChildScrollView(
          child: Text(message, textAlign: TextAlign.center),
        ),
      );
    }
    final next = player is QueuePlayer ? player.nextQueueIndex : null;
    Widget row(BuildContext context, int row) {
      final i = indices?[row] ?? row;
      final selected = i == player.index;
      return SongRow(
        // A queue can contain the very same Track object several times.
        key: ValueKey((tracks[i], i)),
        song: tracks[i],
        gateway: filtered ? null : widget.gateway,
        selected: selected,
        leading: filtered || i == next || (selected && player is QueuePlayer)
            ? SizedBox(
                width: 44,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (filtered)
                      FittedBox(fit: BoxFit.scaleDown, child: Text('${i + 1}')),
                    if (i == next)
                      Tooltip(
                        message: context.l10n.queueIsNext,
                        child: Icon(
                          Icons.playlist_play_rounded,
                          color: context.colors.primary,
                        ),
                      )
                    else if (!filtered)
                      Icon(
                        Icons.equalizer_rounded,
                        color: context.colors.primary,
                      ),
                  ],
                ),
              )
            : null,
        onTap: () => _play(tracks, i),
        trailing: player is QueuePlayer
            ? _actions(player, tracks, i, i == next)
            : null,
      );
    }

    if (filtered) {
      return ListView.builder(
        key: ValueKey((_offline, _input.text)),
        primary: false,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        itemCount: count,
        itemExtent: extent,
        itemBuilder: row,
      );
    }
    final scroll = _scroll ??= ScrollController(
      initialScrollOffset: _offset(height, extent),
    );
    const key = PageStorageKey('fullQueue');
    if (player is! QueuePlayer) {
      return ListView.builder(
        key: key,
        controller: scroll,
        itemCount: count,
        itemExtent: extent,
        itemBuilder: row,
      );
    }
    return ReorderableListView.builder(
      key: key,
      scrollController: scroll,
      buildDefaultDragHandles: false,
      itemExtent: extent,
      itemCount: count,
      itemBuilder: row,
      onReorder: (from, to) {
        if (from < to) to--;
        if (from != to && identical(tracks, player.tracks)) {
          player.move(from, to);
        }
      },
    );
  }

  Widget _actions(
    QueuePlayer editor,
    List<Track> tracks,
    int index,
    bool next,
  ) {
    final strings = context.l10n;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PopupMenuButton<_QueueAction>(
          // Don't reuse a still-open menu's callback for a replacement queue.
          key: ObjectKey(tracks),
          tooltip: strings.queueActions,
          icon: const Icon(Icons.more_vert_rounded),
          itemBuilder: (_) => [
            if (index != editor.index)
              PopupMenuItem(
                value: _QueueAction.next,
                enabled: !next,
                child: Text(next ? strings.queueIsNext : strings.queueMoveNext),
              ),
            PopupMenuItem(
              value: _QueueAction.remove,
              child: Text(strings.queueRemove),
            ),
          ],
          onSelected: (action) {
            if (!identical(editor.tracks, tracks)) return;
            if (action == _QueueAction.next) {
              editor.moveNext(index);
            } else {
              _remove(tracks, slot: index);
            }
          },
        ),
        if (!_filtered)
          ReorderableDragStartListener(
            index: index,
            child: Tooltip(
              message: strings.queueReorder,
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
}
