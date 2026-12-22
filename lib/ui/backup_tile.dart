import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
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
          '包含本地音频、收藏、歌单中的本地歌曲、歌词、播放记录和常用偏好。不含在线歌曲、缓存、服务配置和凭据。\n\n备份未加密，请保存到应用外的安全位置。卸载前请先在另一台设备验证恢复。\n\n仅可恢复到没有本地歌曲和歌单的曲库，会覆盖对应偏好。请仅选择自己的备份。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('选择备份并恢复'),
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
        final n = await widget.library.restoreBackup(File(path));
        if (mounted) notice(context, '已恢复 $n 首本地歌曲，重启后应用偏好设置');
      } else if (await _export() && mounted) {
        notice(context, '备份已保存，请在卸载前验证');
      }
    } on MusicError catch (e) {
      if (mounted) notice(context, e.message);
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
