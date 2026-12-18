import 'package:flutter/material.dart';

import '../core/gateway.dart';
import '../core/library.dart';
import '../core/service.dart';
import '../core/song_pages.dart';
import '../core/music_server.dart';
import '../core/track.dart';
import '../playback/player.dart';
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
  });
  final Library library;
  final Player player;
  final Gateway gateway;
  final MusicSource initialSource;
  final ServiceProfile? service;
  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _input = TextEditingController();
  late MusicSource _source = widget.initialSource;
  Future<List<Track>>? _request;
  SongPages? _pages;
  void _reset() {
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
    return const [MusicSource.local, ...MusicSource.metingSources];
  }

  String _label(MusicSource source) =>
      widget.gateway.server != null && source == widget.gateway.serverSource
      ? widget.service?.kind.label ?? 'Subsonic'
      : source.label;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _submit() {
    FocusScope.of(context).unfocus();
    if (_local ||
        _query.isEmpty ||
        !widget.gateway.configured ||
        _request != null ||
        _pages != null) {
      return;
    }
    setState(() {
      final client = widget.gateway.server;
      if (client is LibraryServer) {
        _pages = SongPages(client, query: _query);
      } else {
        _request = widget.gateway.search(_source, _query);
      }
    });
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: _sources.length,
    initialIndex: _sources.indexOf(_source),
    child: CustomScrollView(
      key: const PageStorageKey('search'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverToBoxAdapter(
          child: TextField(
            controller: _input,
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
              fillColor: context.colors.surfaceContainerLowest,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide.none,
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
                      icon: const Icon(Icons.close_rounded),
                    ),
            ),
          ),
        ),
        if (_sources.length > 1)
          SliverToBoxAdapter(
            child: TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              labelPadding: const EdgeInsets.symmetric(horizontal: 12),
              tabs: [for (final source in _sources) Tab(text: _label(source))],
              onTap: (i) {
                if (_source == _sources[i]) return;
                setState(() {
                  _source = _sources[i];
                  _reset();
                });
              },
            ),
          ),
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
        else if (_request == null)
          _message(
            _query.isEmpty
                ? '输入关键词，在${_label(_source)}搜索。'
                : '仅将本次搜索词发送给当前音乐服务。',
            action: _query.isEmpty ? null : '搜索${_label(_source)}',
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

  Widget _localResults() {
    final songs = widget.library.tracks;
    if (songs.isEmpty) return _message('音乐库还是空的，请先导入本地音乐。');
    final query = _query.toLowerCase();
    return _results(
      query.isEmpty
          ? songs
          : songs
                .where(
                  (song) => [
                    song.title,
                    song.artist,
                    song.album,
                  ].any((part) => part.toLowerCase().contains(query)),
                )
                .toList(),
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
                      : Icons.graphic_eq_rounded,
                  size: 58,
                  color: context.colors.primary,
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
