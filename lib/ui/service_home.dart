import 'dart:async';

import 'package:flutter/material.dart';

import '../core/connections.dart';
import '../core/desktop_panels.dart';
import '../core/service.dart';
import '../core/track.dart';
import '../playback/player.dart';
import 'connection_form.dart';
import 'quick_switch.dart';
import 'saved_servers.dart';
import 'service_picker.dart';
import 'shell.dart';
import 'style.dart';
import 'tracks.dart' show notice;

/// Resume at most once per cold start. Returning to the picker is an explicit
/// disconnect, not another opportunity to connect.
class ServiceHome extends StatefulWidget {
  const ServiceHome({
    super.key,
    required this.services,
    required this.player,
    required this.onLeave,
    this.desktopPanels,
  });

  final ClientConnections services;
  final Player player;
  final Future<void> Function() onLeave;
  final DesktopPanels? desktopPanels;

  @override
  State<ServiceHome> createState() => _ServiceHomeState();
}

class _ServiceHomeState extends State<ServiceHome> {
  final _visible = Completer<void>();
  bool _awaitingForm = false;
  bool _changing = false;
  StartupTarget? _opening;
  VoidCallback? _cancelProbe;

  @override
  void initState() {
    super.initState();
    final services = widget.services;
    if (services.current != null) return;
    final target = _opening = services.library.startupTarget;
    if (target != null) unawaited(_resume(target));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_visible.isCompleted && Visibility.of(context)) _visible.complete();
  }

  @override
  void dispose() {
    _cancelProbe?.call();
    super.dispose();
  }

  void _chooseAnother() {
    if (_opening == null) return;
    _cancelProbe?.call();
    _cancelProbe = null;
    setState(() => _opening = null);
    _clearStartup();
  }

  void _clearStartup() {
    try {
      widget.services.library.clearStartupTarget();
    } catch (_) {
      notice(context, '未能保存启动偏好，请检查本机存储空间');
    }
  }

  Future<void> _resume(StartupTarget target) async {
    final services = widget.services;
    final profile = target.profile;
    final access = target.access;
    if (access == StartupAccess.prompt || access == StartupAccess.otp) {
      return _startupFallback(
        profile,
        access == StartupAccess.otp
            ? '请填写本次动态验证码，然后连接。'
            : '上次登录未保存。填写登录信息后即可连接。',
      );
    }

    // The system credential prompt and the network are both cancellable from
    // the UI. Never use a late result to replace a manually selected service.
    bool cancelled() => _opening == null || services.current != null;
    const limit = Duration(seconds: 12);
    var message = '无法读取已存登录，请解锁设备后重试或手动填写。';
    try {
      var login = (username: '', secret: '');
      if (access == StartupAccess.saved) {
        if (!services.logins.available) throw const MusicError('请重新填写登录信息。');
        login = await services.logins.read(profile).timeout(limit);
        if (!mounted || cancelled()) return;
        if (login.username.isEmpty && login.secret.isEmpty) {
          throw const MusicError('未找到有效登录，请手动填写。');
        }
      }
      message = '暂时无法连接上次的服务，请检查网络或登录信息。';
      final result = await services.probeStartup(
        profile,
        login,
        cancelled: () => !mounted || cancelled(),
        onStart: (cancel) => _cancelProbe = cancel,
        limit: limit,
      );
      if (!mounted || cancelled()) {
        result.gateway.close();
        return;
      }
      _cancelProbe = null;
      services.enter((
        profile: result.profile,
        gateway: result.gateway,
        startup: access,
      ));
      widget.desktopPanels?.onGatewayChanged();
      setState(() => _opening = null);
      return;
    } on MusicError catch (e) {
      message = e.message;
    } catch (_) {
      // Do not surface platform errors or signed request URLs.
    }
    if (!mounted || cancelled()) return;
    _cancelProbe?.call();
    _cancelProbe = null;
    return _startupFallback(profile, message);
  }

  Future<void> _startupFallback(ServiceProfile profile, String message) async {
    // Navigator and ScaffoldMessenger live above the launch surface. Even an
    // immediate failure must wait for the first visible frame before using them.
    _awaitingForm = true;
    await _visible.future;
    if (!mounted || _opening == null || widget.services.current != null) return;
    if (profile.kind == ServiceKind.local) {
      _chooseAnother();
      notice(context, '暂时无法打开本地音乐，请检查本机存储空间');
      return;
    }
    await _pick(profile.kind, profile, message);
  }

  Future<void> _saved() async {
    if (_changing) return;
    final selected = await Navigator.push<ServiceProfile>(
      context,
      MaterialPageRoute(
        builder: (_) => SavedServers(services: widget.services),
      ),
    );
    if (!mounted) return;
    setState(() {});
    if (selected != null) await _pick(selected.kind, selected);
  }

  Future<void> _pick(
    ServiceKind kind, [
    ServiceProfile? selected,
    String? startupHint,
  ]) async {
    if (_changing) return;
    _changing = true;
    final services = widget.services;
    final navigator = Navigator.of(context);
    final opening = _opening;
    Widget form(BuildContext context) => ConnectionForm(
      kind: kind,
      services: services,
      selected: selected,
      fillLogin: opening == null || opening.access == StartupAccess.otp,
      startupHint: startupHint,
    );
    try {
      final connection = kind == ServiceKind.local
          ? await services.probe(ServiceProfile.local)
          : await navigator.push<MusicConnection>(
              opening == null
                  ? MaterialPageRoute(builder: form)
                  : PageRouteBuilder(
                      transitionDuration: Duration.zero,
                      reverseTransitionDuration: Duration.zero,
                      pageBuilder: (context, _, _) => form(context),
                    ),
            );
      if (!mounted) {
        connection?.gateway.close();
        return;
      }
      // The user can also forget a profile and return without connecting.
      if (connection != null) {
        services.enter(connection);
        widget.desktopPanels?.onGatewayChanged();
      } else if (opening != null) {
        _clearStartup();
      }
    } on MusicError catch (e) {
      if (mounted) notice(context, e.message);
    } catch (_) {
      if (mounted) notice(context, '无法打开音乐服务，请检查本机存储空间');
    } finally {
      _changing = false;
      if (mounted) setState(() => _opening = null);
    }
  }

  Future<void> _leave() async {
    if (_changing) return;
    _changing = true;
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      await widget.onLeave();
      if (mounted) {
        setState(widget.services.leave);
        widget.desktopPanels?.onGatewayChanged();
        _clearStartup();
      }
    } catch (_) {
      if (mounted) notice(context, '未能停止播放，请重试');
    } finally {
      _changing = false;
    }
  }

  Future<void> _quickSwitch() async {
    final active = widget.services.current;
    if (_changing || active == null) return;
    final services = widget.services;
    final target = await showQuickSwitchSheet(
      context,
      current: active.profile,
      saved: services.library.savedProfiles,
    );
    if (!mounted || target == null || _changing) return;
    _changing = true;
    FocusManager.instance.primaryFocus?.unfocus();
    MusicConnection? connection;
    try {
      if (target.kind == ServiceKind.local) {
        connection = await services.probe(ServiceProfile.local);
      } else {
        final canAutoProbe =
            (target.rememberLogin && services.logins.available) ||
            (!target.rememberLogin && StartupAccess.direct.supports(target));
        String? fallbackHint;
        var fillLogin = true;
        if (canAutoProbe) {
          final outcome = await probeQuickSwitch(
            context,
            services: services,
            target: target,
          );
          if (!mounted) {
            if (outcome case QuickProbeConnected(connection: final ready)) {
              ready.gateway.close();
            }
            return;
          }
          switch (outcome) {
            case null:
              return;
            case QuickProbeConnected(connection: final ready):
              connection = ready;
            case QuickProbeFallback(:final hint, fillLogin: final fill):
              fallbackHint = hint;
              fillLogin = fill;
          }
        } else {
          fallbackHint = '验证连接后将切换到此服务，取消则保持当前播放。';
        }
        if (connection == null) {
          connection = await Navigator.of(context).push<MusicConnection>(
            MaterialPageRoute(
              builder: (_) => ConnectionForm(
                kind: target.kind,
                services: services,
                selected: target,
                fillLogin: fillLogin,
                startupHint: fallbackHint,
              ),
            ),
          );
          if (!mounted) {
            connection?.gateway.close();
            return;
          }
          if (connection == null) return;
        }
      }
      // End the previous session before entering the new service so online
      // history saves against the service that produced the playback queue.
      try {
        await widget.onLeave();
      } catch (_) {
        connection.gateway.close();
        if (mounted) notice(context, '未能停止当前播放，已保留原服务');
        return;
      }
      if (!mounted) {
        connection.gateway.close();
        return;
      }
      services.enter(connection);
      widget.desktopPanels?.onGatewayChanged();
    } on MusicError catch (e) {
      connection?.gateway.close();
      if (mounted) notice(context, e.message);
    } catch (_) {
      connection?.gateway.close();
      if (mounted) notice(context, '无法切换音乐服务，请检查本机存储空间');
    } finally {
      _changing = false;
      if (mounted) setState(() {});
    }
  }

  void _privacy() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('隐私说明'),
      scrollable: true,
      content: const Text(
        '选择本地音乐不需要联网。测试或连接在线服务时，听澜会向你选择的地址发送请求。播放、封面和下载也可能访问服务返回的媒体地址。\n\n'
        '默认启动时打开上次的服务。已记住登录或无需登录的服务会自动连接，可在「我的」关闭。不会自动播放。\n\n'
        '本机会记住已连接的服务、名称、地址和接口类型。默认不保存登录凭据。仅在勾选记住登录时，账号、密码或令牌才会在本机安全保存，不保存动态验证码。忘记服务器会一并删除已存登录。\n\n'
        '主动同步后，本机会按服务器和账号保存曲库索引。忘记服务器会清除对应索引。收藏和修改服务器歌单会同步到该账号。\n\n'
        '搜索词、在线播放记录、队列进度和封面按服务与账号保存在本机。忘记服务器会清除这些记录。播放时会重新向当前服务请求音频。\n\n'
        '切换服务会停止播放。已导入、已缓存的歌曲和离线播放记录仍保留在本机，可在不同服务间共用。',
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
    // Only the connection probe runs offstage, not the picker or home feeds.
    if (!_visible.isCompleted) return const SizedBox.shrink();
    final services = widget.services;
    final current = services.current;
    if (current == null) {
      if (_opening case final target?) {
        if (_awaitingForm) return const Scaffold();
        final profile = target.profile;
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (popped, _) {
            if (!popped) _chooseAnother();
          },
          child: Scaffold(
            body: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '正在打开 ${profile.title}',
                        textAlign: TextAlign.center,
                        style: context.type.titleLarge,
                      ),
                      const SizedBox(height: 20),
                      const SizedBox(
                        width: 156,
                        child: LinearProgressIndicator(),
                      ),
                      const SizedBox(height: 24),
                      TextButton(
                        onPressed: _chooseAnother,
                        child: const Text('选择其他服务'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      }
      return ServicePicker(
        onPick: _pick,
        saved: services.library.lastService,
        onSaved: services.library.savedProfiles.isEmpty ? null : _saved,
        onPrivacy: _privacy,
      );
    }
    final hasOther =
        services.library.savedProfiles.any(
          (p) => p.key != current.profile.key,
        ) ||
        current.profile.kind != ServiceKind.local;
    return Shell(
      key: ValueKey(current.gateway),
      library: services.library,
      player: widget.player,
      gateway: current.gateway,
      service: current.profile,
      onSwitch: _leave,
      onQuickSwitch: hasOther ? _quickSwitch : null,
      desktopPanels: widget.desktopPanels,
    );
  }
}
