import 'package:collection/collection.dart' show groupBy;
import 'package:flutter/material.dart';

import '../core/gateway.dart';
import '../core/library.dart';
import '../core/playlist_order.dart';
import '../core/track.dart';
import '../playback/player.dart';
import 'now_playing.dart';
import 'style.dart';
import 'tracks.dart';

enum _View {
  albums('专辑', Icons.album_outlined),
  artists('艺术家', Icons.people_alt_outlined),
  recent('最近播放', Icons.history_rounded);

  const _View(this.label, this.icon);
  final String label;
  final IconData icon;
}

void openListeningHistory(
  BuildContext context,
  Library library,
  Player player,
  Gateway gateway, {
  required bool online,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) =>
        _LocalPage(library, player, gateway, _View.recent, online: online),
  ),
);

void openLocalAlbums(
  BuildContext context,
  Library library,
  Player player,
  Gateway gateway,
) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => _LocalPage(library, player, gateway, _View.albums),
  ),
);

class LocalCollectionLinks extends StatelessWidget {
  const LocalCollectionLinks(
    this.library,
    this.player,
    this.gateway, {
    super.key,
  });
  final Library library;
  final Player player;
  final Gateway gateway;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Material(
      color: context.colors.surfaceContainerLowest,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, box) {
          final cell = box.maxWidth / _View.values.length;
          final largeText =
              cell < MediaQuery.textScalerOf(context).scale(14) * 4 + 12;
          return largeText
              ? Column(
                  children: [
                    for (final view in _View.values) _link(context, view, true),
                  ],
                )
              : Row(
                  children: [
                    for (final view in _View.values)
                      Expanded(child: _link(context, view, false)),
                  ],
                );
        },
      ),
    ),
  );

  Widget _link(BuildContext context, _View view, bool asRow) {
    void open() => Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _LocalPage(library, player, gateway, view),
      ),
    );

    final icon = Icon(view.icon, color: context.colors.primary);
    final label = Text(view.label, style: context.type.labelLarge);
    if (asRow) {
      return ListTile(
        leading: icon,
        title: label,
        onTap: open,
        trailing: const Icon(Icons.chevron_right_rounded),
      );
    }
    return Semantics(
      button: true,
      child: InkWell(
        onTap: open,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(children: [icon, const SizedBox(height: 5), label]),
        ),
      ),
    );
  }
}

String _artist(Track track) =>
    track.artist.trim().isEmpty ? '未知歌手' : track.artist.trim();
String _album(Track track) =>
    track.album.trim().isEmpty ? '未知专辑' : track.album.trim();

// Album names aren't unique between artists. Never use display text or a
// delimiter-joined string to match a group after the library is refreshed.
typedef _Group = ({String artist, String? album});

class _LocalPage extends StatefulWidget {
  const _LocalPage(
    this.library,
    this.player,
    this.gateway,
    this.view, {
    this.selection,
    this.online = false,
  });
  final Library library;
  final Player player;
  final Gateway gateway;
  final bool online;
  final _View view;
  final _Group? selection;

  @override
  State<_LocalPage> createState() => _LocalPageState();
}

class _LocalPageState extends State<_LocalPage> {
  bool get albums => widget.view == _View.albums;
  bool get recent => widget.view == _View.recent;
  Library get db => widget.library;
  List<Track>? _indexed;
  Track? _representative;
  late List<List<Track>> _groups;
  late List<Track> _songs;

  _Group _key(Track track) => (
    artist: _artist(track).toLowerCase(),
    album: albums ? _album(track).toLowerCase() : null,
  );

  // Library.tracks is immutable until an import, cache or removal. Updating
  // favorites or playback must not sort a large library again.
  void _refresh() {
    if (recent) {
      _songs = widget.online
          ? widget.gateway.history?.recent ?? const []
          : db.recentTracks;
      return;
    }
    if (identical(_indexed, db.tracks)) return;
    _indexed = db.tracks;
    final selection = widget.selection;
    if (selection != null) {
      final members = db.tracks
          .where((song) => _key(song) == selection)
          .toList();
      // Use the same sleeve as the group tile, not the first sorted song.
      _representative = members.firstOrNull;
      final songs = PlaylistOrder.track.apply(
        PlaylistOrder.title.apply(members),
      );
      _songs = albums ? songs : PlaylistOrder.album.apply(songs);
    } else {
      final tracks = PlaylistOrder.artist.apply(db.tracks);
      final sorted = albums ? PlaylistOrder.album.apply(tracks) : tracks;
      _groups = groupBy(sorted, _key).values.toList();
    }
  }

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('清空最近播放？'),
        content: Text(
          widget.online
              ? '只清除本机当前账号的在线播放记录，保留续播进度。'
              : '只清除本机的播放历史，保留歌曲、收藏和续播进度。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (widget.online) {
      widget.gateway.history?.clearRecent();
    } else {
      db.clearRecentTracks();
    }
  }

  void _open(Track track) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => _LocalPage(
        db,
        widget.player,
        widget.gateway,
        widget.view,
        selection: _key(track),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: db,
    builder: (context, _) {
      _refresh();
      return Scaffold(
        appBar: AppBar(
          title: Text(widget.view.label),
          actions: [
            if (recent && _songs.isNotEmpty)
              IconButton(
                tooltip: '清空最近播放',
                onPressed: _clear,
                icon: const Icon(Icons.delete_sweep_outlined),
              ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(child: Center(child: _content())),
              ListenableBuilder(
                listenable: widget.player,
                builder: (_, _) =>
                    MiniPlayer(widget.player, db, gateway: widget.gateway),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _content() => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 960),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: CustomScrollView(
        slivers: [
          if (widget.selection == null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 16),
                child: Text(
                  widget.online
                      ? '当前账号在这台设备上最近听过的 50 首在线歌曲。'
                      : '仅显示本机可播放的本地音乐和已缓存歌曲。',
                  style: context.type.bodySmall,
                ),
              ),
            ),
          if (recent || widget.selection != null)
            ..._details()
          else if (_groups.isEmpty)
            _empty('导入本地音乐或缓存歌曲后，在这里浏览${widget.view.label}。')
          else if (albums)
            _albumGrid()
          else
            SliverList.builder(
              itemCount: _groups.length,
              itemBuilder: _artistRow,
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    ),
  );

  Widget _empty(String message) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Column(
        children: [
          Icon(widget.view.icon, size: 52, color: context.colors.primary),
          const SizedBox(height: 16),
          Text(message, textAlign: TextAlign.center),
        ],
      ),
    ),
  );

  Widget _artistRow(BuildContext context, int index) {
    final group = _groups[index];
    final track = group.first;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(vertical: 4),
      leading: ClipOval(child: Cover(track, gateway: widget.gateway)),
      title: Text(_artist(track), maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text('${group.length} 首'),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => _open(track),
    );
  }

  Widget _albumGrid() => SliverLayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.crossAxisExtent;
      const gap = 16.0;
      final columns = (width / 165).round().clamp(1, 5);
      final size = (width - (columns - 1) * gap) / columns;
      // Natural row height lets accessibility text grow without clipping.
      return SliverList.builder(
        itemCount: (_groups.length / columns).ceil(),
        itemBuilder: (context, row) => Padding(
          padding: const EdgeInsets.only(bottom: 20),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < columns; i++) ...[
                if (i > 0) const SizedBox(width: gap),
                if (row * columns + i < _groups.length)
                  _albumTile(_groups[row * columns + i].first, size),
              ],
            ],
          ),
        ),
      );
    },
  );

  Widget _albumTile(Track track, double size) => SizedBox(
    width: size,
    child: InkWell(
      onTap: () => _open(track),
      borderRadius: BorderRadius.circular(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Cover(track, gateway: widget.gateway, size: size),
          const SizedBox(height: 8),
          Text(
            _album(track),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: context.type.titleSmall,
          ),
          Text(
            _artist(track),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.type.bodySmall,
          ),
        ],
      ),
    ),
  );

  List<Widget> _details() {
    final songs = _songs;
    if (songs.isEmpty) return [_empty(recent ? '还没有播放记录。' : '本机已没有这些歌曲。')];
    final track = _representative;
    return [
      if (track != null)
        SliverToBoxAdapter(
          child: Row(
            children: [
              if (albums)
                Cover(track, gateway: widget.gateway, size: 84)
              else
                ClipOval(
                  child: Cover(track, gateway: widget.gateway, size: 84),
                ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      albums ? _album(track) : _artist(track),
                      style: context.type.titleLarge,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (albums)
                      Text(
                        _artist(track),
                        style: context.type.bodyMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      SliverToBoxAdapter(
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => widget.player.start(songs, 0),
            icon: const Icon(Icons.play_circle_fill_rounded),
            label: Text('播放全部 · ${songs.length} 首'),
          ),
        ),
      ),
      ListenableBuilder(
        listenable: widget.player,
        builder: (_, _) =>
            Songs(songs, widget.player, library: db, gateway: widget.gateway),
      ),
    ];
  }
}
