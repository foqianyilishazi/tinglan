import 'package:flutter/material.dart';

import '../core/connections.dart';
import '../core/service.dart';
import '../core/track.dart';
import 'service_picker.dart';
import 'style.dart';

/// Quick-switch picker that never disconnects or pauses the active service.
Future<ServiceProfile?> showQuickSwitchSheet(
  BuildContext context, {
  required ServiceProfile current,
  required List<ServiceProfile> saved,
}) {
  final targets = <ServiceProfile>[
    for (final profile in saved)
      if (profile.key != current.key) profile,
    if (current.kind != ServiceKind.local) ServiceProfile.local,
  ];
  if (targets.isEmpty) return Future.value();
  return showModalBottomSheet<ServiceProfile>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 640),
    builder: (context) => _QuickSwitchSheet(current: current, targets: targets),
  );
}

class _QuickSwitchSheet extends StatelessWidget {
  const _QuickSwitchSheet({required this.current, required this.targets});

  final ServiceProfile current;
  final List<ServiceProfile> targets;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.72,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('快速切换服务', style: context.type.titleLarge),
                  const SizedBox(height: 4),
                  Text(
                    '当前：${current.title} · 验证成功前保持播放',
                    style: context.type.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                itemCount: targets.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  final profile = targets[index];
                  final local = profile.kind == ServiceKind.local;
                  final title = local ? profile.title : profile.displayName;
                  final subtitle = local
                      ? '无需联网 · 本机导入与已缓存歌曲'
                      : [
                          [
                            profile.kind.label,
                            if (profile.compatible) 'OpenM JSON',
                            if (profile.rememberLogin) '已记住登录',
                          ].join(' · '),
                          profile.address,
                        ].join('\n');
                  return Material(
                    color: colors.surfaceContainerLowest,
                    borderRadius: BorderRadius.circular(18),
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      contentPadding: const EdgeInsets.fromLTRB(14, 8, 12, 8),
                      leading: ServiceIcon(profile.kind, size: 30),
                      title: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.type.titleMedium,
                      ),
                      subtitle: Text(
                        subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Icon(
                        Icons.chevron_right_rounded,
                        color: colors.onSurfaceVariant,
                      ),
                      onTap: () => Navigator.pop(context, profile),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

sealed class QuickProbeOutcome {
  const QuickProbeOutcome();
}

final class QuickProbeConnected extends QuickProbeOutcome {
  const QuickProbeConnected(this.connection);
  final MusicConnection connection;
}

final class QuickProbeFallback extends QuickProbeOutcome {
  const QuickProbeFallback(this.hint, {required this.fillLogin});
  final String hint;
  final bool fillLogin;
}

/// Validates a target server in the background while keeping the current
/// service and playback untouched. Returning `null` means the user cancelled.
Future<QuickProbeOutcome?> probeQuickSwitch(
  BuildContext context, {
  required ClientConnections services,
  required ServiceProfile target,
}) => showDialog<QuickProbeOutcome>(
  context: context,
  barrierDismissible: true,
  builder: (_) => _QuickConnectDialog(services: services, target: target),
);

class _QuickConnectDialog extends StatefulWidget {
  const _QuickConnectDialog({required this.services, required this.target});

  final ClientConnections services;
  final ServiceProfile target;

  @override
  State<_QuickConnectDialog> createState() => _QuickConnectDialogState();
}

class _QuickConnectDialogState extends State<_QuickConnectDialog> {
  bool _cancelled = false;
  VoidCallback? _cancelProbe;

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _cancelled = true;
    _cancelProbe?.call();
    super.dispose();
  }

  void _cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _cancelProbe?.call();
    _cancelProbe = null;
    if (mounted) Navigator.pop(context);
  }

  Future<void> _run() async {
    final services = widget.services;
    final target = widget.target;
    const limit = Duration(seconds: 12);
    var message = '无法读取已存登录，请解锁设备后重试或手动填写。';
    var fillLogin = true;
    try {
      var login = (username: '', secret: '');
      final useSaved = target.rememberLogin && services.logins.available;
      if (useSaved) {
        login = await services.logins.read(target).timeout(limit);
        if (!mounted || _cancelled) return;
        if (login.username.isEmpty && login.secret.isEmpty) {
          fillLogin = false;
          throw const MusicError('未找到有效登录，请手动填写。');
        }
      }
      message = '暂时无法连接该服务，请检查网络或登录信息。';
      final result = await services
          .probe(
            target,
            username: login.username,
            secret: login.secret,
            onStart: (cancel) => _cancelProbe = cancel,
          )
          .timeout(limit);
      if (!mounted || _cancelled) {
        result.gateway.close();
        return;
      }
      _cancelProbe = null;
      final connection = (
        profile: target,
        gateway: result.gateway,
        startup: useSaved ? StartupAccess.saved : result.startup,
      );
      Navigator.pop<QuickProbeOutcome>(
        context,
        QuickProbeConnected(connection),
      );
      return;
    } on MusicError catch (e) {
      message = e.message;
    } catch (_) {
      // Never surface raw platform errors or signed URLs.
    }
    if (!mounted || _cancelled) return;
    _cancelProbe?.call();
    _cancelProbe = null;
    Navigator.pop<QuickProbeOutcome>(
      context,
      QuickProbeFallback(message, fillLogin: fillLogin),
    );
  }

  @override
  Widget build(BuildContext context) {
    final target = widget.target;
    final name = target.kind == ServiceKind.local
        ? target.title
        : target.displayName;
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _cancelled = true;
          _cancelProbe?.call();
          _cancelProbe = null;
        }
      },
      child: AlertDialog(
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            ServiceIcon(target.kind, size: 36),
            const SizedBox(height: 16),
            Text(
              '正在验证 $name',
              textAlign: TextAlign.center,
              style: context.type.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              '验证成功前保持当前播放',
              textAlign: TextAlign.center,
              style: context.type.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 18),
            const LinearProgressIndicator(),
          ],
        ),
        actions: [TextButton(onPressed: _cancel, child: const Text('取消'))],
      ),
    );
  }
}
