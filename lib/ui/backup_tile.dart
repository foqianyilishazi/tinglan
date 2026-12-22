import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../core/downloads.dart';
import '../core/library.dart';
import '../core/track.dart';
import 'tracks.dart';

class BackupTile extends StatefulWidget {
  const BackupTile(this.library, {super.key});
  final Library library;
  @override
  State<BackupTile> createState() => _BackupTileState();
}

class _BackupTileState extends State<BackupTile> {
  bool busy = false;
  Future<bool> _export() async {
    final temp = await (await getTemporaryDirectory()).createTemp('backup-');
    try {
      final name = 'Tinglan-${DateTime.now().millisecondsSinceEpoch}.tinglan';
      final file = File(p.join(temp.path, name));
      await widget.library.exportBackup(file);
      if (Platform.isIOS || Platform.isAndroid) {
        return await const MethodChannel(
              'app.openm/backup',
            ).invokeMethod<bool>('save', file.path) ??
            false;
      }
      final path = await FilePicker.platform.saveFile(fileName: name);
      if (path == null) return false;
      await File(path).create(exclusive: true);
      await file.copy(path);
      return true;
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<void> _choose() async {
    final restore = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('本地曲库备份'),
        content: const Text(
          '备份包括本地音频、收藏、歌单中的本地歌曲、歌词、播放记录和常用偏好。在线歌曲、缓存、服务配置和凭据不会导出。\n\n文件未加密，请保存到应用外的安全位置。导出后，选回文件即可校验，不会改动曲库。\n\n仅可恢复到空曲库。请只使用自己的备份。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('校验与恢复'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('导出备份'),
          ),
        ],
      ),
    );
    if (!mounted || restore == null) return;
    setState(() => busy = true);
    try {
      if (restore) {
        final path = (await FilePicker.platform.pickFiles(
          withData: false,
        ))?.files.single.path;
        if (path == null || !mounted) return;
        final file = File(path);
        final report = await widget.library.verifyBackup(file);
        if (!mounted) return;
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (_) => BackupReviewDialog(report),
        );
        if (confirmed != true || !mounted) return;
        final n = await widget.library.restoreBackup(
          file,
          expectedDigest: report.manifestDigest,
        );
        if (mounted) notice(context, '已恢复 $n 首本地歌曲，重启后应用偏好设置');
      } else if (await _export() && mounted) {
        notice(context, '备份已保存，请用“校验与恢复”检查导出的文件');
      }
    } on MusicError catch (e) {
      if (mounted) notice(context, e.message);
    } on FormatException {
      if (mounted) notice(context, '校验失败：文件已损坏或格式不兼容，请保留原曲库并重新导出');
    } catch (_) {
      if (mounted) notice(context, '操作失败，请检查备份完整性、文件权限和可用空间，或换用新文件名');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
    visualDensity: VisualDensity.compact,
    leading: const Icon(Icons.inventory_2_outlined),
    title: Text(busy ? '正在处理曲库，请稍候' : '备份与恢复'),
    trailing: busy
        ? const SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(),
          )
        : const Icon(Icons.chevron_right_rounded),
    onTap: busy ? null : _choose,
  );
}

class BackupReviewDialog extends StatelessWidget {
  const BackupReviewDialog(this.report, {super.key});
  final BackupReport report;

  @override
  Widget build(BuildContext context) {
    final missing = report.missingSongs;
    return AlertDialog(
      scrollable: true,
      title: Text(missing > 0 ? '备份未包含全部歌曲' : '备份文件校验通过'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('${report.songs} 首本地歌曲 · ${formatBytes(report.audioBytes)}'),
          Text('${report.favorites} 首收藏 · ${report.playlists} 个歌单'),
          const SizedBox(height: 16),
          if (missing > 0)
            Text(
              '当前曲库还有 $missing 首本地歌曲不在这份备份中。请重新导出，暂勿卸载。',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            )
          else if (report.canRestore)
            const Text('尚未写入曲库。确认恢复会导入本地数据并替换对应偏好，重启后生效。')
          else
            const Text('已核对清单和音频，未修改曲库。校验不比较歌单或收藏的最新变化。卸载前请在另一台设备试恢复。'),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(report.canRestore ? '取消' : '关闭'),
        ),
        if (report.canRestore)
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认恢复'),
          ),
      ],
    );
  }
}
