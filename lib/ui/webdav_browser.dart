import 'package:flutter/material.dart';

import '../core/gateway.dart';
import '../core/library.dart';
import '../core/track.dart';
import '../core/music_server.dart';
import 'server_library.dart';
import '../core/webdav.dart';
import '../playback/player.dart';
import 'style.dart';
import 'tracks.dart';

/// Owned by one Shell, so tab changes keep the folder but switching servers
/// drops the path, listing and credentials together.
class DavLocation {
  DavLocation(this.client);
  final WebDavClient client;
  final folders = <({String name, Uri uri})>[];
  late Future<WebDavListing> listing = client.browse();

  void reload() => listing = client.browse(folders.lastOrNull?.uri);
}

class WebDavBrowser extends StatefulWidget {
  const WebDavBrowser({
    super.key,
    required this.location,
    required this.gateway,
    required this.player,
    required this.library,
    required this.onSearch,
    this.onIndex,
    this.header,
  });
  final Widget? header;
  final DavLocation location;
  final Gateway gateway;
  final Player player;
  final Library library;
  final VoidCallback onSearch;
  final VoidCallback? onIndex;

  @override
  State<WebDavBrowser> createState() => _WebDavBrowserState();
}

class _WebDavBrowserState extends State<WebDavBrowser> {
  ServerPlaylist? _selected;
  DavLocation get location => widget.location;

  void _parent() {
    if (location.folders.isEmpty) return;
    setState(() {
      location.folders.removeLast();
      location.reload();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_selected case final list?) {
      return PlaylistDetail(
        list: list,
        load: location.client.playlistSongs,
        onBack: () => setState(() => _selected = null),
        gateway: widget.gateway,
        player: widget.player,
        library: widget.library,
      );
    }
    final current = location.folders.lastOrNull;
    return PopScope(
      canPop: current == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _parent();
      },
      child: Column(
        children: [
          Row(
            children: [
              if (current != null)
                IconButton(
                  tooltip: '上一级目录',
                  onPressed: _parent,
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
              Expanded(
                child: Text(
                  current?.name ?? 'WebDAV 音乐目录',
                  style: context.type.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (current == null && widget.onIndex != null)
                IconButton(
                  tooltip: '同步曲库',
                  onPressed: widget.onIndex,
                  icon: const Icon(Icons.cloud_sync_outlined),
                ),
              IconButton(
                tooltip: '搜索音乐目录',
                onPressed: widget.onSearch,
                icon: const Icon(Icons.search_rounded),
              ),
              IconButton(
                tooltip: '刷新目录',
                onPressed: () => setState(location.reload),
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          const Divider(),
          Expanded(
            child: FutureBuilder<WebDavListing>(
              future: location.listing,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Align(
                    alignment: Alignment.topCenter,
                    child: LinearProgressIndicator(semanticsLabel: '正在读取目录'),
                  );
                }
                if (snapshot.hasError) {
                  final e = snapshot.error;
                  return ListView(
                    children: [
                      const SizedBox(height: 32),
                      Text(
                        e is MusicError ? e.message : '读取目录失败',
                        textAlign: TextAlign.center,
                      ),
                      TextButton(
                        onPressed: () => setState(location.reload),
                        child: const Text('重试'),
                      ),
                    ],
                  );
                }
                final data = snapshot.requireData;
                return CustomScrollView(
                  key: PageStorageKey(current?.uri ?? location.client.base),
                  slivers: [
                    if (current == null && widget.header != null)
                      SliverToBoxAdapter(child: widget.header),
                    SliverList.builder(
                      itemCount: data.folders.length,
                      itemBuilder: (context, i) {
                        final folder = data.folders[i];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.folder_rounded,
                            color: context.colors.primary,
                            size: 32,
                          ),
                          title: Text(
                            folder.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => setState(() {
                            location.folders.add(folder);
                            location.reload();
                          }),
                        );
                      },
                    ),
                    SliverList.builder(
                      itemCount: data.playlists.length,
                      itemBuilder: (context, i) {
                        final list = data.playlists[i];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Sleeve('dav:${list.id}', size: 38),
                          title: Text(
                            list.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: const Text('播放列表'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => setState(() => _selected = list),
                        );
                      },
                    ),
                    if (data.songs.isNotEmpty) ...[
                      SliverToBoxAdapter(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            icon: const Icon(Icons.play_circle_fill_rounded),
                            label: Text('播放本目录 · ${data.songs.length} 首'),
                            onPressed: () => widget.player.start(data.songs, 0),
                          ),
                        ),
                      ),
                      Songs(
                        data.songs,
                        widget.player,
                        library: widget.library,
                        gateway: widget.gateway,
                      ),
                    ] else if (data.folders.isEmpty && data.playlists.isEmpty)
                      const SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.only(top: 36),
                          child: Text(
                            '这个目录下没有可播放的音乐',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
