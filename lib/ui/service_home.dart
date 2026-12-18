import 'package:flutter/material.dart';

import '../core/connections.dart';
import '../core/service.dart';
import '../core/track.dart';
import '../playback/player.dart';
import 'connection_form.dart';
import 'service_picker.dart';
import 'shell.dart';
import 'tracks.dart' show notice;

/// Always start with an explicit choice, including after an upgrade. Merely
/// displaying a remembered service must not send a request to that host.
class ServiceHome extends StatefulWidget {
  const ServiceHome({
    super.key,
    required this.services,
    required this.player,
    required this.onLeave,
  });

  final ClientConnections services;
  final Player player;
  final Future<void> Function() onLeave;

  @override
  State<ServiceHome> createState() => _ServiceHomeState();
}

class _ServiceHomeState extends State<ServiceHome> {
  bool _changing = false;

  Future<void> _pick(ServiceKind kind) async {
    if (_changing) return;
    _changing = true;
    final services = widget.services;
    final navigator = Navigator.of(context);
    try {
      final connection = kind == ServiceKind.local
          ? await services.probe(ServiceProfile.local)
          : await navigator.push<MusicConnection>(
              MaterialPageRoute(
                builder: (_) => ConnectionForm(kind: kind, services: services),
              ),
            );
      if (!mounted) return;
      // The user can also forget a profile and return without connecting.
      setState(() {
        if (connection != null) services.enter(connection);
      });
    } on MusicError catch (e) {
      if (mounted) notice(context, e.message);
    } catch (_) {
      if (mounted) notice(context, '无法打开音乐服务，请检查本机存储空间');
    } finally {
      _changing = false;
    }
  }

  Future<void> _leave() async {
    if (_changing) return;
    _changing = true;
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      await widget.onLeave();
      if (mounted) setState(widget.services.leave);
    } catch (_) {
      if (mounted) notice(context, '未能停止播放，请重试');
    } finally {
      _changing = false;
    }
  }

  void _privacy() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('隐私说明'),
      scrollable: true,
      content: const Text(
        '选择本地音乐不需要联网。测试或连接在线服务时，听澜会向你选择的地址发送请求。播放、封面和下载也可能访问服务返回的媒体地址。\n\n'
        '本机会记住上次使用的服务、地址、接口类型和默认音源，不保存登录凭据。请只连接你信任的服务。\n\n'
        '切换服务会停止播放。已导入、已缓存的歌曲和播放记录仍保留在本机，可在不同服务间共用。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('知道了'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final services = widget.services;
    final current = services.current;
    if (current == null) {
      return ServicePicker(
        onPick: _pick,
        saved: services.library.lastService,
        onPrivacy: _privacy,
      );
    }
    return Shell(
      library: services.library,
      player: widget.player,
      gateway: current.gateway,
      service: current.profile,
      onSwitch: _leave,
    );
  }
}
