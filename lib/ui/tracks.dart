import 'package:flutter/material.dart';
import '../core/gateway.dart';
import '../core/library.dart';
import '../core/track.dart';
import '../core/subsonic.dart';
import '../playback/player.dart';
import 'playlist_sort.dart';
import 'style.dart';

part 'server_actions.dart';

void notice(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

Future<String?> playlistName(
  BuildContext context, {
  String? initial,
  bool remote = false,
}) {
  var name = initial ?? '';
  final target = remote ? '服务器歌单' : '歌单';
  final form = GlobalKey<FormState>();
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(initial == null ? '新建$target' : '重命名$target'),
      scrollable: true,
      content: Form(
        key: form,
        child: TextFormField(
          initialValue: name,
          autofocus: true,
          maxLength: 64,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(labelText: '歌单名称'),
          onChanged: (value) => name = value,
          validator: (value) =>
              value == null || value.trim().isEmpty ? '请输入歌单名称' : null,
          onFieldSubmitted: (_) {
            if (form.currentState!.validate()) {
              Navigator.pop(context, name.trim());
            }
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            if (form.currentState!.validate()) {
              Navigator.pop(context, name.trim());
            }
          },
          child: Text(initial == null ? '创建' : '保存'),
        ),
      ],
    ),
  );
}

class SongRow extends StatelessWidget {
  const SongRow({
    super.key,
    required this.song,
    required this.selected,
    required this.onTap,
    this.leading,
    this.trailing,
    this.gateway,
  });
  final Track song;
  final bool selected;
  final VoidCallback onTap;
  final Widget? leading;
  final Widget? trailing;
  final Gateway? gateway;
  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(vertical: 3),
    leading: leading ?? Cover(song, gateway: gateway),
    onTap: onTap,
    selected: selected,
    selectedTileColor: context.colors.primaryContainer.withValues(alpha: .5),
    title: Text(
      song.title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontWeight: FontWeight.w600),
    ),
    subtitle: Text(
      [song.artist, if (song.album.isNotEmpty) song.album].join(' · '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    trailing:
        trailing ??
        (selected
            ? const Icon(Icons.equalizer_rounded)
            : Text(clock(song.duration))),
  );
}

class Songs extends StatelessWidget {
  const Songs(
    this.songs,
    this.player, {
    super.key,
    this.library,
    this.gateway,
    this.playlistId,
    this.onPlay,
    this.onRemoveFromServer,
  });
  final List<Track> songs;
  final Player player;
  final Library? library;
  final Gateway? gateway;
  final int? playlistId;
  final ValueChanged<int>? onPlay;
  final ValueChanged<int>? onRemoveFromServer;

  int _playingOccurrence() {
    final current = player.current;
    if (current == null) return -1;
    if (player.index >= 0 &&
        player.index < songs.length &&
        identical(songs[player.index], current)) {
      return player.index;
    }
    // Re-sorting a playlist doesn't change the current queue. Match the
    // occurrence, not just its ID, when a song was added more than once.
    final match = songs.indexWhere((song) => identical(song, current));
    if (match >= 0) return match;
    // Refreshing the list creates new objects. Use a single matching row.
    if (player.index >= 0 &&
        player.index < songs.length &&
        songs[player.index].key == current.key) {
      return player.index;
    }
    return songs.indexWhere((song) => song.key == current.key);
  }

  @override
  Widget build(BuildContext context) {
    late final playing = _playingOccurrence();
    return SliverList.builder(
      itemCount: songs.length,
      itemBuilder: (context, i) {
        final song = songs[i];
        final db = library;
        final cached =
            song.source != MusicSource.local && db?.cachedPath(song) != null;
        return SongRow(
          // The same track can occur several times in a server playlist.
          key: ValueKey((song.key, i)),
          song: song,
          gateway: gateway,
          selected: player.current?.key == song.key && playing == i,
          onTap: () {
            final play = onPlay;
            if (play != null) {
              play(i);
            } else {
              player.start(songs, i);
            }
          },
          trailing: db == null
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (MediaQuery.sizeOf(context).width > 700 &&
                        song.duration != null)
                      Padding(
                        padding: const EdgeInsets.only(right: 16),
                        child: Text(
                          clock(song.duration),
                          style: context.type.bodySmall?.copyWith(
                            color: context.colors.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    if (db.downloading(song))
                      const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            semanticsLabel: '正在缓存',
                          ),
                        ),
                      )
                    else if (cached)
                      Icon(
                        Icons.download_done_rounded,
                        size: 18,
                        color: context.colors.onSurfaceVariant,
                      ),
                    if (song.source == MusicSource.local) Favorite(db, song),
                    if (gateway != null &&
                        MediaQuery.sizeOf(context).width >= 600)
                      ServerFavorite(song, gateway!),
                    SongMenu(
                      song,
                      db,
                      player,
                      gateway: gateway,
                      playlistId: playlistId,
                      onRemoveFromServer: onRemoveFromServer == null
                          ? null
                          : () => onRemoveFromServer!(i),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

class SongMenu extends StatelessWidget {
  const SongMenu(
    this.song,
    this.library,
    this.player, {
    super.key,
    this.gateway,
    this.playlistId,
    this.onRemoveFromServer,
  });
  final Track song;
  final Library library;
  final Player player;
  final Gateway? gateway;
  final int? playlistId;
  final VoidCallback? onRemoveFromServer;

  SubsonicClient? get _server {
    final server = gateway?.server;
    return server is SubsonicClient && server.owns(song) ? server : null;
  }

  String get _addLabel =>
      gateway?.server != null && song.source != MusicSource.local
      ? '加入本机歌单'
      : '加入歌单';

  Future<void> _add(BuildContext context) async {
    final selected = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(_addLabel),
        children: [
          for (final list in library.playlists)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, list.id),
              child: Text('${list.name} · ${list.count} 首'),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, -1),
            child: const Text('新建歌单'),
          ),
        ],
      ),
    );
    if (selected == null || !context.mounted) return;
    var id = selected;
    if (id == -1) {
      final name = await playlistName(context);
      if (name == null) return;
      id = library.createPlaylist(name);
    }
    library.addToPlaylist(id, song);
    if (context.mounted) notice(context, '已加入歌单');
  }

  Future<void> _remove(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('从音乐库移除？'),
        content: Text('将移除「${song.title}」及应用内副本，不会删除原始文件。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (player.tracks.any((item) => item.key == song.key)) await player.stop();
    library.remove(song);
  }

  Future<void> _select(BuildContext context, String value) async {
    try {
      switch (value) {
        case 'next' || 'enqueue':
          final queue = player as QueuePlayer;
          final next = value == 'next';
          final wasEmpty = queue.tracks.isEmpty;
          await queue.enqueue(song, next: next);
          if (context.mounted && !wasEmpty) {
            notice(context, next ? '已设为下一首' : '已添加到队列');
          }
        case 'server-star':
          final server = _server;
          if (server != null) await _toggleStar(context, server, song);
        case 'server-add':
          final server = _server;
          if (server != null) {
            await _chooseServerPlaylist(context, server, song);
          }
        case 'server-remove':
          onRemoveFromServer?.call();
        case 'add':
          await _add(context);
        case 'download':
          await library.downloadTrack(
            song,
            (path) => gateway!.download(song, path),
          );
          if (context.mounted) notice(context, '已缓存「${song.title}」');
        case 'cache-remove':
          if (player.current?.key == song.key) await player.stop();
          await library.removeCache(song);
          if (context.mounted) notice(context, '已删除音频缓存，歌单和歌词仍保留');
        case 'playlist-remove':
          library.removeFromPlaylist(playlistId!, song);
        case 'remove':
          await _remove(context);
      }
    } catch (error) {
      if (context.mounted) {
        notice(context, error is MusicError ? error.message : '操作失败，请稍后重试');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cached = library.cachedPath(song) != null;
    return PopupMenuButton<String>(
      tooltip: '歌曲选项',
      enabled: !library.importing && !library.downloading(song),
      onSelected: (value) => _select(context, value),
      itemBuilder: (_) => [
        if (player is QueuePlayer) ...[
          const PopupMenuItem(value: 'next', child: Text('下一首播放')),
          const PopupMenuItem(value: 'enqueue', child: Text('添加到队列')),
          const PopupMenuDivider(),
        ],
        if (_server case final server?) ...[
          PopupMenuItem(
            value: 'server-star',
            child: Text(server.isStarred(song) ? '取消服务器收藏' : '收藏到服务器'),
          ),
          const PopupMenuItem(value: 'server-add', child: Text('加入服务器歌单')),
          if (onRemoveFromServer != null)
            const PopupMenuItem(
              value: 'server-remove',
              child: Text('从服务器歌单移除'),
            ),
        ],
        PopupMenuItem(value: 'add', child: Text(_addLabel)),
        if (song.source != MusicSource.local &&
            !cached &&
            gateway?.canAccess(song) == true)
          const PopupMenuItem(value: 'download', child: Text('下载缓存')),
        if (cached)
          const PopupMenuItem(value: 'cache-remove', child: Text('删除缓存')),
        if (playlistId != null)
          const PopupMenuItem(value: 'playlist-remove', child: Text('从歌单移除')),
        if (song.source == MusicSource.local)
          const PopupMenuItem(value: 'remove', child: Text('从音乐库移除')),
      ],
    );
  }
}

class Playlists extends StatelessWidget {
  const Playlists(this.library, this.player, {super.key, this.gateway});
  final Library library;
  final Player player;
  final Gateway? gateway;

  Future<void> _rename(BuildContext context, Playlist playlist) async {
    final name = await playlistName(context, initial: playlist.name);
    if (name != null) library.renamePlaylist(playlist.id, name);
  }

  Future<void> _delete(BuildContext context, Playlist playlist) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除歌单？'),
        content: Text('将删除「${playlist.name}」及其歌曲列表，不会删除音乐文件。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true) library.deletePlaylist(playlist.id);
  }

  @override
  Widget build(BuildContext context) {
    final lists = library.playlists;
    return SliverList.builder(
      itemCount: lists.length,
      itemBuilder: (context, index) {
        final list = lists[index];
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(vertical: 4),
          leading: Sleeve('playlist:${list.id}'),
          title: Text(list.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text('${list.count} 首'),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => _PlaylistPage(library, player, list.id, gateway),
            ),
          ),
          trailing: PopupMenuButton<String>(
            tooltip: '歌单选项',
            onSelected: (value) => value == 'rename'
                ? _rename(context, list)
                : _delete(context, list),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'rename', child: Text('重命名')),
              PopupMenuItem(value: 'delete', child: Text('删除歌单')),
            ],
          ),
        );
      },
    );
  }
}

class _PlaylistPage extends StatelessWidget {
  const _PlaylistPage(this.library, this.player, this.id, this.gateway);
  final Library library;
  final Player player;
  final int id;
  final Gateway? gateway;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) {
      final playlist = library.playlists
          .where((list) => list.id == id)
          .firstOrNull;
      final order = library.playlistOrder(id);
      final songs = order.apply(library.playlistTracks(id));
      return Scaffold(
        appBar: AppBar(title: Text(playlist?.name ?? '歌单')),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: CustomScrollView(
                  slivers: [
                    if (songs.isEmpty)
                      const SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(child: Text('在歌曲的更多菜单中加入歌曲。')),
                      )
                    else ...[
                      SliverToBoxAdapter(
                        child: Row(
                          children: [
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton.icon(
                                  onPressed: () => player.start(songs, 0),
                                  icon: const Icon(
                                    Icons.play_circle_fill_rounded,
                                  ),
                                  label: Text('播放全部 · ${songs.length} 首'),
                                ),
                              ),
                            ),
                            PlaylistSortButton(
                              order: order,
                              songs: songs,
                              local: true,
                              onChanged: (mode) =>
                                  library.setPlaylistOrder(id, mode),
                            ),
                          ],
                        ),
                      ),
                      ListenableBuilder(
                        listenable: player,
                        builder: (_, _) => Songs(
                          songs,
                          player,
                          library: library,
                          gateway: gateway,
                          playlistId: id,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class Favorite extends StatelessWidget {
  const Favorite(this.library, this.song, {super.key});
  final Library library;
  final Track song;
  @override
  Widget build(BuildContext context) {
    final liked = library.favorite(song);
    return IconButton(
      tooltip: liked ? '取消喜欢' : '喜欢',
      onPressed: () => library.toggleFavorite(song),
      icon: Icon(
        liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        color: liked ? context.colors.primary : null,
      ),
    );
  }
}
