import 'package:flutter/material.dart';

import '../core/playlist_order.dart';
import '../core/track.dart';
import 'playlist_sort.dart';
import 'style.dart';

/// Shared by playlist, library and queue views. Normalize once per query.
bool Function(Track) trackMatcher(String term) {
  final query = term.trim().toLowerCase();
  return (song) =>
      song.title.toLowerCase().contains(query) ||
      song.artist.toLowerCase().contains(query) ||
      song.album.toLowerCase().contains(query);
}

/// Keep occurrence identities and the order of the full, already sorted list.
List<Track> filterTracks(List<Track> songs, String term) {
  if (term.trim().isEmpty) return songs;
  return songs.where(trackMatcher(term)).toList(growable: false);
}

/// A local view over a playlist. The row and play-all actions always receive
/// the same snapshot; changing the filter never changes the current queue.
class PlaylistFilter extends StatefulWidget {
  const PlaylistFilter({
    super.key,
    required this.ordered,
    required this.local,
    required this.order,
    required this.onSort,
    required this.play,
    required this.rows,
    this.initialQuery,
    this.onQueryChanged,
  });

  final List<Track> ordered;
  final bool local;
  final PlaylistOrder order;
  final ValueChanged<PlaylistOrder> onSort;
  final ValueChanged<List<Track>> play;
  final Widget Function(List<Track>) rows;
  final String? initialQuery;
  final ValueChanged<String?>? onQueryChanged;

  @override
  State<PlaylistFilter> createState() => _PlaylistFilterState();
}

class _PlaylistFilterState extends State<PlaylistFilter> {
  late final _input = TextEditingController(text: widget.initialQuery);
  late bool _open = widget.initialQuery != null;
  late List<Track> _visible = filterTracks(widget.ordered, _input.text);

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(PlaylistFilter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.ordered, widget.ordered)) {
      _visible = filterTracks(widget.ordered, _input.text);
    }
  }

  void _update({bool? open, bool clear = false}) {
    setState(() {
      _open = open ?? _open;
      if (!_open || clear) _input.clear();
      _visible = filterTracks(widget.ordered, _input.text);
    });
    widget.onQueryChanged?.call(_open ? _input.text : null);
  }

  @override
  Widget build(BuildContext context) {
    final songs = _visible;
    final filtered = _input.text.trim().isNotEmpty;
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (filtered)
                Text('${songs.length} / ${widget.ordered.length} 首')
              else if (!widget.local)
                Text('共 ${songs.length} 首'),
              TextButton.icon(
                onPressed: songs.isEmpty ? null : () => widget.play(songs),
                icon: const Icon(Icons.play_circle_fill_rounded),
                label: Text(
                  filtered
                      ? '播放结果'
                      : widget.local
                      ? '播放全部 · ${songs.length} 首'
                      : '播放全部',
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: _open ? '关闭歌单搜索' : '歌单内搜索',
                    isSelected: _open,
                    onPressed: () => _update(open: !_open),
                    icon: const Icon(Icons.search_rounded),
                    selectedIcon: const Icon(Icons.close_rounded),
                  ),
                  PlaylistSortButton(
                    order: widget.order,
                    songs: widget.ordered,
                    local: widget.local,
                    onChanged: widget.onSort,
                  ),
                ],
              ),
            ],
          ),
        ),
        if (_open)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: TextField(
                controller: _input,
                autofocus: widget.initialQuery == null,
                textInputAction: TextInputAction.search,
                onChanged: (_) => _update(),
                decoration: InputDecoration(
                  hintText: '歌名、歌手或专辑',
                  prefixIcon: const Icon(Icons.search_rounded),
                  filled: true,
                  fillColor: context.colors.surfaceContainerHigh,
                  suffixIcon: _input.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空歌单搜索',
                          onPressed: () => _update(clear: true),
                          icon: const Icon(Icons.cancel_rounded, size: 20),
                        ),
                ),
              ),
            ),
          ),
        if (songs.isEmpty)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Text('歌单里没有匹配的歌曲。', textAlign: TextAlign.center),
            ),
          )
        else
          widget.rows(songs),
      ],
    );
  }
}
