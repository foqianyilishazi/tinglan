import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import '../core/releases.dart';
import 'tracks.dart';

class UpdateTile extends StatefulWidget {
  const UpdateTile({super.key});
  @override
  State<UpdateTile> createState() => _UpdateTileState();
}

class _UpdateTileState extends State<UpdateTile> {
  bool busy = false;
  Future<void> _check() async {
    setState(() => busy = true);
    final client = http.Client();
    try {
      final uri = await checkRelease(
        client,
      ).timeout(const Duration(seconds: 12));
      if (!mounted) return;
      if (uri == null) {
        notice(context, '当前版本 $appVersion，暂无更新');
        return;
      }
      final copy = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text('发现新版本 ${uri.pathSegments.last}'),
          content: SelectableText(
            '当前版本 $appVersion。更新前请先备份曲库，并确认安装包签名兼容。\n\n$uri',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('复制发布页链接'),
            ),
          ],
        ),
      );
      if (copy == true) {
        await Clipboard.setData(ClipboardData(text: uri.toString()));
        if (mounted) notice(context, '已复制 GitHub 发布页链接');
      }
    } catch (_) {
      if (mounted) notice(context, '检查更新失败，请检查网络或稍后重试');
    } finally {
      client.close();
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListTile(
    visualDensity: VisualDensity.compact,
    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
    leading: const Icon(Icons.system_update_alt_rounded),
    title: Text(busy ? '正在检查更新…' : '检查更新'),
    trailing: const Text('v$appVersion'),
    onTap: busy ? null : _check,
  );
}
