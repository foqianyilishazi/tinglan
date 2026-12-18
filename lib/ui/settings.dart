import 'package:flutter/material.dart';

import '../core/gateway.dart';
import '../core/library.dart';
import '../core/service.dart';
import 'desktop_controls.dart';
import 'style.dart';
import 'tracks.dart';

Future<void> editGateway(BuildContext context, Library library) async {
  final form = GlobalKey<FormState>();
  var address = library.gateway;
  final result = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('授权网关'),
      scrollable: true,
      content: Form(
        key: form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('请使用可信的 HTTPS 服务。地址保存在本机，请勿填写密码或密钥。留空可关闭在线音源。'),
            const SizedBox(height: 20),
            TextFormField(
              initialValue: address,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: '网关地址',
                hintText: 'https://music.example/api',
                border: OutlineInputBorder(),
                errorMaxLines: 3,
              ),
              onChanged: (value) => address = value.trim(),
              validator: (value) =>
                  address.isNotEmpty && gatewayUri(address) == null
                  ? '请使用不含用户信息、参数和片段的 HTTPS 地址'
                  : null,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            if (form.currentState!.validate()) Navigator.pop(context, address);
          },
          child: const Text('保存'),
        ),
      ],
    ),
  );
  if (result == null || !context.mounted) return;
  try {
    library.gateway = result;
    notice(context, result.isEmpty ? '已关闭在线音源' : '网关地址已保存');
  } catch (_) {
    notice(context, '保存失败，请检查存储空间');
  }
}

class SettingsPage extends StatelessWidget {
  const SettingsPage(this.library, {super.key, this.service, this.onSwitch});
  final Library library;
  final ServiceProfile? service;
  final VoidCallback? onSwitch;

  String _serviceName(ServiceProfile profile) =>
      profile.kind == ServiceKind.local
      ? profile.kind.label
      : '${profile.kind.label} · ${Uri.parse(profile.address).host}';

  void _shortcuts(BuildContext context) {
    final key = Theme.of(context).platform == TargetPlatform.macOS
        ? '⌘'
        : 'Ctrl';
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('播放快捷键'),
        scrollable: true,
        content: Text(
          '空格　播放或暂停\n'
          '$key + ← / →　上一首或下一首\n'
          '$key + ↑ / ↓　音量加减 5%\n'
          '$key + Shift + M　静音或恢复\n\n'
          '在主界面和播放页使用，只调节听澜的音量。',
          style: context.type.bodyMedium?.copyWith(height: 1.7),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Widget _startupChoice(BuildContext context) {
    final enabled = library.resumeLastService;
    return SwitchListTile.adaptive(
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      secondary: const Icon(Icons.history_rounded),
      title: const Text('启动时打开上次服务'),
      subtitle: Text(switch ((enabled, service?.kind)) {
        (false, _) => '每次启动时手动选择音乐来源。',
        (true, ServiceKind.local) => '直接打开本地音乐，不会自动播放。',
        _ => '公开或已记住登录的服务会尝试自动连接，需要验证时打开登录页。不会自动播放。',
      }),
      value: enabled,
      onChanged: (value) {
        try {
          library.resumeLastService = value;
        } catch (_) {
          notice(context, '启动偏好保存失败，请检查存储空间');
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: EdgeInsets.zero,
    children: [
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        leading: const Icon(Icons.album_outlined),
        title: const Text('本机音乐'),
        subtitle: Text(
          '${library.tracks.length} 首歌曲 · ${library.tracks.where(library.favorite).length} 首喜欢',
        ),
      ),
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        leading: const Icon(Icons.download_done_rounded),
        title: const Text('下载缓存'),
        subtitle: Text(
          '${(library.cacheBytes / (1024 * 1024)).toStringAsFixed(1)} MB · 在音乐库「已缓存」中管理',
        ),
      ),
      const Divider(),
      if (service case final profile?) ...[
        ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 4,
          ),
          leading: const Icon(Icons.swap_horiz_rounded),
          trailing: const Icon(Icons.chevron_right_rounded),
          title: const Text('切换音乐服务'),
          subtitle: Text(
            _serviceName(profile),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: onSwitch,
        ),
        _startupChoice(context),
      ] else
        ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 4,
          ),
          leading: const Icon(Icons.dns_outlined),
          trailing: const Icon(Icons.chevron_right_rounded),
          title: const Text('授权网关'),
          subtitle: Text(
            gatewayUri(library.gateway)?.host ?? '未设置 · 仅使用本地音乐',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => editGateway(context, library),
        ),
      Padding(
        padding: const EdgeInsets.only(bottom: 24),
        child: Text(
          service?.kind == ServiceKind.local
              ? '当前仅使用本机音乐和已缓存的歌曲。'
              : '在线搜索和播放时，音乐服务会收到关键词或曲目编号。听澜不上传本地曲库。',
          style: context.type.bodySmall?.copyWith(
            height: 1.6,
            color: context.colors.onSurfaceVariant,
          ),
        ),
      ),
      const Divider(),
      if (isDesktopPlayer(context))
        ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 4,
          ),
          leading: const Icon(Icons.keyboard_outlined),
          title: const Text('播放快捷键'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => _shortcuts(context),
        ),
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        leading: const BrandMark(size: 32),
        trailing: const Icon(Icons.chevron_right_rounded),
        title: const Text('关于 听澜'),
        onTap: () => showAboutDialog(
          context: context,
          applicationName: '听澜',
          applicationVersion: '0.1.6',
          applicationIcon: const BrandMark(size: 48),
        ),
      ),
    ],
  );
}
