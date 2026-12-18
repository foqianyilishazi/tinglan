import 'package:flutter/material.dart';

import '../core/gateway.dart';
import '../core/library.dart';
import '../core/song_pages.dart';
import '../core/music_server.dart';
import '../core/playlist_order.dart';
import '../core/track.dart';
import '../playback/player.dart';
import 'playlist_sort.dart';
import 'style.dart';
import 'tracks.dart';

enum ServerSection {
  songs('全部音乐', Icons.library_music_rounded),
  playlists('播放列表', Icons.queue_music_rounded),
  local('本机', Icons.devices_rounded);

  const ServerSection(this.label, this.icon);
  final String label;
  final IconData icon;
}

class ServerShortcuts extends StatelessWidget {
  const ServerShortcuts({
    super.key,
    required this.onSelect,
    required this.name,
  });
  final ValueChanged<ServerSection> onSelect;
  final String name;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final roomy = box.maxWidth >= 510;
      return TideBanner(
        child: Padding(
          padding: EdgeInsets.all(roomy ? 28 : 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    name,
                    style: TextStyle(
                      fontSize: roomy ? 34 : 25,
                      height: 1.15,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -.6,
                      color: Colors.white,
                      shadows: const [
                        Shadow(color: Color(0x44303751), blurRadius: 8),
                      ],
                    ),
                  ),
                ),
              ),
              SizedBox(height: roomy ? 32 : 22),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  for (final section in [
                    ServerSection.songs,
                    ServerSection.playlists,
                  ])
                    FilledButton.icon(
                      onPressed: () => onSelect(section),
                      icon: Icon(section.icon, size: 19),
                      label: Text(section.label),
                      style: FilledButton.styleFrom(
                        padding: EdgeInsets.symmetric(
                          horizontal: roomy ? 19 : 12,
                        ),
                        minimumSize: const Size(48, 44),
                        backgroundColor: section == ServerSection.songs
                            ? Colors.white
                            : const Color(0xd11a3495),
                        foregroundColor: section == ServerSection.songs
                            ? const Color(0xff1642ce)
                            : Colors.white,
                        textStyle: context.type.labelLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                        side: const BorderSide(color: Color(0x66ffffff)),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

class ServerTabs extends StatelessWidget {
  const ServerTabs({super.key, required this.selected, required this.onSelect});
  final ServerSection selected;
  final ValueChanged<ServerSection> onSelect;

  @override
  Widget build(BuildContext context) => Material(
    borderRadius: BorderRadius.circular(14),
    color: context.colors.surfaceContainer,
    clipBehavior: Clip.antiAlias,
    child: Row(
      children: [
        for (final section in ServerSection.values)
          Expanded(
            child: Semantics(
              selected: selected == section,
              button: true,
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: InkWell(
                  borderRadius: BorderRadius.circular(11),
                  onTap: () => onSelect(section),
                  child: Ink(
                    height: 44,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(11),
                      color: selected == section
                          ? context.colors.surfaceContainerLowest
                          : null,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          section.label,
                          style: context.type.titleSmall?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: selected == section
                                ? context.colors.primary
                                : context.colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

/// Shared sliver for the whole library and keyword search. Fetching the rest
/// of a large library is explicit, cancellable and never runs during login.
class ServerSongs extends StatefulWidget {
  const ServerSongs({
    super.key,
    required this.pages,
    required this.gateway,
    required this.player,
    required this.library,
  });
  final SongPages pages;
  final Gateway gateway;
  final Player player;
  final Library library;

  @override
  State<ServerSongs> createState() => _ServerSongsState();
}

class _ServerSongsState extends State<ServerSongs> {
  SongPages get pages => widget.pages;
  bool _queueAll = false;

  @override
  void initState() {
    super.initState();
    if (pages.loading ||
        (pages.songs.isEmpty && pages.hasMore && pages.error == null)) {
      _load(initial: true);
    }
  }

  Future<void> _load({bool refresh = false, bool initial = false}) async {
    final request = pages.load(refresh: refresh);
    if (!initial) setState(() {});
    await request;
    if (mounted) setState(() {});
  }

  Future<void> _playAll() async {
    if (pages.loading || _queueAll) return;
    _queueAll = true;
    while (pages.hasMore) {
      final previousCount = pages.songs.length;
      await _load();
      if (!mounted || !_queueAll) return;
      // A server returning full pages of videos or unsupported metadata
      // must not cause an endless automatic fetch. Manual paging stays usable.
      if (pages.error != null ||
          (pages.hasMore && pages.songs.length == previousCount)) {
        setState(() => _queueAll = false);
        notice(context, pages.error ?? '这一页没有可播放的歌曲，请手动加载更多');
        return;
      }
    }
    setState(() => _queueAll = false);
    if (pages.songs.isNotEmpty) await widget.player.start(pages.songs, 0);
  }

  @override
  Widget build(BuildContext context) {
    final songs = pages.songs;
    final count = _queueAll
        ? '正在准备队列 · ${songs.length} 首'
        : pages.hasMore
        ? '已加载 ${songs.length} 首'
        : '共 ${songs.length} 首';
    final busy = pages.loading;
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Row(
            children: [
              Expanded(
                child: Text(
                  count,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: context.type.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ),
              if (_queueAll)
                TextButton(
                  onPressed: () => setState(() => _queueAll = false),
                  child: const Text('取消'),
                )
              else if (songs.isNotEmpty)
                _PlayAll(onPlay: busy ? null : _playAll),
              IconButton(
                tooltip: '刷新曲库',
                onPressed: busy ? null : () => _load(refresh: true),
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
        ),
        if (busy)
          const SliverToBoxAdapter(
            child: LinearProgressIndicator(semanticsLabel: '正在加载歌曲'),
          ),
        if (pages.refreshFailed)
          _Feedback(message: pages.error!, retry: () => _load(refresh: true)),
        if (songs.isNotEmpty)
          SliverIgnorePointer(
            ignoring: _queueAll,
            sliver: Songs(
              songs,
              widget.player,
              onPlay: widget.player is PagedPlayer && pages.hasMore
                  ? (i) => (widget.player as PagedPlayer).startPaged(pages, i)
                  : null,
              library: widget.library,
              gateway: widget.gateway,
            ),
          ),
        if (pages.error != null && !pages.refreshFailed)
          _Feedback(message: pages.error!, retry: _load)
        else if (!busy && pages.hasMore && !pages.refreshFailed)
          SliverToBoxAdapter(
            child: Center(
              child: TextButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.expand_more_rounded),
                label: const Text('加载更多'),
              ),
            ),
          )
        else if (!busy && songs.isEmpty && pages.error == null)
          _Feedback(
            message: pages.query.isEmpty ? '这个账号下暂无可用音乐。' : '没有找到歌曲，换个关键词试试。',
          ),
      ],
    );
  }
}

class _PlayAll extends StatelessWidget {
  const _PlayAll({required this.onPlay});
  final VoidCallback? onPlay;
  @override
  Widget build(BuildContext context) => TextButton.icon(
    icon: const Icon(Icons.play_circle_fill_rounded),
    label: const Text('播放全部'),
    onPressed: onPlay,
  );
}

class _Feedback extends StatelessWidget {
  const _Feedback({required this.message, this.retry});
  final String message;
  final VoidCallback? retry;

  @override
  Widget build(BuildContext context) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Column(
        children: [
          Text(message, textAlign: TextAlign.center),
          if (retry != null)
            TextButton(onPressed: retry, child: const Text('重试')),
        ],
      ),
    ),
  );
}

class ServerPlaylists extends StatefulWidget {
  const ServerPlaylists({
    super.key,
    required this.gateway,
    required this.library,
    required this.player,
  });
  final Gateway gateway;
  final Library library;
  final Player player;
  @override
  State<ServerPlaylists> createState() => _ServerPlaylistsState();
}

class _ServerPlaylistsState extends State<ServerPlaylists> {
  LibraryServer get _client => widget.gateway.server as LibraryServer;
  late Future<List<ServerPlaylist>> _lists = _client.playlists();
  ServerPlaylist? _selected;
  void _refresh() => setState(() {
    _lists = _client.playlists();
  });

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    if (selected != null) {
      return PlaylistDetail(
        list: selected,
        load: _client.playlistSongs,
        onBack: () => setState(() => _selected = null),
        gateway: widget.gateway,
        library: widget.library,
        player: widget.player,
      );
    }
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '服务器播放列表',
                style: context.type.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            IconButton(
              tooltip: '刷新播放列表',
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        Expanded(
          child: _playlistContent(
            _lists,
            '此账号没有可见的播放列表。',
            _playlistRows,
            _refresh,
            'server-playlists',
          ),
        ),
      ],
    );
  }

  List<Widget> _playlistRows(List<ServerPlaylist> lists) => [
    SliverList.builder(
      itemCount: lists.length,
      itemBuilder: (context, index) {
        final list = lists[index];
        final subtitle = [
          if (list.songCount != null) '${list.songCount} 首',
          if (list.owner != null) list.owner!,
        ].join(' · ');
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(vertical: 4),
          leading: Sleeve('server:${list.id}'),
          title: Text(list.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: subtitle.isEmpty
              ? null
              : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => setState(() => _selected = list),
        );
      },
    ),
  ];
}

Widget _playlistContent<T>(
  Future<List<T>> future,
  String empty,
  List<Widget> Function(List<T>) rows,
  VoidCallback refresh,
  Object key,
) => FutureBuilder<List<T>>(
  future: future,
  builder: (context, snapshot) {
    final error = snapshot.error;
    return CustomScrollView(
      key: PageStorageKey(key),
      slivers: [
        if (snapshot.connectionState != ConnectionState.done)
          const SliverToBoxAdapter(
            child: LinearProgressIndicator(semanticsLabel: '正在加载播放列表'),
          )
        else if (error != null)
          _Feedback(
            message: error is MusicError ? error.message : '加载播放列表失败，请重试。',
            retry: refresh,
          )
        else if (snapshot.requireData.isEmpty)
          _Feedback(message: empty)
        else
          ...rows(snapshot.requireData),
      ],
    );
  },
);

/// Same ordered, read-only queue for remote catalogs and WebDAV playlist files.
class PlaylistDetail extends StatefulWidget {
  const PlaylistDetail({
    super.key,
    required this.list,
    required this.load,
    required this.onBack,
    required this.gateway,
    required this.library,
    required this.player,
  });
  final ServerPlaylist list;
  final Future<List<Track>> Function(String) load;
  final VoidCallback onBack;
  final Gateway gateway;
  final Library library;
  final Player player;
  @override
  State<PlaylistDetail> createState() => _PlaylistDetailState();
}

class _PlaylistDetailState extends State<PlaylistDetail> {
  late Future<List<Track>> _detail = widget.load(widget.list.id);
  late PlaylistOrder _order =
      widget.gateway.playlistOrders[widget.list.id] ?? PlaylistOrder.original;
  List<Track>? _source;
  late List<Track> _ordered;

  void _sort(PlaylistOrder order) => setState(() {
    _order = order;
    widget.gateway.playlistOrders[widget.list.id] = order;
    _source = null;
  });

  void _refresh() => setState(() {
    _detail = widget.load(widget.list.id);
  });

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) widget.onBack();
    },
    child: Column(
      children: [
        Row(
          children: [
            IconButton(
              tooltip: '返回播放列表',
              onPressed: widget.onBack,
              icon: const Icon(Icons.arrow_back_rounded),
            ),
            Expanded(
              child: Text(
                widget.list.name,
                style: context.type.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            IconButton(
              tooltip: '刷新歌曲',
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        Expanded(
          child: _playlistContent(
            _detail,
            '这个播放列表还没有歌曲。',
            _songRows,
            _refresh,
            ('playlist-detail', widget.list.id),
          ),
        ),
      ],
    ),
  );

  List<Widget> _songRows(List<Track> source) {
    // A player notification rebuilds this view, but not the playlist.
    if (!identical(_source, source)) {
      _source = source;
      _ordered = _order.apply(source);
    }
    final songs = _ordered;
    return [
      SliverToBoxAdapter(
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('共 ${songs.length} 首'),
            _PlayAll(onPlay: () => widget.player.start(songs, 0)),
            PlaylistSortButton(
              order: _order,
              songs: source,
              local: false,
              onChanged: _sort,
            ),
          ],
        ),
      ),
      Songs(
        songs,
        widget.player,
        library: widget.library,
        gateway: widget.gateway,
      ),
    ];
  }
}
