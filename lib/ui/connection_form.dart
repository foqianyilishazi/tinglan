import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/connections.dart';
import '../core/service.dart';
import '../core/track.dart';
import 'service_picker.dart';
import 'style.dart';

const _defaultMeting = String.fromEnvironment('OPENM_DEFAULT_METING_URL');

class ConnectionForm extends StatefulWidget {
  const ConnectionForm({super.key, required this.kind, required this.services});
  final ServiceKind kind;
  final ClientConnections services;

  @override
  State<ConnectionForm> createState() => _ConnectionFormState();
}

class _ConnectionFormState extends State<ConnectionForm> {
  final _address = TextEditingController();
  final _user = TextEditingController();
  final _secret = TextEditingController();
  final _otp = TextEditingController();
  final _feedback = GlobalKey();
  MusicSource _source = MusicSource.kugou;
  bool _compatible = false;
  bool _remembered = false;
  bool _visible = false;
  bool _busy = false;
  String? _error;
  MusicConnection? _tested;
  VoidCallback? _cancel;

  bool get _meting => widget.kind == ServiceKind.meting;

  bool get _plex => widget.kind == ServiceKind.plex;
  bool get _dav => widget.kind == ServiceKind.webdav;
  bool get _nas => widget.kind == ServiceKind.audioStation;

  String get _addressHint => switch (widget.kind) {
    ServiceKind.webdav => 'https://nas.example.com/dav/Music/',
    ServiceKind.audioStation => 'https://nas.example.com:5001',
    ServiceKind.plex => 'https://plex.example.com:32400',
    _ => 'https://music.example.com',
  };

  String get _help => switch (widget.kind) {
    ServiceKind.meting =>
      '用${_source.label}试搜「音乐」。${_compatible ? '请填写完整的接口地址。' : '公开接口可不填 API Token。令牌仅用于本次连接，请勿填写管理密钥。'}',
    ServiceKind.webdav => '填写可读取的 HTTPS 音乐目录。匿名访问时，用户名和密码同时留空。',
    ServiceKind.audioStation =>
      '填写群晖 DSM 的 HTTPS 地址和有 Audio Station 权限的账号。启用两步验证时请填写动态验证码。',
    ServiceKind.plex =>
      '填写 Plex Media Server 的 HTTPS 地址和 X-Plex-Token。不要填写 plex.tv 网页地址或登录密码。',
    ServiceKind.emby ||
    ServiceKind.jellyfin => '填写服务器的 HTTPS 根地址或反向代理子路径，不要附加 /web。无密码账号可留空密码。',
    _ => '填写服务器的 HTTPS 地址和音乐账户。用户名和密码仅用于本次连接。',
  };

  @override
  void initState() {
    super.initState();
    final saved = widget.services.library.profileFor(widget.kind);
    _remembered = saved != null;
    _address.text = saved?.address ?? (_meting ? _defaultMeting : '');
    if (saved != null && _meting) {
      _source = saved.source;
      _compatible = saved.compatible;
    }
  }

  @override
  void dispose() {
    _cancel?.call();
    _address.dispose();
    _user.dispose();
    _secret.dispose();
    _otp.dispose();
    super.dispose();
  }

  void _reset({bool clearSecret = false}) {
    _cancel?.call();
    _cancel = null;
    setState(() {
      if (clearSecret) {
        _secret.clear();
        _otp.clear();
        _visible = false;
      }
      _tested = null;
      _error = null;
    });
  }

  void _forget() {
    widget.services.library.forgetService(widget.kind);
    _address.clear();
    _user.clear();
    _remembered = false;
    _compatible = false;
    _source = MusicSource.kugou;
    _reset(clearSecret: true);
  }

  Future<void> _connect({bool testOnly = false}) async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    if (_tested != null && !testOnly) {
      _cancel = null; // Ownership passes to ServiceHome.
      Navigator.pop(context, _tested);
      return;
    }
    _cancel?.call();
    _cancel = null;
    setState(() {
      _busy = true;
      _visible = false;
      _error = null;
      _tested = null;
    });
    try {
      final profile = ServiceProfile(
        widget.kind,
        _address.text,
        source: _source,
        compatible: _compatible,
      );
      final result = await widget.services.probe(
        profile,
        username: _user.text,
        secret: _secret.text,
        otp: _otp.text,
        onStart: (cancel) => _cancel = cancel,
      );
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (!testOnly) {
        _cancel = null;
        Navigator.pop(context, result);
        return;
      }
      _tested = result;
    } on MusicError catch (e) {
      _error = e.message;
    } catch (_) {
      _error = '连接失败，请检查服务地址和网络后重试';
    }
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    setState(() => _busy = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _feedback.currentContext;
      if (target != null) Scrollable.ensureVisible(target, alignment: .55);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final dark = colors.brightness == Brightness.dark;
    // Keep the same geometry when the keyboard resizes the scaffold body.
    final compact = MediaQuery.sizeOf(context).height < 600;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? [
                  const Color(0xff102f4c),
                  colors.surface,
                  const Color(0xff0c1b32),
                ]
              : [
                  const Color(0xffd9f1ff),
                  colors.surface,
                  const Color(0xfffafcff),
                ],
          stops: const [0, .58, 1],
        ),
      ),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          scrolledUnderElevation: 0,
          leading: Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Center(
              child: BackButton(
                style: IconButton.styleFrom(
                  backgroundColor: colors.surfaceContainerLowest,
                  foregroundColor: colors.onSurface,
                ),
              ),
            ),
          ),
          actions: [
            if (_remembered)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: TextButton(
                  onPressed: _busy ? null : _forget,
                  child: const Text('忘记地址'),
                ),
              ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: LayoutBuilder(
            builder: (context, bounds) => SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: bounds.maxHeight),
                child: Align(
                  alignment: const Alignment(0, -.32),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      20,
                      compact ? 10 : 16,
                      20,
                      compact ? 16 : 32,
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 468),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _heading(context, compact: compact),
                          SizedBox(height: compact ? 10 : 16),
                          Text(
                            _help,
                            style: context.type.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                              height: 1.5,
                            ),
                          ),
                          SizedBox(height: compact ? 14 : 22),
                          _fields(context, compact: compact),
                          if (_busy)
                            const Padding(
                              padding: EdgeInsets.only(top: 16),
                              child: LinearProgressIndicator(
                                semanticsLabel: '正在连接',
                              ),
                            )
                          else if (_error != null || _tested != null)
                            _status(context),
                          SizedBox(height: compact ? 14 : 22),
                          _actions(context),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _heading(BuildContext context, {required bool compact}) {
    final colors = context.colors;
    final mark = DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: colors.surfaceContainerLowest,
        boxShadow: [
          BoxShadow(
            color: colors.primary.withValues(alpha: .08),
            spreadRadius: 5,
          ),
          BoxShadow(
            color: colors.primary.withValues(alpha: .05),
            spreadRadius: 10,
          ),
        ],
      ),
      child: Padding(
        padding: EdgeInsets.all(compact ? 8 : 11),
        child: ServiceIcon(widget.kind, size: compact ? 28 : 36),
      ),
    );
    final titleSize = compact ? 20.0 : 24.0;
    final title = Semantics(
      header: true,
      child: Text(
        '连接 ${widget.kind.label}',
        style: context.type.headlineSmall?.copyWith(
          fontSize: titleSize,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, box) =>
          box.maxWidth <
              MediaQuery.textScalerOf(context).scale(titleSize) * 9 + 80
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [mark, const SizedBox(height: 18), title],
            )
          : Row(
              children: [
                mark,
                SizedBox(width: compact ? 16 : 20),
                Expanded(child: title),
              ],
            ),
    );
  }

  Widget _fields(BuildContext context, {required bool compact}) {
    final colors = context.colors;
    final contrast = MediaQuery.highContrastOf(context);
    return Material(
      color: colors.surfaceContainerLowest,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(
          color: contrast ? colors.onSurface : colors.outlineVariant,
        ),
      ),
      // TextField and DropdownButtonFormField apply ThemeData defaults before
      // InputDecorator sees them. Keep the outline on the group, not each row.
      child: Theme(
        data: Theme.of(context).copyWith(
          inputDecorationTheme: InputDecorationThemeData(
            filled: true,
            fillColor: colors.surfaceContainerLowest,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            disabledBorder: InputBorder.none,
            focusedBorder: UnderlineInputBorder(
              borderSide: BorderSide(color: colors.primary, width: 2),
            ),
            contentPadding: EdgeInsets.symmetric(
              horizontal: 16,
              vertical: compact ? 8 : 12,
            ),
            prefixIconConstraints: BoxConstraints(
              minWidth: 52,
              minHeight: compact ? 56 : 64,
            ),
            prefixIconColor: WidgetStateColor.resolveWith(
              (states) => states.contains(WidgetState.focused)
                  ? colors.primary
                  : colors.onSurfaceVariant,
            ),
            hintStyle: context.type.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _address,
              enabled: !_busy,
              onChanged: (_) => _reset(clearSecret: true),
              keyboardType: TextInputType.url,
              // Wrap long paths without accepting line breaks in a server URL.
              minLines: 1,
              maxLines: 3,
              style: context.type.bodyMedium,
              inputFormatters: [
                FilteringTextInputFormatter.singleLineFormatter,
              ],
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: _dav ? '音乐目录地址' : '服务地址',
                hintText: _addressHint,
                floatingLabelBehavior: FloatingLabelBehavior.always,
                prefixIcon: const Icon(Icons.link_rounded),
              ),
            ),
            const Divider(indent: 52, endIndent: 16),
            if (_meting) ...[
              DropdownButtonFormField<MusicSource>(
                initialValue: _source,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: '默认音源',
                  prefixIcon: Icon(Icons.graphic_eq_rounded),
                ),
                items: [
                  for (final source in MusicSource.metingSources)
                    DropdownMenuItem(value: source, child: Text(source.label)),
                ],
                onChanged: _busy
                    ? null
                    : (source) {
                        if (source == null) return;
                        _source = source;
                        _reset();
                      },
              ),
              const Divider(indent: 52, endIndent: 16),
              CheckboxListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                controlAffinity: ListTileControlAffinity.leading,
                value: _compatible,
                title: const Text('使用 OpenM JSON 接口'),
                onChanged: _busy
                    ? null
                    : (checked) {
                        _compatible = checked ?? false;
                        _reset(clearSecret: true);
                      },
              ),
              if (!_compatible) const Divider(indent: 52, endIndent: 16),
            ] else if (!_plex) ...[
              TextField(
                controller: _user,
                enabled: !_busy,
                onChanged: (_) => _reset(),
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: '用户名',
                  prefixIcon: Icon(Icons.person_outline_rounded),
                ),
              ),
              const Divider(indent: 52, endIndent: 16),
            ],
            if (!_compatible)
              TextField(
                controller: _secret,
                enabled: !_busy,
                onChanged: (_) => _reset(),
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                obscureText: !_visible,
                onSubmitted: _nas ? null : (_) => _connect(),
                textInputAction: _nas
                    ? TextInputAction.next
                    : TextInputAction.done,
                decoration: InputDecoration(
                  labelText: _meting
                      ? 'API Token'
                      : _plex
                      ? 'X-Plex-Token'
                      : '密码',
                  prefixIcon: const Icon(Icons.lock_outline_rounded),
                  suffixIcon: IconButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() => _visible = !_visible),
                    tooltip: _visible ? '隐藏凭据' : '显示凭据',
                    icon: Icon(
                      _visible
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                    ),
                  ),
                ),
              ),
            if (_nas) ...[
              const Divider(indent: 52, endIndent: 16),
              TextField(
                controller: _otp,
                enabled: !_busy,
                onChanged: (_) => _reset(),
                keyboardType: TextInputType.number,
                autocorrect: false,
                enableSuggestions: false,
                obscureText: true,
                onSubmitted: (_) => _connect(),
                decoration: const InputDecoration(
                  labelText: '动态验证码（可选）',
                  prefixIcon: Icon(Icons.shield_outlined),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _status(BuildContext context) {
    final color = _error == null
        ? context.colors.secondary
        : context.colors.error;
    return Semantics(
      liveRegion: true,
      key: _feedback,
      child: Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              _error == null
                  ? Icons.check_circle_rounded
                  : Icons.error_outline_rounded,
              size: 20,
              color: color,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _error ?? '连接成功',
                style: context.type.bodyMedium?.copyWith(
                  color: color,
                  height: 1.5,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _actions(BuildContext context) {
    final primary = FilledButton.icon(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 52),
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
      ),
      onPressed: _busy ? null : () => _connect(),
      label: Text(
        _busy
            ? '正在连接…'
            : _tested == null
            ? '连接'
            : '进入',
      ),
      iconAlignment: IconAlignment.end,
      icon: _busy ? null : const Icon(Icons.arrow_forward_rounded, size: 20),
    );
    final secondary = TextButton(
      style: TextButton.styleFrom(
        backgroundColor: context.colors.primaryContainer,
        foregroundColor: context.colors.onPrimaryContainer,
        minimumSize: const Size(48, 52),
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
      ),
      onPressed: _busy ? null : () => _connect(testOnly: true),
      child: const Text('测试连接'),
    );
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth <
            MediaQuery.textScalerOf(context).scale(15) * 12 + 90) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [primary, const SizedBox(height: 10), secondary],
          );
        }
        return Row(
          children: [
            Expanded(flex: 2, child: secondary),
            const SizedBox(width: 12),
            Expanded(flex: 3, child: primary),
          ],
        );
      },
    );
  }
}
