import 'package:flutter/material.dart';

import '../core/gateway.dart';
import '../core/library.dart';
import '../core/service.dart';
import '../core/song_pages.dart';
import '../core/music_server.dart';
import '../core/track.dart';
import '../playback/player.dart';
import 'playlist_filter.dart';
import 'private_library.dart';
import 'settings.dart';
import 'style.dart';
import 'server_library.dart';
import 'tracks.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.library,
    required this.player,
    required this.gateway,
    required this.initialSource,
    this.service,
    this.autofocus = false,
  });
  final Library library;
  final Player player;
  final Gateway gateway;
  final MusicSource initialSource;
  final ServiceProfile? service;
  final bool autofocus;
  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  PrivateCollection get _collection =>
      widget.library.collection(widget.gateway, widget.service);
  MusicSource get _initialSource => _collection.hasIndex
      ? MusicSource.local
      : _aggregate && widget.initialSource != MusicSource.local
      ? MusicSource
            .kugou // Stable history key, never sent in aggregate requests.
      : widget.initialSource;
  late MusicSource _source = _initialSource;
  int _limit = 100;
  bool get _aggregate => widget.gateway.aggregateMeting;

  @override
  void didUpdateWidget(SearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.gateway != widget.gateway ||
        oldWidget.service?.key != widget.service?.key ||
        oldWidget.library != widget.library) {
      _input.clear();
      _source = _initialSource;
      _reset();
    }
  }

  Future<List<Track>>? _request;
  SongPages? _pages;
  void _reset() {
    _limit = 100;
    _pages = null;
    _request = null;
  }

  String get _query => _input.text.trim();
  bool get _local => _source == MusicSource.local;

  List<MusicSource> get _sources {
    if (widget.gateway.server != null) {
      return [widget.gateway.serverSource, MusicSource.local];
    }
    if (widget.service?.kind == ServiceKind.local) {
      return const [MusicSource.local];
    }
    if (_aggregate) return const [MusicSource.local, MusicSource.kugou];
    return const [MusicSource.local, ...MusicSource.metingSources];
  }

  String _label(MusicSource source) =>
      source == MusicSource.local && _collection.hasIndex
      ? '本机与索引'
      : _aggregate && source != MusicSource.local
      ? '四大音源'
      : widget.gateway.server != null && source == widget.gateway.serverSource
      ? widget.service?.kind.label ?? source.label
      : source.label;

  @override
  void dispose() {
    _focus.dispose();
    _input.dispose();
    super.dispose();
  }

  // A suggestion is editable, never a request or a server-provided trend.
  void _prefill(String term) {
    _input.value = TextEditingValue(
      text: term,
      selection: TextSelection.collapsed(offset: term.length),
    );
    setState(_reset);
    _focus.requestFocus();
  }

  void _submit() {
    FocusScope.of(context).unfocus();
    if (_query.isEmpty ||
        (!_local && !widget.gateway.configured) ||
        _request != null ||
        _pages != null) {
      return;
    }
    if (widget.gateway.historyScope case final scope?) {
      try {
        widget.library.rememberSearch(scope, _source, _query);
      } catch (_) {
        notice(context, '未能保存搜索历史，本次搜索不受影响');
      }
    }
    if (_local) return;
    setState(() {
      final client = widget.gateway.server;
      if (client is LibraryServer) {
        _pages = SongPages(client, query: _query);
      } else {
        _request = widget.gateway.search(_source, _query);
      }
    });
  }

  Future<void> _clearHistory(String scope, {String? term}) async {
    final source = _source;
    if (term == null) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('清空搜索历史？'),
          content: Text('仅删除当前服务下「${_label(source)}」的搜索历史。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认清空'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    if (scope != widget.gateway.historyScope || source != _source) return;
    try {
      widget.library.clearSearchHistory(scope, source, term: term);
      setState(() {});
    } catch (_) {
      notice(context, '未能删除搜索历史，请重试');
    }
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
    key: ObjectKey(widget.gateway),
    length: _sources.length,
    initialIndex: _sources.indexOf(_source),
    child: CustomScrollView(
      key: const PageStorageKey('search'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverToBoxAdapter(
          child: TextField(
            controller: _input,
            focusNode: _focus,
            autofocus: widget.autofocus,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _submit(),
            onChanged: (_) => setState(_reset),
            decoration: InputDecoration(
              hintText: switch (_source) {
                MusicSource.plex => '搜索歌曲名称',
                MusicSource.webdav => '搜索音乐文件',
                _ => '歌名、歌手或专辑',
              },
              filled: true,
              fillColor: context.colors.surfaceContainerHigh,
              hintStyle: TextStyle(color: context.colors.onSurfaceVariant),
              contentPadding: const EdgeInsets.symmetric(vertical: 14),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(17),
                borderSide: MediaQuery.highContrastOf(context)
                    ? BorderSide(color: context.colors.onSurfaceVariant)
                    : BorderSide.none,
              ),
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _input.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: '清空搜索',
                      onPressed: () {
                        _input.clear();
                        setState(_reset);
                      },
                      icon: const Icon(Icons.cancel_rounded, size: 20),
                    ),
            ),
          ),
        ),
        if (_sources.length > 1)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: TabBar(
                // Re-center the selected source on resize without discarding
                // the query, controller or results above this scroll strip.
                key: ValueKey((
                  MediaQuery.sizeOf(context).width,
                  MediaQuery.textScalerOf(context),
                )),
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                indicatorSize: TabBarIndicatorSize.tab,
                indicatorPadding: const EdgeInsets.symmetric(vertical: 6),
                indicator: ShapeDecoration(
                  color: context.colors.primaryContainer,
                  shape: const StadiumBorder(),
                ),
                labelColor: context.colors.onPrimaryContainer,
                labelPadding: EdgeInsets.symmetric(
                  horizontal: MediaQuery.sizeOf(context).width < 500 ? 7 : 12,
                ),
                tabs: [
                  for (final source in _sources) Tab(text: _label(source)),
                ],
                onTap: (i) {
                  if (_source == _sources[i]) return;
                  setState(() {
                    _source = _sources[i];
                    _reset();
                  });
                },
              ),
            ),
          ),
        if (_query.isEmpty && _collection.active)
          SliverToBoxAdapter(
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.auto_awesome_motion_outlined),
                label: const Text('私人音乐库 · 规则歌单与统计'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => PrivateLibraryPage(
                      library: widget.library,
                      gateway: widget.gateway,
                      service: widget.service,
                      player: widget.player,
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (_query.isEmpty)
          if (widget.gateway.historyScope case final scope?) _history(scope),
        if (_local)
          _localResults()
        else if (!widget.gateway.configured)
          _message(
            '在线搜索需要你自己的授权网关。',
            action: '设置授权网关',
            onTap: () => editGateway(context, widget.library),
          )
        else if (_pages != null)
          ServerSongs(
            key: ObjectKey(_pages),
            pages: _pages!,
            gateway: widget.gateway,
            library: widget.library,
            player: widget.player,
          )
        else if (_request == null && _query.isEmpty)
          SliverToBoxAdapter(
            child: _SearchInvitation(
              source: _label(_source),
              onSuggest: widget.gateway.server == null ? _prefill : null,
            ),
          )
        else if (_request == null)
          _message(
            '仅将本次搜索词发送给当前音乐服务。',
            action: '搜索${_label(_source)}',
            onTap: _submit,
          )
        else
          FutureBuilder<List<Track>>(
            future: _request,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const SliverToBoxAdapter(
                  child: LinearProgressIndicator(semanticsLabel: '正在搜索'),
                );
              }
              if (snapshot.hasError) {
                final error = snapshot.error;
                return _message(
                  error is MusicError ? error.message : '搜索失败，请稍后重试',
                  action: '重新搜索',
                  onTap: () {
                    _request = null;
                    _submit();
                  },
                );
              }
              return _results(snapshot.requireData);
            },
          ),
      ],
    ),
  );

  // Library replaces the immutable track list on import/cache changes.
  // Keep only the current search snapshot, scoped to its live login.
  Object? _localKey;
  List<Track> _device = const [];
  List<Track> _matches = const [];
  String _term = '';

  Widget _localResults() {
    final collection = _collection;
    final server = widget.gateway.server;
    final key = (
      widget.library.tracks,
      widget.gateway,
      widget.service?.key,
      collection.active,
      server?.closed,
      collection.active ? server?.accountScope : null,
    );
    if (_localKey != key || _term != _query) {
      if (_localKey != key) {
        _device = collection.deviceSongs.toList(growable: false);
        _localKey = key;
      }
      _term = _query;
      _matches = filterTracks(_device, _term);
    }
    final songs = _device;
    final local = _matches;
    if (!collection.hasIndex) {
      if (songs.isEmpty) return _message('音乐库还是空的，请先导入本地音乐。');
      return _results(local);
    }
    final keys = local.map((s) => s.key).toSet();
    final indexed = collection
        .indexed(_query)
        .where((s) => !keys.contains(s.key))
        .take(_limit + 1)
        .toList();
    Widget heading(String text) => SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(text, style: context.type.titleMedium),
      ),
    );
    final preview = indexed.isEmpty ? local.length : 3;
    return SliverMainAxisGroup(
      slivers: [
        if (local.isEmpty && indexed.isEmpty) _message('没有找到歌曲，换个关键词试试。'),
        if (local.isNotEmpty) ...[
          heading('本机 · 导入与缓存'),
          Songs(
            local.take(preview).toList(),
            widget.player,
            library: widget.library,
            onPlay: (i) => widget.player.start(local, i),
          ),
        ],
        if (indexed.isNotEmpty) ...[
          heading('${_label(widget.gateway.serverSource)} · 当前账号索引'),
          Songs(
            indexed.take(_limit).toList(),
            widget.player,
            library: widget.library,
          ),
          if (indexed.length > _limit)
            SliverToBoxAdapter(
              child: TextButton(
                onPressed: () => setState(() => _limit += 100),
                child: const Text('更多索引结果'),
              ),
            ),
        ],
        if (local.length > preview) ...[
          heading('更多本机结果'),
          Songs(
            local.skip(preview).toList(),
            widget.player,
            library: widget.library,
            onPlay: (i) => widget.player.start(local, i + preview),
          ),
        ],
      ],
    );
  }

  Widget _history(String scope) {
    final history = widget.library.searchHistory(scope, _source);
    if (history.isEmpty) return const SliverToBoxAdapter();
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '搜索历史',
                    style: context.type.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => _clearHistory(scope),
                  child: const Text('清空'),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final term in history)
                  InputChip(
                    label: Text(
                      term,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onPressed: () => _prefill(term),
                    onDeleted: () => _clearHistory(scope, term: term),
                    deleteButtonTooltipMessage: '删除「$term」',
                    deleteIcon: const Icon(Icons.close_rounded, size: 18),
                    backgroundColor: context.colors.surfaceContainerHigh,
                    side: BorderSide.none,
                    shape: const StadiumBorder(),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _results(List<Track> songs) => songs.isEmpty
      ? _message('没有找到歌曲，换个关键词试试。')
      : Songs(
          songs,
          widget.player,
          library: widget.library,
          gateway: widget.gateway,
        );

  Widget _message(String message, {String? action, VoidCallback? onTap}) =>
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: 32),
          child: Column(
            children: [
              if (action == null) ...[
                Icon(
                  _local
                      ? Icons.library_music_rounded
                      : Icons.search_off_rounded,
                  size: 48,
                  color: context.colors.onSurfaceVariant,
                ),
                const SizedBox(height: 16),
              ],
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(color: context.colors.onSurfaceVariant),
              ),
              if (action != null) ...[
                const SizedBox(height: 16),
                FilledButton(onPressed: onTap, child: Text(action)),
              ],
            ],
          ),
        ),
      );
}

class _SearchInvitation extends StatelessWidget {
  const _SearchInvitation({required this.source, required this.onSuggest});

  final String source;
  final ValueChanged<String>? onSuggest;
  static const _ideas = [
    ('晚风', Icons.air_rounded),
    ('日落', Icons.wb_twilight_rounded),
    ('雨天', Icons.umbrella_rounded),
    ('海边', Icons.waves_rounded),
  ];

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = box.maxWidth >= 540;
      final inset = wide ? 32.0 : 18.0;
      final clear =
          MediaQuery.highContrastOf(context) ||
          box.maxWidth < MediaQuery.textScalerOf(context).scale(14) * 17;
      final paper = context.colors.surface;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            constraints: BoxConstraints(
              minHeight: (box.maxWidth * .3).clamp(168, 254),
            ),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              image: DecorationImage(
                image: horizonArt(context),
                fit: BoxFit.cover,
                alignment: const Alignment(0, .46),
              ),
            ),
            child: Container(
              alignment: Alignment.centerLeft,
              padding: EdgeInsets.fromLTRB(
                inset,
                24,
                clear ? inset : box.maxWidth * (wide ? .5 : .33),
                24,
              ),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    paper.withValues(alpha: .88),
                    paper.withValues(alpha: .76),
                    paper.withValues(alpha: clear ? .76 : 0),
                  ],
                  stops: [0, wide ? .38 : .54, wide ? .62 : .86],
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '想听什么？',
                    style: TextStyle(
                      fontSize: wide ? 34 : 24,
                      fontWeight: FontWeight.w800,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '输入关键词，在$source搜索。',
                    style: TextStyle(fontSize: wide ? 16 : 14, height: 1.5),
                  ),
                ],
              ),
            ),
          ),
          if (onSuggest case final suggest?) ...[
            const SizedBox(height: 24),
            Text(
              '试试这些词',
              style: context.type.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: wide ? 10 : 6,
              runSpacing: 6,
              children: [
                for (final (term, icon) in _ideas)
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      backgroundColor: context.colors.surfaceContainerHigh,
                      foregroundColor: context.colors.onSurface,
                      padding: EdgeInsets.symmetric(horizontal: wide ? 18 : 9),
                    ),
                    onPressed: () => suggest(term),
                    icon: Icon(icon, color: context.colors.primary, size: 20),
                    label: Text(term),
                  ),
              ],
            ),
          ],
        ],
      );
    },
  );
}
