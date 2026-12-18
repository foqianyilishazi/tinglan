import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/service.dart';
import 'style.dart';

/// The deck is entirely local. A recent service is highlighted, never probed.
class ServicePicker extends StatefulWidget {
  const ServicePicker({
    super.key,
    required this.onPick,
    this.saved,
    this.onSaved,
    this.onPrivacy,
  });
  final ValueChanged<ServiceKind> onPick;
  final ServiceKind? saved;
  final VoidCallback? onSaved;
  final VoidCallback? onPrivacy;

  @override
  State<ServicePicker> createState() => _ServicePickerState();
}

class _ServicePickerState extends State<ServicePicker> {
  bool _list = false;

  @override
  Widget build(BuildContext context) {
    final dark = context.colors.brightness == Brightness.dark;
    final padding = MediaQuery.paddingOf(context);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Scaffold(
        body: LayoutBuilder(
          builder: (context, box) {
            final width = box.maxWidth - padding.horizontal;
            final height = box.maxHeight - padding.vertical;
            final wide = width >= 720 && scale <= 1.4;
            final compact = height < 620;
            final hero = wide
                ? (height * .44).clamp(195.0, 430.0)
                : math.min(width * .69, height * .35).clamp(134.0, 345.0);
            final artHeight = hero + padding.top;
            final deckWidth = (width - (wide ? 72 : 24)).clamp(0.0, 1000.0);
            final list = _list || deckWidth < 274 * scale;
            final room = height - hero;
            final rowHeight = wide
                ? ((room - 90) / 2).clamp(118.0, 164.0)
                : ((room - (compact ? 64 : 86)) / 3).clamp(87.0, 142.0);
            final columns = list ? (wide ? 2 : 1) : (wide ? 4 : 3);
            return SingleChildScrollView(
              child: Stack(
                children: [
                  SizedBox(
                    width: double.infinity,
                    height: artHeight + 32,
                    child: _Horizon(
                      wide: wide,
                      onPrivacy: widget.onPrivacy,
                      onLocal: () => widget.onPick(ServiceKind.local),
                      recentLocal: widget.saved == ServiceKind.local,
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.only(top: artHeight),
                    child: Container(
                      constraints: BoxConstraints(
                        minHeight: math.max(0, box.maxHeight - artHeight),
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.vertical(
                          top: Radius.circular(wide ? 38 : 30),
                        ),
                        color: context.colors.surface,
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            context.colors.surfaceContainerLowest,
                            context.colors.surface,
                          ],
                        ),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x2022589e),
                            blurRadius: 20,
                            offset: Offset(0, -4),
                          ),
                        ],
                      ),
                      child: SafeArea(
                        top: false,
                        minimum: const EdgeInsets.only(bottom: 10),
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: SizedBox(
                            width: deckWidth,
                            child: _deck(
                              wide: wide,
                              compact: compact,
                              list: list,
                              columns: columns,
                              width: deckWidth,
                              rowHeight: rowHeight,
                              canToggle: deckWidth >= 274 * scale,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _deck({
    required bool wide,
    required bool compact,
    required bool list,
    required int columns,
    required double width,
    required double rowHeight,
    required bool canToggle,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: EdgeInsets.fromLTRB(
          wide ? 8 : 12,
          compact ? 6 : 14,
          4,
          compact ? 0 : 6,
        ),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  '选择音乐来源',
                  style: context.type.titleLarge?.copyWith(
                    fontSize: wide ? 26 : 21,
                    fontWeight: FontWeight.w800,
                    letterSpacing: .3,
                  ),
                ),
              ),
            ),
            if (widget.onSaved != null)
              if (width >= MediaQuery.textScalerOf(context).scale(450))
                TextButton.icon(
                  onPressed: widget.onSaved,
                  icon: const Icon(Icons.dns_outlined),
                  label: const Text('已存服务器'),
                )
              else
                IconButton(
                  tooltip: '已存服务器',
                  onPressed: widget.onSaved,
                  icon: const Icon(Icons.dns_outlined),
                ),
            if (canToggle)
              IconButton(
                tooltip: list ? '切换为唱片视图' : '切换为列表视图',
                onPressed: () => setState(() => _list = !_list),
                style: IconButton.styleFrom(
                  backgroundColor: context.colors.surfaceContainer,
                  foregroundColor: context.colors.onSurfaceVariant,
                  minimumSize: const Size(40, 40),
                ),
                icon: Icon(
                  list ? Icons.grid_view_rounded : Icons.view_list_rounded,
                  size: 21,
                ),
              ),
          ],
        ),
      ),
      Wrap(
        children: [
          for (final kind in const [
            ServiceKind.meting,
            ServiceKind.navidrome,
            ServiceKind.subsonic,
            ServiceKind.jellyfin,
            ServiceKind.emby,
            ServiceKind.plex,
            ServiceKind.audioStation,
            ServiceKind.webdav,
            ServiceKind.local,
          ])
            if (!wide || kind != ServiceKind.local)
              SizedBox(
                width: width / columns,
                child: _ServiceOption(
                  kind: kind,
                  saved: widget.saved == kind,
                  list: list,
                  wide: wide,
                  rowHeight: rowHeight,
                  onTap: () => widget.onPick(kind),
                ),
              ),
        ],
      ),
    ],
  );
}

class _Horizon extends StatelessWidget {
  const _Horizon({
    required this.wide,
    required this.onPrivacy,
    required this.onLocal,
    required this.recentLocal,
  });
  final bool wide;
  final VoidCallback? onPrivacy;
  final VoidCallback onLocal;
  final bool recentLocal;

  @override
  Widget build(BuildContext context) {
    final dark = context.colors.brightness == Brightness.dark;
    final ink = dark ? Colors.white : const Color(0xff092454);
    return Stack(
      fit: StackFit.expand,
      children: [
        Image(
          image: horizonArt(context),
          fit: BoxFit.cover,
          alignment: Alignment(.12, wide ? .52 : .34),
          excludeFromSemantics: true,
        ),
        SafeArea(
          bottom: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1200),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: wide ? 48 : 22,
                  vertical: wide ? 24 : 10,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Wordmark(size: wide ? 40 : 34, color: ink),
                        ),
                        if (onPrivacy != null)
                          TextButton.icon(
                            onPressed: onPrivacy,
                            icon: const Icon(Icons.shield_outlined, size: 16),
                            label: const Text('隐私说明'),
                            style: TextButton.styleFrom(
                              textStyle: context.type.labelMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                              foregroundColor: ink,
                              backgroundColor: dark
                                  ? const Color(0xba10284c)
                                  : const Color(0xe6ffffff),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (wide) ...[
                      const Spacer(flex: 2),
                      FilledButton.icon(
                        onPressed: onLocal,
                        icon: const Icon(Icons.library_music_rounded, size: 21),
                        label: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('本地音乐'),
                            if (recentLocal) ...[
                              const SizedBox(width: 10),
                              const Text(
                                '上次使用',
                                style: TextStyle(fontSize: 12),
                              ),
                            ],
                            const SizedBox(width: 20),
                            const Icon(Icons.arrow_forward_rounded, size: 18),
                          ],
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xff154ae8),
                          foregroundColor: Colors.white,
                          textStyle: context.type.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            fontSize: 16,
                          ),
                        ),
                      ),
                      const Spacer(flex: 5),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ServiceOption extends StatelessWidget {
  const _ServiceOption({
    required this.kind,
    required this.saved,
    required this.list,
    required this.wide,
    required this.rowHeight,
    required this.onTap,
  });
  final ServiceKind kind;
  final bool saved;
  final bool list;
  final bool wide;
  final double rowHeight;
  final VoidCallback onTap;

  String get _detail => switch (kind) {
    ServiceKind.meting => '四大在线音源',
    ServiceKind.navidrome => '个人音乐库',
    ServiceKind.subsonic => '兼容 Subsonic 协议',
    ServiceKind.jellyfin => '开源媒体中心',
    ServiceKind.emby => '家庭媒体库',
    ServiceKind.plex => 'Plex 媒体服务器',
    ServiceKind.audioStation => '群晖 NAS',
    ServiceKind.webdav => '云端音乐文件夹',
    ServiceKind.local => '导入设备上的歌曲',
  };

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final size = list
        ? 50.0
        : wide
        ? (rowHeight * .5).clamp(56.0, 82.0)
        : (rowHeight * .54).clamp(45.0, 72.0);
    final disc = _SourceDisc(kind: kind, size: size, saved: saved);
    final labels = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: list
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        Text(
          kind.label,
          textAlign: list ? TextAlign.start : TextAlign.center,
          style: TextStyle(
            color: saved ? colors.primary : colors.onSurface,
            fontWeight: FontWeight.w600,
            fontSize: wide || list ? 16 : 13.5,
            letterSpacing: -.18,
          ),
        ),
        if (wide || list || saved) ...[
          const SizedBox(height: 2),
          Text(
            saved ? '上次使用' : _detail,
            textAlign: list ? TextAlign.start : TextAlign.center,
            style: TextStyle(
              color: saved ? colors.primary : colors.onSurfaceVariant,
              fontSize: wide || list ? 12 : 11,
              fontWeight: saved ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ],
      ],
    );
    return Semantics(
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(24),
          hoverColor: colors.primary.withValues(alpha: .065),
          child: list
              ? Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 10,
                    horizontal: 12,
                  ),
                  child: Row(
                    children: [
                      disc,
                      const SizedBox(width: 16),
                      Expanded(child: labels),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: colors.onSurfaceVariant,
                      ),
                    ],
                  ),
                )
              : ConstrainedBox(
                  constraints: BoxConstraints(minHeight: rowHeight),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 5,
                      horizontal: 2,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        disc,
                        SizedBox(height: wide ? 10 : 8),
                        labels,
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

/// A tiny translucent record for each source, echoing the one on the horizon.
class _SourceDisc extends StatelessWidget {
  const _SourceDisc({
    required this.kind,
    required this.size,
    required this.saved,
  });
  final ServiceKind kind;
  final double size;
  final bool saved;

  Color get _tint => switch (kind) {
    ServiceKind.meting => const Color(0xffff6571),
    ServiceKind.subsonic => const Color(0xffffae2c),
    ServiceKind.navidrome => const Color(0xff298aff),
    ServiceKind.jellyfin => const Color(0xff9460ff),
    ServiceKind.emby => const Color(0xff55c053),
    ServiceKind.plex => const Color(0xffee9b15),
    ServiceKind.audioStation => const Color(0xff00bca6),
    ServiceKind.webdav => const Color(0xff398aff),
    ServiceKind.local => const Color(0xff4962fa),
  };

  @override
  Widget build(BuildContext context) {
    final dark = context.colors.brightness == Brightness.dark;
    final base = context.colors.surfaceContainerLowest;
    final tint = _tint;
    final glint = Color.alphaBlend(
      tint.withValues(alpha: dark ? .4 : .23),
      base,
    );
    final face = Color.alphaBlend(tint.withValues(alpha: .07), base);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: saved ? context.colors.primary : glint,
          width: saved ? 2 : .8,
        ),
        gradient: SweepGradient(
          colors: [face, glint, face, base, glint, face, base, face],
        ),
        boxShadow: [
          BoxShadow(
            color: tint.withValues(alpha: .13),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Center(child: ServiceIcon(kind, size: size * .60)),
    );
  }
}

/// Self-contained service marks; no network requests or asset dependencies.
class ServiceIcon extends StatelessWidget {
  const ServiceIcon(this.kind, {super.key, this.size = 36});
  final ServiceKind kind;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: switch (kind) {
      ServiceKind.subsonic ||
      ServiceKind.navidrome => CustomPaint(painter: _ServiceMark(kind)),
      ServiceKind.meting => _tile(
        Icons.graphic_eq_rounded,
        0xffff9878,
        0xffef4156,
      ),
      ServiceKind.local => _tile(
        Icons.library_music_rounded,
        0xff6c9bff,
        0xff3630db,
      ),
      ServiceKind.webdav => _tile(Icons.cloud_outlined, 0xff5cbfff, 0xff2669ce),
      ServiceKind.audioStation => _tile(
        Icons.headphones_rounded,
        0xff27d5bb,
        0xff009981,
      ),
      ServiceKind.plex => DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: const Color(0xff171a1f),
          border: Border.all(color: const Color(0xffecac28), width: 1.3),
        ),
        child: Icon(
          Icons.arrow_forward_ios_rounded,
          size: size * .65,
          color: const Color(0xffffb52e),
        ),
      ),
      ServiceKind.jellyfin => ShaderMask(
        shaderCallback: (rect) => const LinearGradient(
          colors: [Color(0xffbc7bff), Color(0xff23d4f7)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ).createShader(rect),
        child: Icon(
          Icons.change_history_rounded,
          size: size,
          color: Colors.white,
        ),
      ),
      ServiceKind.emby => Stack(
        alignment: Alignment.center,
        children: [
          Transform.rotate(
            angle: math.pi / 4,
            child: Container(
              width: size * .72,
              height: size * .72,
              decoration: BoxDecoration(
                color: const Color(0xff51b447),
                borderRadius: BorderRadius.circular(size * .08),
              ),
            ),
          ),
          Icon(Icons.play_arrow_rounded, size: size * .68, color: Colors.white),
        ],
      ),
    },
  );

  Widget _tile(IconData icon, int a, int b) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(a), Color(b)],
      ),
      borderRadius: BorderRadius.circular(size * .26),
    ),
    child: Icon(icon, size: size * .72, color: Colors.white),
  );
}

class _ServiceMark extends CustomPainter {
  const _ServiceMark(this.kind);
  final ServiceKind kind;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 36);
    final ink = Paint()..color = const Color(0xff06192f);
    if (kind == ServiceKind.navidrome) {
      const c = Offset(18, 18);
      canvas.drawCircle(c, 17, ink..color = const Color(0xff43aaff));
      canvas.drawCircle(c, 4.5, ink..color = const Color(0xff06192f));
      canvas.drawCircle(c, 1.5, Paint()..color = Colors.white);
      ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.7
        ..strokeCap = StrokeCap.round;
      for (final r in [8.0, 12.0]) {
        for (final start in [.35, .35 + math.pi]) {
          canvas.drawArc(
            Rect.fromCircle(center: c, radius: r),
            start,
            1.8,
            false,
            ink,
          );
        }
      }
      return;
    }
    final orange = Paint()..color = const Color(0xffffb330);
    canvas.drawRRect(
      RRect.fromLTRBR(6, 12, 35, 29, const Radius.circular(9)),
      orange,
    );
    canvas.drawRRect(
      RRect.fromLTRBR(14, 8, 24, 14, const Radius.circular(2)),
      orange,
    );
    canvas.drawRect(const Rect.fromLTWH(17, 4, 3, 5), orange);
    canvas.drawRect(const Rect.fromLTWH(17, 4, 7, 3), orange);
    canvas.drawPath(
      Path()
        ..moveTo(1, 15)
        ..lineTo(10, 20)
        ..lineTo(1, 26)
        ..close(),
      orange,
    );
    for (final x in [14.0, 20.0, 26.0]) {
      canvas.drawCircle(Offset(x, 20), 1.9, ink);
    }
  }

  @override
  bool shouldRepaint(_ServiceMark oldDelegate) => oldDelegate.kind != kind;
}
