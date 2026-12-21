part of 'server_library.dart';

/// The live list and its current playback queue never depend on a sync job.
/// Opening this page only reads this account's local metadata.
class ServerIndexView extends StatefulWidget {
  const ServerIndexView({
    super.key,
    required this.profile,
    required this.gateway,
    required this.library,
    required this.player,
    required this.onBack,
  });
  final String profile;
  final Gateway gateway;
  final Library library;
  final Player player;
  final VoidCallback onBack;

  @override
  State<ServerIndexView> createState() => _ServerIndexViewState();
}

class _ServerIndexViewState extends State<ServerIndexView> {
  MusicServer get _client => widget.gateway.server!;
  ServerIndex get _index => widget.library.serverIndex;
  final _filter = TextEditingController();
  IndexStatus? _status;
  SongPages? _pages;
  bool _busy = false;
  bool _cancelled = false;
  int _count = 0;
  String? _message;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _cancelled = true;
    _filter.dispose();
    super.dispose();
  }

  void _reload() {
    _status = _index.status(widget.profile, _client);
    _pages = _status == null
        ? null
        : _index.browse(widget.profile, _client, query: _filter.text);
  }

  Future<void> _sync() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _cancelled = false;
      _count = 0;
      _message = null;
    });
    try {
      final changes = await _index.sync(
        widget.profile,
        _client,
        cancelled: () => _cancelled || !mounted,
        progress: (count) {
          if (mounted) setState(() => _count = count);
        },
      );
      if (!mounted) return;
      if (changes == null) {
        _message = '同步已取消，未改动原索引';
      } else {
        _reload();
        _message = '新增或更新 ${changes.written} 首，移除 ${changes.removed} 首';
      }
    } catch (e) {
      _message = e is MusicError ? e.message : '同步失败，已保留上次的索引';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    final yes = await _confirmRemote(
      context,
      '清除本机索引？',
      '仅清除这个账号在本机的曲库索引，不会删除服务器歌曲、歌单或已下载的音频。',
      '清除',
    );
    if (!mounted || !yes || _busy) return;
    try {
      _index.clear(widget.profile, client: _client);
      _filter.clear();
      setState(() {
        _message = null;
        _reload();
      });
    } catch (_) {
      if (mounted) notice(context, '无法清除索引，请稍后重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final pages = _pages;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) widget.onBack();
      },
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    IconButton(
                      tooltip: '返回在线曲库',
                      onPressed: widget.onBack,
                      icon: const Icon(Icons.arrow_back_rounded),
                    ),
                    Expanded(
                      child: Text(
                        '曲库索引',
                        style: context.type.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (status != null)
                      IconButton(
                        tooltip: '清除本机索引',
                        onPressed: _busy ? null : _clear,
                        icon: const Icon(Icons.delete_outline_rounded),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  status != null
                      ? '本机索引 · ${status.count} 首 · ${status.synced.toString().substring(0, 16)}'
                      : _client is IndexableServer
                      ? '逐层只读扫描所选音乐目录及子目录，可随时取消。仅在本机保存曲目信息，不下载音频，不修改服务器文件。'
                      : '同步后可按歌名、艺术家或专辑快速筛选。将分页读取当前账号的全部歌曲信息，只缓存索引，不下载音频。',
                  style: context.type.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                if (_busy) ...[
                  const LinearProgressIndicator(),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('已读取 $_count 首'),
                      TextButton(
                        onPressed: _cancelled
                            ? null
                            : () => setState(() => _cancelled = true),
                        child: Text(_cancelled ? '正在取消' : '取消同步'),
                      ),
                    ],
                  ),
                ] else
                  FilledButton.tonalIcon(
                    onPressed: _sync,
                    icon: const Icon(Icons.sync_rounded),
                    label: Text(status == null ? '开始同步' : '更新索引'),
                  ),
                if (_message != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(_message!),
                  ),
                if (status != null && status.count > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: TextField(
                      controller: _filter,
                      decoration: const InputDecoration(
                        hintText: '筛选本机索引',
                        prefixIcon: Icon(Icons.search_rounded),
                      ),
                      onChanged: (_) => setState(_reload),
                    ),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
          if (pages != null && status!.count > 0)
            ServerSongs(
              key: ObjectKey(pages),
              pages: pages,
              gateway: widget.gateway,
              library: widget.library,
              player: widget.player,
              indexed: true,
            ),
        ],
      ),
    );
  }
}
