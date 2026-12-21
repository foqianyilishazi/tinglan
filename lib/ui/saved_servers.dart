import 'package:flutter/material.dart';

import '../core/connections.dart';
import '../core/service.dart';
import '../core/track.dart';
import 'service_picker.dart';
import 'style.dart';

/// Choosing a saved server opens its form, never a network connection.
class SavedServers extends StatefulWidget {
  const SavedServers({super.key, required this.services});

  final ClientConnections services;

  @override
  State<SavedServers> createState() => _SavedServersState();
}

class _SavedServersState extends State<SavedServers> {
  bool _busy = false;

  Future<void> _compare(ServiceProfile profile) async {
    final others = widget.services.library
        .profilesFor(profile.kind)
        .where((p) => p.key != profile.key);
    final other = await showDialog<ServiceProfile>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('比对内外网地址'),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              '${profile.kind.label} · ${profile.address}\n\n'
              '${others.isEmpty ? '无法确认：请先保存同类服务的另一个地址。' : '选择另一个地址开始比对。仅使用两个地址各自保存的登录，不会切换服务或影响播放。'}',
            ),
          ),
          for (final p in others)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, p),
              child: Text(p.address),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (!mounted || other == null) return;
    setState(() => _busy = true);
    bool Function()? enable;
    final result = await widget.services.compareSaved(
      profile,
      other,
      onVerified: (action) => enable = action,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    final message = switch (result) {
      AddressCheck.verified => '核验通过：两个地址的服务实例和已存账号一致。',
      AddressCheck.differentInstance => '服务实例不同。',
      AddressCheck.differentAccount => '服务实例相同，但已存账号不同。',
      AddressCheck.unknown => switch (profile.kind) {
        ServiceKind.plex => '无法确认：Plex 的机器标识不能证明登录账号一致。',
        ServiceKind.emby ||
        ServiceKind.jellyfin => '无法确认：请检查两个地址各自的已存登录、网络和服务器返回的身份信息。',
        _ => '无法确认：${profile.kind.label} 暂无可靠的实例与账号标识。',
      },
    };
    if (ModalRoute.of(context)?.isCurrent != true) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('地址比对结果'),
        content: Text(
          '$message\n\n${profile.address}\n${other.address}${enable == null ? '' : '\n\n启用后，启动时若上次地址无法连接或超时，会尝试另一地址并重新核验身份。仅保留一组备用地址，不合并播放记录。'}',
        ),
        actions: [
          if (enable != null)
            TextButton(
              onPressed: () {
                Navigator.pop(context);
                try {
                  if (!enable!()) throw StateError('expired');
                  setState(() {});
                } catch (_) {
                  ScaffoldMessenger.of(this.context).showSnackBar(
                    const SnackBar(content: Text('未能启用备用地址，请重新比对')),
                  );
                }
              },
              child: const Text('启用启动备用地址'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _rename(ServiceProfile profile) async {
    var draft = profile.name;
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('重命名服务器'),
        content: TextFormField(
          autofocus: true,
          maxLength: 32,
          initialValue: draft,
          decoration: InputDecoration(
            labelText: '本机显示名称',
            hintText: Uri.parse(profile.address).authority,
            helperText: '留空恢复默认名称，请勿填入账号或密码。',
            helperMaxLines: 4,
          ),
          onChanged: (value) => draft = value,
          onFieldSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, draft),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (!mounted || name == null) return;
    setState(() => widget.services.library.renameProfile(profile, name));
  }

  Future<void> _forget(ServiceProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('忘记服务器？'),
        content: Text('将从本机移除该地址及已存登录，不会删除服务器上的音乐。\n\n${profile.address}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('忘记'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _busy = true);
    try {
      await widget.services.forget(profile);
      if (mounted && widget.services.library.savedProfiles.isEmpty) {
        Navigator.pop(context);
      }
    } on MusicError catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = widget.services.library.savedProfiles;
    return Scaffold(
      appBar: AppBar(
        title: const Text('已存服务器'),
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator(),
              )
            : null,
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: saved.length,
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final profile = saved[index];
                final details = [
                  profile.kind.label,
                  if (profile.compatible) 'OpenM JSON',
                  if (profile.rememberLogin) '已记住登录',
                ].join(' · ');
                return Material(
                  color: context.colors.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(20),
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    contentPadding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
                    leading: ServiceIcon(profile.kind, size: 32),
                    title: Text(
                      profile.displayName,
                      style: context.type.titleMedium,
                    ),
                    subtitle: Text(
                      '$details\n${profile.address}${widget.services.alternate(profile) == null ? '' : '\n启动备用地址已启用'}',
                    ),
                    trailing: PopupMenuButton<String>(
                      tooltip: '管理服务器',
                      enabled: !_busy,
                      onSelected: (value) => switch (value) {
                        'rename' => _rename(profile),
                        'compare' => _compare(profile),
                        'disable' => setState(
                          () => widget.services.disablePair(profile),
                        ),
                        'forget' => _forget(profile),
                        _ => null,
                      },
                      itemBuilder: (_) => [
                        if (widget.services.alternate(profile) != null)
                          const PopupMenuItem(
                            value: 'disable',
                            child: Text('关闭启动备用地址'),
                          ),
                        PopupMenuItem(value: 'rename', child: Text('重命名')),
                        PopupMenuItem(value: 'compare', child: Text('比对内外网地址')),
                        PopupMenuItem(value: 'forget', child: Text('忘记服务器')),
                      ],
                    ),
                    onTap: _busy ? null : () => Navigator.pop(context, profile),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
