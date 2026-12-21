import 'package:flutter/material.dart';

import '../core/gateway.dart';
import '../core/library.dart';
import '../core/playlist_order.dart';
import '../core/music_server.dart' as music;
import '../core/track.dart';
import '../playback/player.dart';
import 'style.dart';
import 'tracks.dart';

/// Mounted on demand for a catalog-capable connection. Keep drill-down
/// within the current view so that back restores its original album order.
class ServerCatalog extends StatefulWidget {
  const ServerCatalog({
    super.key,
    required this.artists,
    this.newest = false,
    required this.gateway,
    required this.library,
    required this.player,
  }) : assert(!artists || !newest);
  final bool artists;
  final bool newest;
  final Gateway gateway;
  final Library library;
  final Player player;

  @override
  State<ServerCatalog> createState() => _ServerCatalogState();
}

class _ServerCatalogState extends State<ServerCatalog> {
  music.CatalogServer get _client =>
      widget.gateway.server as music.CatalogServer;
  music.ServerCatalog get _catalog => _client.catalog;
  music.ServerArtist? _artist;
  music.ServerAlbum? _album;
  List<music.ServerAlbum>? _artistAlbums;
  List<Track> _songs = const [];
  bool _busy = false;
  bool _retryNext = false;
  String? _error;
  int _revision = 0;

  bool get _artistIndex => widget.artists && _artist == null;
  bool get _details => _artist != null || _album != null;
  bool get _newestIndex => widget.newest && !_details;
  String get _kind => _artistIndex
      ? '艺术家'
      : _album == null
      ? '专辑'
      : '歌曲';

  @override
  void initState() {
    super.initState();
    _load(initial: true);
  }

  @override
  void didUpdateWidget(ServerCatalog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.gateway != oldWidget.gateway ||
        oldWidget.newest != widget.newest ||
        oldWidget.artists != widget.artists) {
      _artist = null;
      _artistAlbums = null;
      _album = null;
      _songs = const [];
      _load(initial: true);
    }
  }

  Future<void> _load({
    bool initial = false,
    bool refresh = false,
    bool next = false,
  }) async {
    final revision = ++_revision;
    _busy = true;
    _error = null;
    _retryNext = next;
    if (!initial) setState(() {});
    try {
      final artist = _artist;
      final album = _album;
      if (album != null) {
        final songs = await _client.albumSongs(album.id);
        if (mounted && revision == _revision) {
          _songs = PlaylistOrder.track.apply(songs);
        }
      } else if (artist != null) {
        if (_artistAlbums == null || refresh) {
          final albums = await _client.artistAlbums(artist.id);
          if (mounted && revision == _revision) _artistAlbums = albums;
        }
      } else if (widget.artists) {
        await _catalog.loadArtists(refresh: refresh);
      } else {
        await _catalog.loadAlbums(
          refresh: refresh,
          next: next,
          newest: widget.newest,
        );
      }
    } catch (error) {
      if (mounted && revision == _revision) {
        _error = error is MusicError ? error.message : '加载$_kind失败，请重试';
      }
    }
    if (mounted && revision == _revision) setState(() => _busy = false);
  }

  void _back() {
    if (_album != null) {
      _album = null;
      _songs = const [];
    } else {
      _artist = null;
      _artistAlbums = null;
    }
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final artist = _artist;
    final album = _album;
    final albums = artist != null
        ? _artistAlbums ?? const <music.ServerAlbum>[]
        : widget.newest
        ? _catalog.newestAlbums
        : _catalog.albums;
    final hasMore =
        !widget.artists &&
        !_details &&
        (widget.newest ? _catalog.hasMoreNewest : _catalog.hasMore);
    final empty = _artistIndex
        ? _catalog.artists.isEmpty
        : album == null
        ? albums.isEmpty
        : _songs.isEmpty;
    return PopScope(
      canPop: !_details,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _details) _back();
      },
      child: Column(
        children: [
          Row(
            children: [
              if (_details)
                IconButton(
                  tooltip: album != null ? '返回专辑列表' : '返回艺术家列表',
                  onPressed: _back,
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
              Expanded(
                child: Text(
                  _newestIndex
                      ? '最近添加的专辑'
                      : album?.name ?? artist?.name ?? '服务器$_kind',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.type.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (album != null && !_busy && _songs.isNotEmpty)
                BatchCacheButton(widget.library, widget.gateway, _songs, '专辑'),
              IconButton(
                tooltip: '刷新$_kind',
                onPressed: _busy ? null : () => _load(refresh: true),
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          Expanded(
            child: CustomScrollView(
              key: PageStorageKey((
                'catalog',
                _client.accountScope,
                widget.artists,
                widget.newest,
                artist?.id,
                album?.id,
              )),
              slivers: [
                if (_busy && !_retryNext)
                  SliverToBoxAdapter(
                    child: LinearProgressIndicator(
                      semanticsLabel: '正在加载$_kind',
                    ),
                  ),
                if (_error != null && !_retryNext) _feedback(_error!),
                if (album != null)
                  ..._albumDetail(album)
                else if (_artistIndex)
                  _artistList(_catalog.artists)
                else ...[
                  if (artist != null && _artistAlbums != null)
                    SliverToBoxAdapter(
                      child: _summary(
                        _cover(
                          artist.id,
                          artist.name,
                          artist.coverArt,
                          72,
                          round: true,
                        ),
                        artist.name,
                        '共 ${albums.length} 张专辑',
                      ),
                    ),
                  _albumGrid(albums),
                ],
                if (empty && !_busy && _error == null)
                  _feedback(_newestIndex ? '暂无最近添加的专辑' : '暂无可显示的$_kind'),
                if (hasMore && _retryNext && _error != null) _feedback(_error!),
                if (hasMore && _error == null && !empty)
                  SliverToBoxAdapter(
                    child: TextButton(
                      onPressed: _busy ? null : () => _load(next: true),
                      child: Text(_busy ? '正在加载…' : '加载更多专辑'),
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 24)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _feedback(String message) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        children: [
          Text(message, textAlign: TextAlign.center),
          if (_error != null)
            TextButton(
              onPressed: () => _load(next: _retryNext, refresh: !_retryNext),
              child: const Text('重试'),
            ),
        ],
      ),
    ),
  );

  // Only the authenticated coverArt ID is used, never a third-party artist URL.
  Widget _cover(
    String id,
    String name,
    String? art,
    double size, {
    bool round = false,
  }) {
    final cover = Cover(
      music.CatalogCover(_client, id, name, art),
      gateway: art == null ? null : widget.gateway,
      size: size,
    );
    return round ? ClipOval(child: cover) : cover;
  }

  Widget _summary(Widget cover, String title, String line) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Row(
      children: [
        cover,
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: context.type.titleMedium,
              ),
              if (line.isNotEmpty)
                Text(
                  line,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: context.type.bodyMedium,
                ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _artistList(List<music.ServerArtist> artists) => SliverList.builder(
    itemCount: artists.length,
    itemBuilder: (context, index) {
      final artist = artists[index];
      return ListTile(
        contentPadding: const EdgeInsets.symmetric(vertical: 4),
        leading: _cover(
          artist.id,
          artist.name,
          artist.coverArt,
          48,
          round: true,
        ),
        title: Text(artist.name, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: artist.albumCount == null
            ? null
            : Text('${artist.albumCount} 张专辑'),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () {
          _artist = artist;
          _load();
        },
      );
    },
  );

  Widget _albumGrid(List<music.ServerAlbum> albums) => SliverLayoutBuilder(
    builder: (context, constraints) {
      // Let each row choose its own height when the text size increases.
      const gap = 16.0;
      final width = constraints.crossAxisExtent;
      final columns = (width / 165).round().clamp(1, 5);
      final size = (width - gap * (columns - 1)) / columns;
      return SliverList.builder(
        itemCount: (albums.length / columns).ceil(),
        itemBuilder: (context, row) => Padding(
          padding: const EdgeInsets.only(bottom: 20),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (
                int i = 0;
                i < columns && row * columns + i < albums.length;
                i++
              ) ...[
                if (i > 0) const SizedBox(width: gap),
                _albumTile(albums[row * columns + i], size),
              ],
            ],
          ),
        ),
      );
    },
  );

  Widget _albumTile(music.ServerAlbum album, double size) {
    final info = [
      if (_artist == null && album.artist != null) album.artist!,
      if (album.year != null) '${album.year}',
      if (album.songCount != null) '${album.songCount} 首',
    ].join(' · ');
    return SizedBox(
      width: size,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () {
          _album = album;
          _load();
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _cover(album.id, album.name, album.coverArt, size),
            const SizedBox(height: 8),
            Text(
              album.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.type.titleSmall,
            ),
            if (info.isNotEmpty)
              Text(
                info,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.type.bodySmall,
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _albumDetail(music.ServerAlbum album) => [
    SliverToBoxAdapter(
      child: _summary(
        _cover(album.id, album.name, album.coverArt, 84),
        album.artist ?? _artist?.name ?? '未知艺术家',
        [
          if (album.year != null) '${album.year} 年',
          if (album.songCount != null) '${album.songCount} 首',
        ].join(' · '),
      ),
    ),
    if (_songs.isNotEmpty) ...[
      SliverToBoxAdapter(
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => widget.player.start(_songs, 0),
            icon: const Icon(Icons.play_circle_fill_rounded),
            label: Text('播放全部 · ${_songs.length} 首'),
          ),
        ),
      ),
      Songs(
        _songs,
        widget.player,
        library: widget.library,
        gateway: widget.gateway,
      ),
    ],
  ];
}
