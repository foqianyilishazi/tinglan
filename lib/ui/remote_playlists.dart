part of 'server_library.dart';

enum _Edit { create, rename, delete }

Future<bool> _confirmRemote(
  BuildContext context,
  String title,
  String message,
  String submit,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.colors.error,
              foregroundColor: context.colors.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(submit),
          ),
        ],
      ),
    ) ??
    false;

class ServerStars extends StatefulWidget {
  const ServerStars({
    super.key,
    required this.gateway,
    required this.library,
    required this.player,
  });
  final Gateway gateway;
  final Library library;
  final Player player;

  @override
  State<ServerStars> createState() => _ServerStarsState();
}

class _ServerStarsState extends State<ServerStars> {
  StarredServer get _client => widget.gateway.server as StarredServer;
  late Future<List<Track>> _songs = _client.starredSongs();

  @override
  void initState() {
    super.initState();
    _client.starsRevision.addListener(_refresh);
  }

  @override
  void dispose() {
    _client.starsRevision.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    setState(() {
      _songs = _client.starredSongs();
    });
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              '服务器收藏',
              style: context.type.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          IconButton(
            tooltip: '刷新收藏',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      Expanded(
        child: _playlistContent<Track>(
          _songs,
          _client.ratingNotice ?? '还没有收藏歌曲，可以在歌曲选项里选择「收藏到服务器」。',
          (songs) => [
            SliverToBoxAdapter(
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('共 ${songs.length} 首'),
                  BatchCacheButton(widget.library, widget.gateway, songs, '收藏'),
                  _PlayAll(onPlay: () => widget.player.start(songs, 0)),
                ],
              ),
            ),
            Songs(
              songs,
              widget.player,
              library: widget.library,
              gateway: widget.gateway,
            ),
          ],
          _refresh,
          'server-favorites',
        ),
      ),
    ],
  );
}
