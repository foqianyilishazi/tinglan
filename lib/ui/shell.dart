import 'dart:io' show File;
import 'dart:ui' show ImageFilter;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/desktop_panels.dart';
import '../core/gateway.dart';
import '../core/l10n.dart';
import '../core/library.dart';
import '../core/playlist_order.dart';
import '../core/resume.dart';
import '../core/service.dart';
import '../core/song_pages.dart';
import '../core/music_server.dart' hide ServerCatalog;
import '../core/track.dart';
import '../core/webdav.dart';
import '../playback/player.dart';
import 'desktop_controls.dart';
import 'downloads.dart';
import 'duo_viewport.dart';
import 'listening_feature.dart';
import 'local_collection.dart';
import 'music_sidebar.dart';
import 'now_playing.dart';
import 'recent_shelf.dart';
import 'search.dart';
import 'settings.dart';
import 'style.dart';
import 'server_library.dart';
import 'server_catalog.dart';
import 'tracks.dart';
import 'webdav_browser.dart';
import 'welcome.dart';

part 'home_picks.dart';
part 'home_mixes.dart';

class Shell extends StatefulWidget {
  const Shell({
    super.key,
    required this.library,
    required this.gateway,
    required this.player,
    this.service,
    this.onSwitch,
    this.onQuickSwitch,
    this.desktopPanels,
  });
  final Library library;
  final Gateway gateway;
  final Player player;
  final ServiceProfile? service;
  final VoidCallback? onSwitch;
  final VoidCallback? onQuickSwitch;
  final DesktopPanels? desktopPanels;
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  late int _page =
      widget.service?.kind == ServiceKind.meting && _savedOnline == null
      ? 1
      : 0;

  PlaybackBookmark? get _savedOnline =>
      player.current == null ? widget.gateway.history?.resume.read() : null;
  List<Track> get _recent => widget.gateway.history?.recent ?? const [];

  bool _choosing = false;

  int _collectionPage = 0;
  ServerSection _section = ServerSection.songs;
  bool _showIndex = false;
  int _preview = 0;
  bool get _wide => MediaQuery.sizeOf(context).width >= 760;
  List<ServerSection> get _sections {
    final server = widget.gateway.server;
    if (server is! LibraryServer) return const [];
    return [
      ServerSection.songs,
      if (server.playlistsAvailable) ServerSection.playlists,
      if (server case StarredServer(starsAvailable: true)) ServerSection.stars,
      if (server is CatalogServer && server.catalogAvailable) ...[
        ServerSection.albums,
        ServerSection.artists,
      ],
      ServerSection.local,
    ];
  }

  bool get _hasCatalog => widget.gateway.server is LibraryServer;
  VoidCallback? get _openIndex {
    final server = widget.gateway.server;
    if (widget.service == null ||
        (server is! LibraryServer && server is! IndexableServer)) {
      return null;
    }
    return () => setState(() => _showIndex = true);
  }

  Widget _indexView() => ServerIndexView(
    profile: widget.service!.key,
    gateway: widget.gateway,
    library: db,
    player: player,
    onBack: () => setState(() => _showIndex = false),
  );

  late final _serverSongs = SongPages(widget.gateway.server as LibraryServer);
  MusicSource get _defaultSource =>
      widget.gateway.server?.source ??
      widget.service?.source ??
      MusicSource.local;
  late MusicSource _initialSource = _defaultSource;
  late final _dav = DavLocation(widget.gateway.server as WebDavClient);
  // Keep the same recommendations across player notifications and tab changes.
  Future<List<Track>>? _recommendations;

  Library get db => widget.library;
  Player get player => widget.player;
  VoidCallback? get _importAction => _choosing || db.importing ? null : _import;

  int _homeRequest = 0;
  String? _pendingHome;

  int _beginPick(String? key) {
    setState(() => _pendingHome = key);
    return ++_homeRequest;
  }

  void _cancelPick() => _beginPick(null);

  void _go(
    int page, {
    MusicSource? source,
    ServerSection? section,
    int localPage = 0,
  }) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _page = page;
      _homeRequest++;
      _pendingHome = null;
      _initialSource = source ?? _defaultSource;
      if (page == 2) _collectionPage = localPage;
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
    final l10n = context.l10n;
    final tabs = localizedMusicTabs(l10n);
    final width = MediaQuery.sizeOf(context).width;
    final wide = _wide;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    // UIKit reports the physical bar edge. Only trade the bottom bar for a
    // compact rail when it still leaves a phone-sized content column.
    final edge = DuoViewport.navigationEdgeOf(context);
    const railWidth = 64.0;
    final available = width - MediaQuery.paddingOf(context).horizontal;
    final rail = !wide && edge != null && available >= 320 + railWidth;
    return DesktopPlaybackShortcuts(
      player: player,
      child: Scaffold(
        bottomNavigationBar: wide || rail || keyboard
            ? null
            : _NavigationSurface(
                child: NavigationBar(
                  selectedIndex: _page,
                  onDestinationSelected: _go,
                  destinations: [
                    for (final tab in tabs)
                      NavigationDestination(
                        icon: Icon(tab.$2),
                        selectedIcon: Icon(tab.$3),
                        label: tab.$1,
                      ),
                  ],
                ),
              ),
        body: SafeArea(
          bottom: wide || rail || keyboard,
          child: Row(
            textDirection: switch (edge) {
              AxisDirection.left => TextDirection.ltr,
              AxisDirection.right => TextDirection.rtl,
              _ => null,
            },
            children: [
              if (wide)
                MusicSidebar(
                  page: _page,
                  selected: _section,
                  sections: _sections,
                  localPage: _collectionPage,
                  onPage: _go,
                  onServer: (section) => _go(2, section: section),
                  onLocal: (index) => _go(2, localPage: index),
                )
              else if (rail)
                NavigationRail(
                  minWidth: railWidth,
                  scrollable: true,
                  groupAlignment: 0.5,
                  selectedIndex: _page,
                  onDestinationSelected: _go,
                  destinations: [
                    for (final tab in tabs)
                      NavigationRailDestination(
                        icon: Icon(tab.$2),
                        selectedIcon: Icon(tab.$3),
                        label: Text(tab.$1),
                      ),
                  ],
                ),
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
                            constraints: const BoxConstraints(maxWidth: 1160),
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: width >= 960
                                    ? 36
                                    : wide
                                    ? 24
                                    : 18,
                              ),
                              child: Column(
                                children: [
                                  _header(
                                    wide,
                                    rail ? available - railWidth : width,
                                  ),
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
                          builder: (context, value, _) =>
                              LinearProgressIndicator(
                                value: value,
                                semanticsLabel: '导入进度',
                              ),
                        ),
                      if (player.current != null)
                        MiniPlayer(
                          player,
                          db,
                          gateway: widget.gateway,
                          desktopPanels: widget.desktopPanels,
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(bool wide, double width) {
    final l10n = context.l10n;
    final tabs = localizedMusicTabs(l10n);
    final locals = localizedLocalSections(l10n);
    final colors = context.colors;
    final home = _page == 0;
    final directory = widget.gateway.server is WebDavClient;
    final title = switch (_page) {
      0 when directory => l10n.folderTitle,
      0 => l10n.listenNow,
      2 when wide && !_hasCatalog =>
        _collectionPage == 0
            ? l10n.allMusicCount(db.tracks.length)
            : locals[_collectionPage].$1,
      _ => tabs[_page].$1,
    };
    final canImport =
        (_page == 2 && (!_hasCatalog || _section == ServerSection.local)) ||
        (home && widget.gateway.server == null && db.tracks.isNotEmpty);
    final service = widget.service;
    final showName =
        service != null &&
        !canImport &&
        (home ||
            _page == 2 ||
            (wide && _page == 1 && service.kind == ServiceKind.meting));
    final search = home && !directory && widget.gateway.server != null;
    final quick = widget.onQuickSwitch;
    final compact =
        !wide &&
        quick != null &&
        (width < 365 || MediaQuery.textScalerOf(context).scale(14) > 20);
    return Padding(
      padding: EdgeInsets.only(top: wide ? 20 : 8, bottom: wide ? 18 : 10),
      child: Row(
        children: [
          Expanded(
            child: home && !wide
                ? const Wordmark(size: 32)
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      title,
                      style: context.type.headlineMedium?.copyWith(
                        fontSize: wide ? 30 : 26,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
          ),
          if (canImport && compact)
            IconButton(
              onPressed: _importAction,
              tooltip: l10n.importLabel,
              icon: const Icon(Icons.add_rounded),
            )
          else if (canImport)
            TextButton.icon(
              onPressed: _importAction,
              icon: const Icon(Icons.add_rounded),
              label: Text(l10n.importLabel),
            ),
          if (search && wide) ...[
            TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: colors.onSurfaceVariant,
                backgroundColor: colors.surfaceContainerHigh,
                minimumSize: const Size(136, 42),
                alignment: Alignment.centerLeft,
              ),
              onPressed: () => _go(1),
              icon: const Icon(Icons.search_rounded, size: 20),
              label: Text(l10n.searchLibrary),
            ),
            const SizedBox(width: 10),
          ],
          if (_recent.isNotEmpty && (!home || directory))
            IconButton(
              tooltip: l10n.onlineHistoryTooltip,
              icon: const Icon(Icons.history_rounded),
              onPressed: () => _showHistory(online: true),
            ),
          if (quick != null)
            IconButton(
              onPressed: quick,
              tooltip: l10n.quickSwitchService,
              icon: const Icon(Icons.swap_calls_rounded),
            ),
          if (widget.onSwitch != null)
            Tooltip(
              message: l10n.switchServiceTooltip,
              child: showName && !compact
                  ? ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: width * (wide ? .22 : .5),
                      ),
                      child: TextButton.icon(
                        onPressed: widget.onSwitch,
                        iconAlignment: IconAlignment.end,
                        icon: const Icon(Icons.unfold_more_rounded, size: 18),
                        label: Text(
                          service.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        style: TextButton.styleFrom(
                          backgroundColor: colors.surfaceContainerHigh,
                          foregroundColor: colors.onSurface,
                          minimumSize: const Size(48, 42),
                        ),
                      ),
                    )
                  : IconButton(
                      style: IconButton.styleFrom(
                        backgroundColor: colors.surfaceContainerHigh,
                        foregroundColor: colors.primary,
                      ),
                      icon: const Icon(Icons.swap_horiz_rounded),
                      onPressed: widget.onSwitch,
                    ),
            )
          else
            const SizedBox(height: 46),
        ],
      ),
    );
  }

  Widget _body() {
    if (_page == 1) {
      return SearchPage(
        library: db,
        player: player,
        gateway: widget.gateway,
        initialSource: _initialSource,
        autofocus: widget.service?.kind != ServiceKind.meting,
        service: widget.service,
      );
    }
    if (_page == 3) {
      return SettingsPage(
        db,
        service: widget.service,
        onSwitch: widget.onSwitch,
        desktopPanels: widget.desktopPanels,
        onDownloads: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => DownloadsPage(
              library: db,
              gateway: widget.gateway,
              player: player,
            ),
          ),
        ),
      );
    }
    if (_page == 0 && widget.gateway.server is WebDavClient) {
      if (_showIndex) return _indexView();
      return WebDavBrowser(
        header: _savedOnline == null
            ? null
            : _resumeFeature(_savedOnline!, online: true),
        location: _dav,
        gateway: widget.gateway,
        player: player,
        library: db,
        onSearch: () => _go(1),
        onIndex: _openIndex,
      );
    }
    if (_page == 0 && widget.gateway.server != null) return _serverHome();
    if (_page == 2 && _hasCatalog) {
      return Column(
        children: [
          if (!_wide) ...[
            ServerTabs(
              sections: _sections,
              selected: _section,
              onSelect: (section) => setState(() {
                _showIndex = false;
                _section = section;
              }),
            ),
            const SizedBox(height: 8),
          ],
          Expanded(
            child: switch (_section) {
              ServerSection.songs when _showIndex => _indexView(),
              ServerSection.songs => CustomScrollView(
                key: const PageStorageKey('server-songs'),
                slivers: [
                  ServerSongs(
                    pages: _serverSongs,
                    onIndex: _openIndex,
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
    final current = player.current;
    if (_page == 0 &&
        widget.service?.kind == ServiceKind.meting &&
        (_savedOnline != null ||
            _recent.isNotEmpty ||
            (current != null && widget.gateway.canAccess(current)))) {
      return CustomScrollView(
        key: const PageStorageKey('meting-history'),
        slivers: [
          if (_savedOnline case final saved?)
            SliverToBoxAdapter(child: _resumeFeature(saved, online: true))
          else if (current != null)
            SliverToBoxAdapter(
              child: ListeningFeature(
                song: current,
                gateway: widget.gateway,
                caption: '当前曲目',
                playing: player.playing,
                action: player.error != null
                    ? '重试'
                    : player.playing
                    ? '暂停'
                    : '播放',
                onPlay: player.manualToggle,
              ),
            ),
          SliverToBoxAdapter(
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _go(1),
                icon: const Icon(Icons.search_rounded),
                label: const Text('搜索在线音乐'),
              ),
            ),
          ),
          _mixes(),
          if (_recent.isNotEmpty) _shelf(_recent, online: true),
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
    // Attach the listener in this frame, even if a retry fails immediately.
    future: _recommendations ??= widget.gateway.server!.randomSongs(),
    builder: (context, snapshot) {
      final loading = snapshot.connectionState != ConnectionState.done;
      final songs = snapshot.data ?? const <Track>[];
      final error = snapshot.error;
      final showSongs = !loading && error == null && songs.isNotEmpty;
      final saved = _savedOnline;
      final feature = saved == null && showSongs
          ? SliverToBoxAdapter(child: _featuredRecommendation(songs))
          : null;
      final shortcutsFirst =
          !_wide &&
          _hasCatalog &&
          MediaQuery.textScalerOf(context).scale(16) >= 24;
      return CustomScrollView(
        key: const PageStorageKey('server'),
        slivers: [
          if (saved != null)
            SliverToBoxAdapter(child: _resumeFeature(saved, online: true)),
          ..._serverPicks(),
          if (feature != null && !shortcutsFirst) feature,
          if (_hasCatalog && !_wide)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: ServerShortcuts(
                  sections: _sections
                      .where((item) => item != ServerSection.local)
                      .toList(),
                  onSelect: (section) => _go(2, section: section),
                ),
              ),
            ),
          if (feature != null && shortcutsFirst) feature,
          _mixes(),
          if (_recent.isNotEmpty) _shelf(_recent, online: true),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(
                top: _wide && _recent.isEmpty ? 18 : 4,
                bottom: 4,
              ),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _sectionTitle('随机推荐'),
                  Wrap(
                    children: [
                      TextButton.icon(
                        icon: const Icon(Icons.refresh_rounded),
                        label: Text(error == null ? '换一批' : '重试'),
                        onPressed: loading
                            ? null
                            : () => setState(() {
                                _preview = 0;
                                _recommendations = null;
                              }),
                      ),
                      if (!_wide)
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
          ),
          if (loading)
            const SliverToBoxAdapter(
              child: LinearProgressIndicator(semanticsLabel: '正在加载推荐'),
            )
          else if (!showSongs)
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
            Songs(
              songs,
              player,
              library: db,
              gateway: widget.gateway,
              onPlay: (index) {
                setState(() => _preview = index);
                player.start(songs, index);
              },
            ),
        ],
      );
    },
  );

  Widget _sectionTitle(String text) => Text(
    text,
    style: context.type.titleLarge?.copyWith(
      fontSize: _wide ? 22 : 19,
      fontWeight: FontWeight.w800,
    ),
  );

  Widget _featuredRecommendation(List<Track> songs) {
    final index = _preview % songs.length;
    final song = songs[index];
    final current = identical(player.current, song) && player.index == index;
    final playing = current && player.playing;
    return ListeningFeature(
      song: song,
      gateway: widget.gateway,
      caption: '随心听',
      action: playing ? '暂停' : '播放',
      playing: playing,
      onPlay: () =>
          current ? player.manualToggle() : player.start(songs, index),
      onBrowse: songs.length == 1
          ? null
          : (step) => setState(() => _preview = (index + step) % songs.length),
    );
  }

  void _showHistory({required bool online}) =>
      openListeningHistory(context, db, player, widget.gateway, online: online);

  Widget _shelf(List<Track> songs, {required bool online}) =>
      SliverToBoxAdapter(
        child: RecentShelf(
          songs: songs,
          player: player,
          gateway: widget.gateway,
          open: () => _showHistory(online: online),
        ),
      );

  Future<void> _newestAlbums() async {
    _cancelPick();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => DesktopPlaybackShortcuts(
          player: player,
          child: Scaffold(
            appBar: AppBar(title: Text(context.l10n.recentlyAdded)),
            body: SafeArea(
              child: Column(
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: ServerCatalog(
                        gateway: widget.gateway,
                        library: db,
                        player: player,
                        artists: false,
                        newest: true,
                      ),
                    ),
                  ),
                  ListenableBuilder(
                    listenable: player,
                    builder: (_, _) => MiniPlayer(
                      player,
                      db,
                      gateway: widget.gateway,
                      desktopPanels: widget.desktopPanels,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Widget _resumeFeature(PlaybackBookmark saved, {required bool online}) {
    final active = player;
    return ListeningFeature(
      gateway: widget.gateway,
      song: saved.tracks[saved.index],
      caption: context.l10n.lastPlayed,
      action: context.l10n.continuePlayback,
      resumePosition: saved.position,
      progress: context.l10n.savedQueue(
        online,
        saved.tracks.length,
        saved.position > Duration.zero ? clock(saved.position) : null,
      ),
      onPlay: () => active is RestorablePlayer
          ? active.restore(saved)
          : active.start(
              saved.tracks,
              saved.index,
              initialPosition: saved.position,
              initialRepeat: saved.repeat,
            ),
    );
  }

  Widget _home() {
    final live = player.current != null;
    final saved = live ? null : db.bookmark;
    final feature = player.current ?? db.recent ?? db.tracks.first;
    final latest = db.tracks.take(8).toList();
    return CustomScrollView(
      key: const PageStorageKey('home'),
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: saved != null
                ? _resumeFeature(saved, online: false)
                : ListeningFeature(
                    gateway: widget.gateway,
                    song: feature,
                    caption: live
                        ? '当前曲目'
                        : db.recent != null
                        ? '上次播放'
                        : '新加入',
                    playing: player.playing,
                    action: player.error != null
                        ? '重试'
                        : player.playing
                        ? '暂停'
                        : '播放',
                    onPlay: () => live
                        ? player.manualToggle()
                        : player.start(
                            db.tracks,
                            db.tracks.indexWhere((t) => t.key == feature.key),
                          ),
                  ),
          ),
        ),
        ..._localPicks(),
        _mixes(),
        SliverToBoxAdapter(
          child: Wrap(
            spacing: 12,
            children: [
              TextButton.icon(
                icon: const Icon(Icons.album_outlined),
                label: const Text('浏览专辑'),
                onPressed: () =>
                    openLocalAlbums(context, db, player, widget.gateway),
              ),
              TextButton.icon(
                icon: const Icon(Icons.queue_music_rounded),
                label: const Text('我的歌单'),
                onPressed: () => _go(2, localPage: 3),
              ),
            ],
          ),
        ),
        if (db.recentTracks.isNotEmpty) _shelf(db.recentTracks, online: false),
        SliverToBoxAdapter(
          child: Row(
            children: [
              Expanded(child: _sectionTitle('最近导入')),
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
    final labels = [
      '全部 ${db.tracks.length}',
      for (final item in localSections.skip(1)) item.$1,
    ];
    return CustomScrollView(
      key: PageStorageKey('library:$_collectionPage'),
      slivers: [
        if (!_wide || _hasCatalog)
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
          alpha: opaque ? 1 : .78,
        ),
        borderRadius: radius,
        border: Border.all(
          color: colors.outlineVariant.withValues(alpha: opaque ? 1 : .72),
        ),
        gradient: opaque
            ? null
            : LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  colors.surfaceContainerLowest.withValues(alpha: .84),
                  colors.primaryContainer.withValues(alpha: .34),
                ],
              ),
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
