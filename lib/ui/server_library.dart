import 'package:flutter/material.dart';

import '../core/gateway.dart';
import '../core/library.dart';
import '../core/song_pages.dart';
import '../core/server_index.dart';
import '../core/music_server.dart';
import '../core/playlist_order.dart';
import '../core/track.dart';
import '../playback/player.dart';
import 'playlist_filter.dart';
import 'style.dart';
import 'tracks.dart';

part 'remote_playlists.dart';
part 'server_index_view.dart';

enum ServerSection {
  songs('全部音乐', Icons.library_music_rounded),
  playlists('播放列表', Icons.queue_music_rounded),
  local('本机', Icons.devices_rounded),
  stars('我的收藏', Icons.favorite_rounded),
  albums('专辑', Icons.album_rounded),
  artists('艺术家', Icons.people_alt_rounded);

  const ServerSection(this.label, this.icon);
  final String label;
  final IconData icon;
}

class ServerShortcuts extends StatelessWidget {
  const ServerShortcuts({
    super.key,
    required this.onSelect,
    required this.sections,
  });
  final ValueChanged<ServerSection> onSelect;
  final List<ServerSection> sections;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final colors = context.colors;
      final scale = MediaQuery.textScalerOf(context).scale(12);
      final columns = (box.maxWidth / (scale * 4 + 6)).floor().clamp(
        1,
        sections.length,
      );
      return Wrap(
        alignment: WrapAlignment.center,
        children: [
          for (final section in sections)
            SizedBox(
              width: box.maxWidth / columns,
              child: TextButton(
                onPressed: () => onSelect(section),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(section.icon, size: 24),
                    const SizedBox(height: 5),
                    Text(
                      section.label,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      );
    },
  );
}

class ServerTabs extends StatelessWidget {
  const ServerTabs({
    super.key,
    required this.selected,
    required this.onSelect,
    required this.sections,
  });
  final List<ServerSection> sections;
  final ServerSection selected;
  final ValueChanged<ServerSection> onSelect;

  @override
  Widget build(BuildContext context) => Material(
    borderRadius: BorderRadius.circular(14),
    color: context.colors.surfaceContainer,
    clipBehavior: Clip.antiAlias,
    child: LayoutBuilder(
      builder: (context, box) {
        final columns = box.maxWidth >= sections.length * 100
            ? sections.length
            : (sections.length == 4 ? 2 : 3);
        return Wrap(
          children: [
            for (final section in sections)
              SizedBox(
                width: box.maxWidth / columns,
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
        );
      },
    ),
  );
}

/// Shared sliver for the whole library and keyword search. Fetching the rest
/// of a large library is explicit, cancellable and never runs during login.
class ServerSongs extends StatefulWidget {
  const ServerSongs({
    super.key,
    required this.pages,
    this.onIndex,
    this.indexed = false,
    required this.gateway,
    required this.player,
    required this.library,
  });
  final SongPages pages;
  final VoidCallback? onIndex;
  final bool indexed;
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
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                count,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.type.bodyMedium?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_queueAll)
                    TextButton(
                      onPressed: () => setState(() => _queueAll = false),
                      child: const Text('取消'),
                    )
                  else if (songs.isNotEmpty)
                    _PlayAll(onPlay: busy ? null : _playAll),
                  if (widget.onIndex != null)
                    IconButton(
                      tooltip: '同步曲库',
                      onPressed: _queueAll ? null : widget.onIndex,
                      icon: const Icon(Icons.cloud_sync_outlined),
                    ),
                  if (!widget.indexed)
                    IconButton(
                      tooltip: '刷新曲库',
                      onPressed: busy ? null : () => _load(refresh: true),
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                ],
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
  WritablePlaylistServer? get _remote {
    final client = _client;
    return client is WritablePlaylistServer ? client : null;
  }

  late Future<List<ServerPlaylist>> _lists = _client.playlists();
  ServerPlaylist? _selected;
  bool _dirty = false;
  bool _writing = false;

  @override
  void initState() {
    super.initState();
    _remote?.playlistsRevision.addListener(_changed);
  }

  @override
  void dispose() {
    _remote?.playlistsRevision.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (_selected == null) {
      _refresh();
    } else {
      _dirty = true;
    }
  }

  void _back() => setState(() {
    _selected = null;
    if (_dirty) _lists = _client.playlists();
    _dirty = false;
  });

  void _refresh() => setState(() {
    _lists = _client.playlists();
  });

  Future<void> _edit(_Edit action, [ServerPlaylist? list]) async {
    final client = _remote;
    if (_writing || client == null) return;
    bool allowed() =>
        identical(client, _remote) &&
        (list == null
            ? client.canAddToPlaylists &&
                  client.canCreatePlaylist &&
                  !client.requiresPlaylistSong
            : client.canEdit(list));
    if (!allowed()) return;
    setState(() => _writing = true);
    try {
      if (action == _Edit.delete) {
        final yes = await _confirmRemote(
          context,
          '删除服务器歌单？',
          '将从服务器删除「${list!.name}」，其他设备也会看到此变更。不会删除音乐文件。',
          '删除',
        );
        if (!yes || !mounted) return;
        if (!allowed()) throw notWritableServerPlaylist;
        await client.deletePlaylist(list);
        if (!mounted || !identical(client, _remote)) return;
        widget.gateway.history?.updateList(list.id);
        widget.gateway.playlistOrders.remove(list.id);
      } else {
        final name = await playlistName(
          context,
          initial: list?.name,
          remote: true,
        );
        if (name == null || name == list?.name || !mounted) return;
        if (!allowed()) throw notWritableServerPlaylist;
        if (list == null) {
          await client.createPlaylist(name);
        } else {
          await client.renamePlaylist(list, name);
          if (!mounted || !identical(client, _remote)) return;
          widget.gateway.history?.updateList(list.id, name: name);
        }
      }
      if (mounted) notice(context, '服务器歌单已更新');
    } catch (e) {
      if (mounted) {
        notice(context, e is MusicError ? e.message : '无法修改服务器歌单，请刷新后确认');
      }
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    if (selected != null) {
      return PlaylistDetail(
        list: selected,
        load: _client.playlistSongs,
        onBack: _back,
        gateway: widget.gateway,
        library: widget.library,
        player: widget.player,
      );
    }
    final remote = _remote;
    final canCreate =
        remote != null && remote.canAddToPlaylists && remote.canCreatePlaylist;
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
            if (canCreate && !remote.requiresPlaylistSong)
              IconButton(
                tooltip: '新建服务器歌单',
                onPressed: _writing ? null : () => _edit(_Edit.create),
                icon: const Icon(Icons.add_rounded),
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
            canCreate && remote.requiresPlaylistSong
                ? '暂无播放列表。请从歌曲菜单选择「加入服务器歌单」来新建。'
                : '此账号没有可见的播放列表。',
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
          trailing: _remote?.canEdit(list) == true
              ? PopupMenuButton<_Edit>(
                  tooltip: '管理服务器歌单',
                  enabled: !_writing,
                  onSelected: (action) => _edit(action, list),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: _Edit.rename, child: Text('重命名服务器歌单')),
                    PopupMenuItem(value: _Edit.delete, child: Text('删除服务器歌单')),
                  ],
                )
              : const Icon(Icons.chevron_right_rounded),
          onTap: _writing
              ? null
              : () {
                  if (list.songCount != 0) {
                    widget.gateway.history?.markList(list.id, list.name);
                  }
                  setState(() => _selected = list);
                },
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

/// Only a list issued as editable by the active account can remove entries.
/// File-based playlists (WebDAV) remain read-only.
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
  // The loading sliver temporarily replaces the filter after a removal.
  String? _playlistQuery;

  WritablePlaylistServer? get _remote {
    final client = widget.gateway.server;
    return client is WritablePlaylistServer ? client : null;
  }

  @override
  void initState() {
    super.initState();
    _remote?.playlistsRevision.addListener(_refresh);
  }

  @override
  void dispose() {
    _remote?.playlistsRevision.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _remove(List<Track> original, Track song) async {
    final client = _remote;
    final list = widget.list;
    if (client == null || !client.canEdit(list)) return;
    // Sort produces a view of the same instances. IDs alone are ambiguous.
    final index = original.indexWhere((item) => identical(item, song));
    if (index < 0) return;
    final yes = await _confirmRemote(
      context,
      '从服务器歌单移除？',
      '将从「${list.name}」移除「${song.title}」的这一次收录，不影响其余重复项或当前播放队列。',
      '移除',
    );
    if (!yes || !mounted || !identical(_source, original)) return;
    try {
      if (!identical(client, _remote) ||
          !client.canEdit(list) ||
          !client.owns(song)) {
        throw notWritableServerPlaylist;
      }
      await client.removeFromPlaylist(list, original, index);
      if (mounted) notice(context, '已从服务器歌单移除');
    } catch (e) {
      if (mounted) notice(context, e is MusicError ? e.message : '移除失败，请刷新后确认');
    }
  }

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
    return [
      SliverToBoxAdapter(
        child: Align(
          alignment: Alignment.centerRight,
          child: BatchCacheButton(
            widget.library,
            widget.gateway,
            _ordered,
            '歌单',
          ),
        ),
      ),
      PlaylistFilter(
        ordered: _ordered,
        local: false,
        order: _order,
        onSort: _sort,
        initialQuery: _playlistQuery,
        onQueryChanged: (value) => _playlistQuery = value,
        play: (songs) => widget.player.start(songs, 0),
        rows: (songs) => Songs(
          songs,
          widget.player,
          library: widget.library,
          onRemoveFromServer: _remote?.canEdit(widget.list) == true
              ? (i) => _remove(source, songs[i])
              : null,
          gateway: widget.gateway,
        ),
      ),
    ];
  }
}
