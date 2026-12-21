import 'package:flutter/material.dart';

import '../core/downloads.dart';
import '../core/gateway.dart';
import '../core/library.dart';
import '../core/offline_cache.dart';
import '../core/track.dart';
import '../playback/player.dart';
import 'style.dart';
import 'tracks.dart';

class DownloadsPage extends StatelessWidget {
  const DownloadsPage({
    super.key,
    required this.library,
    required this.gateway,
    required this.player,
  });

  final Library library;
  final Gateway gateway;
  final Player player;

  Future<void> _retry(BuildContext context, Track track) async {
    try {
      await OfflineCache.of(library).download(gateway, track);
      if (context.mounted) notice(context, '已缓存「${track.title}」');
    } catch (error) {
      if (context.mounted) {
        notice(context, error is MusicError ? error.message : '下载失败，请稍后重试');
      }
    }
  }

  Future<void> _removeOne(BuildContext context, Track track) async {
    try {
      if (player.current?.key == track.key) await player.stop();
      await library.removeCache(track);
      if (context.mounted) notice(context, '已删除音频缓存，歌单和歌词仍保留');
    } catch (error) {
      if (context.mounted) {
        notice(context, error is MusicError ? error.message : '删除失败，请稍后重试');
      }
    }
  }

  Future<void> _clearAll(BuildContext context) async {
    final cached = library.cachedTracks;
    if (cached.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空音频缓存'),
        content: Text(
          '将删除全部 ${cached.length} 首已缓存歌曲（约 ${formatBytes(library.cacheBytes)}）。歌单和已保存的歌词会保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      final current = player.current;
      if (current != null &&
          current.source != MusicSource.local &&
          library.cachedPath(current) != null) {
        await player.stop();
      }
      final removed = await library.clearCache();
      if (context.mounted) {
        notice(context, '已清理 $removed 首音频缓存，歌单和歌词仍保留');
      }
    } catch (error) {
      if (context.mounted) {
        notice(context, error is MusicError ? error.message : '清理失败，请稍后重试');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cache = OfflineCache.of(library);
    final listenable = Listenable.merge([
      cache,
      library,
      library.downloadProgress,
      player,
    ]);
    return Scaffold(
      appBar: AppBar(
        title: const Text('下载管理'),
        actions: [
          AnimatedBuilder(
            animation: library,
            builder: (context, _) {
              if (library.cachedTracks.isEmpty) return const SizedBox.shrink();
              return TextButton(
                onPressed: () => _clearAll(context),
                child: const Text('清空缓存'),
              );
            },
          ),
        ],
      ),
      body: AnimatedBuilder(
        animation: listenable,
        builder: (context, _) {
          final tasks = library.downloadTasks;
          final cached = library.cachedTracks;
          final bytes = library.cacheBytes;
          final active = library.activeDownloadCount;
          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
            children: [
              _SummaryCard(
                cachedCount: cached.length,
                cacheBytes: bytes,
                activeCount: active,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('缓存预算 ${formatBytes(cache.budget)}'),
                subtitle: Text(
                  bytes >= cache.budget
                      ? '预算已用完，不会自动删除缓存'
                      : '剩余 ${formatBytes(cache.budget - bytes)}',
                ),
                trailing: PopupMenuButton<int>(
                  enabled: !cache.running && active == 0,
                  tooltip: '调整缓存预算',
                  icon: const Icon(Icons.tune_rounded),
                  onSelected: (value) {
                    try {
                      cache.setBudget(value);
                    } catch (e) {
                      notice(context, e is MusicError ? e.message : '预算保存失败');
                    }
                  },
                  itemBuilder: (_) => [
                    for (final mb in [256, 512, 1024, 2048, 5120, 10240, 51200])
                      CheckedPopupMenuItem(
                        value: mb << 20,
                        checked: cache.budget == mb << 20,
                        child: Text(formatBytes(mb << 20)),
                      ),
                  ],
                ),
              ),
              if (cache.status case final String status)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(status),
                  trailing: cache.running
                      ? IconButton(
                          tooltip: '取消批量缓存',
                          onPressed: cache.cancel,
                          icon: const Icon(Icons.stop_circle_outlined),
                        )
                      : null,
                ),
              if (tasks.isEmpty && cached.isEmpty) ...[
                const SizedBox(height: 56),
                Icon(
                  Icons.download_for_offline_outlined,
                  size: 48,
                  color: context.colors.onSurfaceVariant,
                ),
                const SizedBox(height: 16),
                Text(
                  '暂无下载任务和离线缓存',
                  textAlign: TextAlign.center,
                  style: context.type.titleMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  '在曲库或搜索结果的歌曲菜单中选择「下载缓存」，即可离线播放并在这里管理进度与空间。',
                  textAlign: TextAlign.center,
                  style: context.type.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ],
              if (tasks.isNotEmpty) ...[
                const SizedBox(height: 24),
                Text(
                  '下载任务（${tasks.length}）',
                  style: context.type.titleSmall?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                for (final task in tasks)
                  _TaskTile(
                    task: task,
                    canRetry: gateway.canAccess(task.track),
                    onCancel: () {
                      library.cancelDownload(task.track);
                      notice(context, '正在取消下载「${task.track.title}」');
                    },
                    onDismiss: () => library.dismissDownload(task.track),
                    onRetry: () => _retry(context, task.track),
                  ),
              ],
              if (cached.isNotEmpty) ...[
                const SizedBox(height: 24),
                Text(
                  '已缓存歌曲（${cached.length}）',
                  style: context.type.titleSmall?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                for (var i = 0; i < cached.length; i++)
                  _CachedTile(
                    track: cached[i],
                    bytes: library.cachedFileBytes(cached[i]),
                    playing: player.current?.key == cached[i].key,
                    onPlay: () => _playCached(context, cached, i),
                    onDelete: () => _removeOne(context, cached[i]),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }

  Future<void> _playCached(
    BuildContext context,
    List<Track> tracks,
    int index,
  ) async {
    try {
      await player.start(tracks, index);
    } catch (error) {
      if (context.mounted) {
        notice(context, error is MusicError ? error.message : '无法播放，请重试');
      }
    }
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.cachedCount,
    required this.cacheBytes,
    required this.activeCount,
  });

  final int cachedCount;
  final int cacheBytes;
  final int activeCount;

  @override
  Widget build(BuildContext context) {
    final details = [
      '已缓存 $cachedCount 首',
      if (activeCount > 0) '正在下载 $activeCount 首',
      '删除音频缓存不会影响歌单和已保存歌词',
    ].join(' · ');
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: context.colors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.colors.outlineVariant.withAlpha(110)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '离线音频占用',
            style: context.type.labelMedium?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          Text(formatBytes(cacheBytes), style: context.type.headlineSmall),
          const SizedBox(height: 6),
          Text(
            details,
            style: context.type.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _TaskTile extends StatelessWidget {
  const _TaskTile({
    required this.task,
    required this.canRetry,
    required this.onCancel,
    required this.onDismiss,
    required this.onRetry,
  });

  final DownloadTask task;
  final bool canRetry;
  final VoidCallback onCancel;
  final VoidCallback onDismiss;
  final VoidCallback onRetry;

  String _statusText() {
    if (task.failed) return task.error!;
    final progress = task.progress;
    if (progress != null && task.total != null) {
      final percent = (progress * 100).round();
      return '${formatBytes(task.received)} / ${formatBytes(task.total!)} · $percent%';
    }
    if (task.received > 0) return '已接收 ${formatBytes(task.received)}';
    return '准备下载…';
  }

  @override
  Widget build(BuildContext context) {
    final artist = task.track.artist.trim().isEmpty
        ? '未知歌手'
        : task.track.artist.trim();
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      color: context.colors.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: context.colors.outlineVariant.withAlpha(90)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
        child: Row(
          children: [
            Icon(
              task.failed
                  ? Icons.error_outline_rounded
                  : Icons.downloading_rounded,
              color: task.failed
                  ? context.colors.error
                  : context.colors.primary,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    task.track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.titleSmall,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$artist · ${_statusText()}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.bodySmall?.copyWith(
                      color: task.failed
                          ? context.colors.error
                          : context.colors.onSurfaceVariant,
                    ),
                  ),
                  if (!task.failed) ...[
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        value: task.progress,
                        minHeight: 4,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (task.failed) ...[
              if (canRetry)
                IconButton(
                  tooltip: '重试下载',
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              IconButton(
                tooltip: '移除任务',
                onPressed: onDismiss,
                icon: const Icon(Icons.close_rounded),
              ),
            ] else
              IconButton(
                tooltip: '取消下载',
                onPressed: onCancel,
                icon: const Icon(Icons.close_rounded),
              ),
          ],
        ),
      ),
    );
  }
}

class _CachedTile extends StatelessWidget {
  const _CachedTile({
    required this.track,
    required this.bytes,
    required this.playing,
    required this.onPlay,
    required this.onDelete,
  });

  final Track track;
  final int bytes;
  final bool playing;
  final VoidCallback onPlay;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final artist = track.artist.trim().isEmpty ? '未知歌手' : track.artist.trim();
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      leading: Icon(
        playing ? Icons.graphic_eq_rounded : Icons.offline_pin_outlined,
        color: playing
            ? context.colors.primary
            : context.colors.onSurfaceVariant,
      ),
      title: Text(
        track.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: playing
            ? context.type.titleSmall?.copyWith(color: context.colors.primary)
            : context.type.titleSmall,
      ),
      subtitle: Text(
        '$artist · ${formatBytes(bytes)}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: onPlay,
      trailing: IconButton(
        tooltip: '删除缓存',
        onPressed: onDelete,
        icon: const Icon(Icons.delete_outline_rounded),
      ),
    );
  }
}
