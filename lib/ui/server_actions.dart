part of 'tracks.dart';

/// Only the matching live account can change a track. Local favourites and
/// playlist entries intentionally remain independent of remote writes.
class ServerFavorite extends StatefulWidget {
  const ServerFavorite(this.song, this.gateway, {super.key});
  final Track song;
  final Gateway gateway;

  @override
  State<ServerFavorite> createState() => _ServerFavoriteState();
}

class _ServerFavoriteState extends State<ServerFavorite> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final server = widget.gateway.server;
    final song = widget.song;
    if (server is! StarredServer ||
        server.closed ||
        !server.starsAvailable ||
        !server.owns(song)) {
      return const SizedBox.shrink();
    }
    return ValueListenableBuilder(
      valueListenable: server.starsRevision,
      builder: (context, _, _) {
        final starred = server.isStarred(song);
        return IconButton(
          tooltip: starred ? '取消服务器收藏' : '收藏到服务器',
          onPressed: _busy
              ? null
              : () async {
                  setState(() => _busy = true);
                  await _toggleStar(context, server, song);
                  if (mounted) setState(() => _busy = false);
                },
          icon: Icon(
            starred ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            color: starred ? context.colors.primary : null,
          ),
        );
      },
    );
  }
}

Future<void> _toggleStar(
  BuildContext context,
  StarredServer server,
  Track song,
) async {
  final next = !server.isStarred(song);
  try {
    if (server.ratingNotice case final message?) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(next ? '收藏并修改评分？' : '取消收藏并清除评分？'),
          content: Text('「${song.title}」\n$message'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(next ? '修改评分并收藏' : '清除评分'),
            ),
          ],
        ),
      );
      if (confirmed != true ||
          !context.mounted ||
          server.closed ||
          !server.starsAvailable ||
          !server.owns(song) ||
          server.isStarred(song) == next) {
        return;
      }
    }
    await server.setStarred(song, next);
    if (context.mounted) notice(context, next ? '已收藏到服务器' : '已取消服务器收藏');
  } catch (e) {
    if (context.mounted) {
      notice(context, e is MusicError ? e.message : '更新服务器收藏失败');
    }
  }
}

Future<void> _chooseServerPlaylist(
  BuildContext context,
  WritablePlaylistServer server,
  Track song,
) async {
  bool allowed() => server.canAddToPlaylists && server.owns(song);
  if (!allowed()) return;
  late final lists = server.canEditPlaylists
      ? server.playlists()
      : Future.value(const <ServerPlaylist>[]);
  final choice = await showDialog<({ServerPlaylist? list})>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('加入服务器歌单'),
      content: SizedBox(
        width: 380,
        height: MediaQuery.sizeOf(context).height * .36,
        child: FutureBuilder(
          future: lists,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              final error = snapshot.error;
              return SingleChildScrollView(
                child: Text(error is MusicError ? error.message : '无法读取服务器歌单'),
              );
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final editable = snapshot.requireData
                .where(server.canEdit)
                .toList();
            final createRows = allowed() && server.canCreatePlaylist ? 1 : 0;
            if (editable.isEmpty && createRows == 0) {
              return const Center(child: Text('当前账号没有可写的服务器歌单。'));
            }
            return ListView.builder(
              itemCount: editable.length + createRows,
              itemBuilder: (context, i) {
                if (i < createRows) {
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.add_rounded),
                    title: const Text('新建服务器歌单'),
                    onTap: () => Navigator.pop(context, (list: null)),
                  );
                }
                final item = editable[i - createRows];
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(item.name),
                  subtitle: item.songCount == null
                      ? null
                      : Text('${item.songCount} 首'),
                  onTap: () => Navigator.pop(context, (list: item)),
                );
              },
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ],
    ),
  );
  if (choice == null || !context.mounted || !allowed()) return;
  final list = choice.list;
  if (list != null) {
    if (!server.canEdit(list)) throw notWritableServerPlaylist;
    await server.addToPlaylist(list, song);
  } else {
    if (!server.canCreatePlaylist) throw notWritableServerPlaylist;
    final name = await playlistName(context, remote: true);
    if (name == null || !context.mounted) return;
    if (!allowed() || !server.canCreatePlaylist) {
      throw notWritableServerPlaylist;
    }
    await server.createPlaylist(name, song: song);
  }
  if (context.mounted) notice(context, '已加入服务器歌单');
}
