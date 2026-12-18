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
      appBar: AppBar(title: const Text('已存服务器')),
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
                    subtitle: Text('$details\n${profile.address}'),
                    trailing: PopupMenuButton<String>(
                      tooltip: '管理服务器',
                      enabled: !_busy,
                      onSelected: (value) => value == 'rename'
                          ? _rename(profile)
                          : _forget(profile),
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'rename', child: Text('重命名')),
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
