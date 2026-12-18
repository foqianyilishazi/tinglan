import 'dart:ui' show ImageFilter;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/gateway.dart';
import '../core/library.dart';
import '../core/service.dart';
import '../core/song_pages.dart';
import '../core/subsonic.dart';
import '../core/music_server.dart';
import '../core/track.dart';
import '../core/webdav.dart';
import '../playback/player.dart';
import 'local_collection.dart';
import 'now_playing.dart';
import 'search.dart';
import 'settings.dart';
import 'style.dart';
import 'server_library.dart';
import 'server_catalog.dart';
import 'tracks.dart';
import 'webdav_browser.dart';
import 'welcome.dart';

const _tabs = [
  ('首页', Icons.home_outlined, Icons.home_rounded),
  ('搜索', Icons.search_rounded, Icons.search_rounded),
  ('音乐库', Icons.library_music_outlined, Icons.library_music_rounded),
  ('我的', Icons.person_outline_rounded, Icons.person_rounded),
];

class Shell extends StatefulWidget {
  const Shell({
    super.key,
    required this.library,
    required this.gateway,
    required this.player,
    this.service,
    this.onSwitch,
  });
  final Library library;
  final Gateway gateway;
  final Player player;
  final ServiceProfile? service;
  final VoidCallback? onSwitch;
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  late int _page = widget.service?.kind == ServiceKind.meting ? 1 : 0;
  bool _choosing = false;
  int _collectionPage = 0;
  ServerSection _section = ServerSection.songs;
  bool _showIndex = false;
  bool get _hasCatalog => widget.gateway.server is LibraryServer;
  late final _serverSongs = SongPages(widget.gateway.server as LibraryServer);
  MusicSource get _defaultSource => widget.service?.source ?? MusicSource.local;
  late MusicSource _initialSource = _defaultSource;
  late final _dav = DavLocation(widget.gateway.server as WebDavClient);
  // Keep the same recommendations across player notifications and tab changes.
  late Future<List<Track>> _recommendations = widget.gateway.server!
      .randomSongs();

  Library get db => widget.library;
  Player get player => widget.player;
  VoidCallback? get _importAction => _choosing || db.importing ? null : _import;

  void _go(int page, {MusicSource? source, ServerSection? section}) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _page = page;
      _initialSource = source ?? _defaultSource;
      if (page == 2) _collectionPage = 0;
      _showIndex = false;
      if (section != null) _section = section;
    });
  }

  Future<void> _import() async {
    if (_choosing || db.importing) return;
    setState(() => _choosing = true);
    try {
      final selection = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: audioExtensions,
        allowMultiple: true,
        withData: false,
        dialogTitle: '选择本地音乐',
      );
      if (selection == null || !mounted) return;
      final paths = selection.paths.whereType<String>().toList();
      final result = await db.importFiles(paths);
      if (!mounted) return;
      final failed = result.failed + selection.count - paths.length;
      notice(
        context,
        [
          '已导入 ${result.added} 首',
          if (result.duplicates > 0) '跳过重复 ${result.duplicates} 首',
          if (failed > 0) '$failed 个文件无法读取或格式不支持',
        ].join('，'),
      );
    } catch (_) {
      if (mounted) notice(context, '未能导入，请检查文件权限和剩余空间');
    } finally {
      if (mounted) setState(() => _choosing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Scaffold(
      bottomNavigationBar: wide || keyboard
          ? null
          : _NavigationSurface(
              child: NavigationBar(
                selectedIndex: _page,
                onDestinationSelected: _go,
                destinations: [
                  for (final tab in _tabs)
                    NavigationDestination(
                      icon: Icon(tab.$2),
                      selectedIcon: Icon(tab.$3),
                      label: tab.$1,
                    ),
                ],
              ),
            ),
      body: SafeArea(
        bottom: wide || keyboard,
        child: Row(
          children: [
            if (wide) ...[
              NavigationRail(
                extended: true,
                scrollable: true,
                minExtendedWidth: 176,
                backgroundColor: context.colors.surfaceContainerLowest,
                selectedIndex: _page,
                onDestinationSelected: _go,
                indicatorColor: context.colors.primaryContainer,
                selectedLabelTextStyle: context.type.labelLarge?.copyWith(
                  color: context.colors.primary,
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                ),
                unselectedLabelTextStyle: context.type.labelLarge?.copyWith(
                  color: context.colors.onSurfaceVariant,
                  fontWeight: FontWeight.w500,
                  fontSize: 16,
                ),
                selectedIconTheme: IconThemeData(color: context.colors.primary),
                leading: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Wordmark(),
                ),
                destinations: [
                  for (final tab in _tabs)
                    NavigationRailDestination(
                      icon: Icon(tab.$2),
                      selectedIcon: Icon(tab.$3),
                      label: Text(tab.$1),
                    ),
                ],
              ),
              const VerticalDivider(width: 1),
            ],
            Expanded(
              key: const ValueKey('main'),
              child: ListenableBuilder(
                listenable: Listenable.merge([db, player]),
                builder: (context, _) => Column(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 980),
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: wide ? 36 : 20,
                            ),
                            child: Column(
                              children: [
                                _header(wide),
                                Expanded(child: _body()),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (db.importing)
                      ValueListenableBuilder<double>(
                        valueListenable: db.importProgress,
                        builder: (context, value, _) => LinearProgressIndicator(
                          value: value,
                          semanticsLabel: '导入进度',
                        ),
                      ),
                    if (player.current != null)
                      MiniPlayer(player, db, gateway: widget.gateway),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(bool wide) => Padding(
    padding: EdgeInsets.only(top: wide ? 24 : 10, bottom: 14),
    child: Row(
      children: [
        Expanded(
          child: _page == 0 && !wide
              ? const Wordmark()
              : FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _tabs[_page].$1,
                    style: context.type.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
        ),
        if (_page == 2 && _hasCatalog && _section != ServerSection.local)
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * .42,
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                widget.service?.title ?? 'Subsonic',
                style: context.type.labelLarge?.copyWith(
                  color: context.colors.primary,
                ),
              ),
            ),
          )
        else if (_page == 2 ||
            (_page == 0 &&
                widget.gateway.server == null &&
                db.tracks.isNotEmpty))
          TextButton.icon(
            onPressed: _importAction,
            icon: const Icon(Icons.add_rounded),
            label: const Text('导入'),
          )
        else
          const SizedBox(height: 48),
        if (widget.onSwitch != null)
          IconButton(
            tooltip: '切换音乐服务',
            style: IconButton.styleFrom(
              backgroundColor: context.colors.surfaceContainerLowest,
              foregroundColor: context.colors.primary,
            ),
            icon: const Icon(Icons.swap_horiz_rounded),
            onPressed: widget.onSwitch,
          ),
      ],
    ),
  );

  Widget _body() {
    if (_page == 1) {
      return SearchPage(
        library: db,
        player: player,
        gateway: widget.gateway,
        initialSource: _initialSource,
        service: widget.service,
      );
    }
    if (_page == 3) {
      return SettingsPage(
        db,
        service: widget.service,
        onSwitch: widget.onSwitch,
      );
    }
    if (_page == 0 && widget.gateway.server is WebDavClient) {
      return WebDavBrowser(
        location: _dav,
        gateway: widget.gateway,
        player: player,
        library: db,
        onSearch: () => _go(1),
      );
    }
    if (_page == 0 && widget.gateway.server != null) return _serverHome();
    if (_page == 2 && _hasCatalog) {
      return Column(
        children: [
          ServerTabs(
            extended: widget.gateway.server is SubsonicClient,
            selected: _section,
            onSelect: (section) => setState(() {
              _showIndex = false;
              _section = section;
            }),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: switch (_section) {
              ServerSection.songs when _showIndex => ServerIndexView(
                profile: widget.service!.key,
                gateway: widget.gateway,
                library: db,
                player: player,
                onBack: () => setState(() => _showIndex = false),
              ),
              ServerSection.songs => CustomScrollView(
                key: const PageStorageKey('server-songs'),
                slivers: [
                  ServerSongs(
                    pages: _serverSongs,
                    onIndex:
                        widget.gateway.server is SubsonicClient &&
                            widget.service != null
                        ? () => setState(() => _showIndex = true)
                        : null,
                    gateway: widget.gateway,
                    library: db,
                    player: player,
                  ),
                ],
              ),
              ServerSection.playlists => ServerPlaylists(
                gateway: widget.gateway,
                library: db,
                player: player,
              ),
              ServerSection.stars => ServerStars(
                gateway: widget.gateway,
                library: db,
                player: player,
              ),
              ServerSection.artists || ServerSection.albums => ServerCatalog(
                key: ValueKey(_section),
                artists: _section == ServerSection.artists,
                gateway: widget.gateway,
                library: db,
                player: player,
              ),
              ServerSection.local => _collection(),
            },
          ),
        ],
      );
    }
    if (db.tracks.isEmpty && _page == 0) {
      final local = widget.service?.kind == ServiceKind.local;
      return Welcome(
        onImport: _importAction,
        searchLabel: local ? '选择音乐服务' : '搜索在线音乐',
        onSearch: local
            ? widget.onSwitch
            : () =>
                  _go(1, source: widget.service?.source ?? MusicSource.netease),
      );
    }
    return _page == 0 ? _home() : _collection();
  }

  Widget _serverHome() => FutureBuilder<List<Track>>(
    future: _recommendations,
    builder: (context, snapshot) {
      final loading = snapshot.connectionState != ConnectionState.done;
      final songs = snapshot.data ?? const <Track>[];
      final error = snapshot.error;
      return CustomScrollView(
        key: const PageStorageKey('server'),
        slivers: [
          if (_hasCatalog)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 20),
                child: ServerShortcuts(
                  extended: widget.gateway.server is SubsonicClient,
                  name: widget.service?.title ?? '音乐库',
                  onSelect: (section) => _go(2, section: section),
                ),
              ),
            ),
          SliverToBoxAdapter(
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              children: [
                Text(
                  '随机推荐',
                  style: context.type.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Wrap(
                  children: [
                    TextButton.icon(
                      icon: const Icon(Icons.shuffle_rounded),
                      label: Text(error == null ? '换一批' : '重试'),
                      onPressed: loading
                          ? null
                          : () => setState(() {
                              _recommendations = widget.gateway.server!
                                  .randomSongs();
                            }),
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.search_rounded),
                      label: const Text('搜索曲库'),
                      onPressed: () => _go(1),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (loading)
            const SliverToBoxAdapter(
              child: LinearProgressIndicator(semanticsLabel: '正在加载推荐'),
            )
          else if (error != null || songs.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 32),
                child: Text(
                  error == null
                      ? '暂无推荐，试试搜索曲库。'
                      : error is MusicError
                      ? error.message
                      : '推荐加载失败，请重试。',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          else
            Songs(songs, player, library: db, gateway: widget.gateway),
        ],
      );
    },
  );

  Widget _home() {
    final live = player.current != null;
    final saved = live ? null : db.bookmark;
    final feature =
        player.current ??
        saved?.tracks[saved.index] ??
        db.recent ??
        db.tracks.first;
    final latest = db.tracks.take(8).toList();
    final caption = live
        ? '当前曲目'
        : saved != null || db.recent != null
        ? '上次播放'
        : '新加入';

    Future<void> play() {
      if (live) return player.toggle();
      if (saved != null) {
        final active = player;
        if (active is RestorablePlayer) return active.restore(saved);
        return player.start(
          saved.tracks,
          saved.index,
          initialPosition: saved.position,
          initialRepeat: saved.repeat,
        );
      }
      return player.start(
        db.tracks,
        db.tracks.indexWhere((t) => t.key == feature.key),
      );
    }

    return CustomScrollView(
      key: const PageStorageKey('home'),
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 24),
            child: LayoutBuilder(
              builder: (context, box) => Row(
                children: [
                  Cover(
                    feature,
                    gateway: widget.gateway,
                    size: (box.maxWidth * .39).clamp(96.0, 216.0),
                  ),
                  const SizedBox(width: 20),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          caption,
                          style: context.type.labelMedium?.copyWith(
                            color: context.colors.primary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          feature.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.type.titleLarge?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          feature.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.colors.onSurfaceVariant,
                          ),
                        ),
                        if (saved != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            [
                              if (saved.position > Duration.zero)
                                '听到 ${clock(saved.position)}',
                              '离线队列 ${saved.tracks.length} 首',
                            ].join(' · '),
                            style: context.type.bodySmall?.copyWith(
                              color: context.colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                        const SizedBox(height: 14),
                        FilledButton.icon(
                          onPressed: play,
                          icon: Icon(
                            player.playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
                          label: Text(
                            player.error != null
                                ? '重试'
                                : player.playing
                                ? '暂停'
                                : saved != null
                                ? '继续播放'
                                : '播放',
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SliverToBoxAdapter(child: Divider()),
        SliverToBoxAdapter(
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '最近导入',
                  style: context.type.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () => _go(2),
                label: const Text('查看全部'),
                icon: const Icon(Icons.chevron_right_rounded),
                iconAlignment: IconAlignment.end,
              ),
            ],
          ),
        ),
        Songs(latest, player, library: db, gateway: widget.gateway),
      ],
    );
  }

  Widget _collection() {
    final songs = switch (_collectionPage) {
      1 => db.tracks.where(db.favorite).toList(),
      2 => db.tracks.where((song) => song.source != MusicSource.local).toList(),
      _ => db.tracks,
    };
    final labels = ['全部 ${db.tracks.length}', '我喜欢', '已缓存', '歌单'];
    return CustomScrollView(
      key: PageStorageKey('library:$_collectionPage'),
      slivers: [
        SliverToBoxAdapter(
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (var i = 0; i < labels.length; i++)
                ChoiceChip(
                  label: Text(labels[i]),
                  selected: _collectionPage == i,
                  showCheckmark: false,
                  onSelected: (_) => setState(() => _collectionPage = i),
                ),
            ],
          ),
        ),
        if (_collectionPage == 0)
          SliverToBoxAdapter(
            child: LocalCollectionLinks(db, player, widget.gateway),
          ),
        if (_collectionPage == 3) ...[
          SliverToBoxAdapter(
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () async {
                  final name = await playlistName(context);
                  if (name != null) db.createPlaylist(name);
                },
                icon: const Icon(Icons.add_rounded),
                label: const Text('新建歌单'),
              ),
            ),
          ),
          if (db.playlists.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: Text('为通勤、运动或某个心情，建一张歌单。')),
            )
          else
            Playlists(db, player, gateway: widget.gateway),
        ] else if (songs.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Text(switch (_collectionPage) {
                1 => '点一下歌曲旁的爱心，收藏到这里。',
                2 => '在在线歌曲的更多菜单中选择「下载缓存」。',
                _ => '导入本地音乐，或在搜索中寻找喜欢的歌。',
              }, textAlign: TextAlign.center),
            ),
          )
        else ...[
          SliverToBoxAdapter(
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => player.start(songs, 0),
                icon: const Icon(Icons.play_circle_fill_rounded),
                label: Text('播放全部 · ${songs.length} 首'),
              ),
            ),
          ),
          Songs(songs, player, library: db, gateway: widget.gateway),
        ],
      ],
    );
  }
}

/// Navigation is the translucent control layer; song rows stay opaque.
class _NavigationSurface extends StatelessWidget {
  const _NavigationSurface({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final opaque = MediaQuery.highContrastOf(context);
    final colors = context.colors;
    final radius = BorderRadius.circular(34);
    final panel = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLowest.withValues(
          alpha: opaque ? 1 : .88,
        ),
        borderRadius: radius,
        border: Border.all(color: colors.outlineVariant),
      ),
      child: child,
    );
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 2, 12, 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: const [
            BoxShadow(
              color: Color(0x152b4f88),
              blurRadius: 18,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: opaque
              ? panel
              : BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                  child: panel,
                ),
        ),
      ),
    );
  }
}
