part of 'now_playing.dart';

/// A portal on the library route, not a second player or an OS window. The
/// overlay goes away with the song/session and stays below dialogs and sheets.
class _DockableMini extends StatefulWidget {
  const _DockableMini({
    required this.player,
    required this.dock,
    required this.title,
  });
  final Player player;
  final Widget Function(VoidCallback detach) dock;
  final Widget title;

  @override
  State<_DockableMini> createState() => _DockableMiniState();
}

class _DockableMiniState extends State<_DockableMini> {
  final _portal = OverlayPortalController();
  final _barKey = GlobalKey();
  // Store a fraction of the available travel so resizing cannot strand the
  // controls outside the application.
  Offset _location = const Offset(1, .93);

  void _toggle() {
    _portal.toggle();
    setState(() {});
  }

  void _drag(Size viewport, Offset delta) {
    final size = _barKey.currentContext?.size;
    if (size == null) return;
    setState(() {
      _location = Offset(
        (_location.dx + delta.dx / math.max(1, viewport.width - size.width))
            .clamp(0, 1),
        (_location.dy + delta.dy / math.max(1, viewport.height - size.height))
            .clamp(0, 1),
      );
    });
  }

  @override
  Widget build(BuildContext context) => OverlayPortal(
    controller: _portal,
    child: _portal.isShowing ? const SizedBox.shrink() : widget.dock(_toggle),
    overlayChildBuilder: (context) => SafeArea(
      minimum: const EdgeInsets.all(16),
      child: LayoutBuilder(
        builder: (context, box) => Align(
          alignment: FractionalOffset(_location.dx, _location.dy),
          child: GestureDetector(
            onPanUpdate: (event) => _drag(box.biggest, event.delta),
            child: Container(
              key: _barKey,
              width: 468,
              // Unlike the dock this can sit over text and toolbar icons.
              decoration: _glass(context).copyWith(
                gradient: LinearGradient(
                  colors: [
                    context.colors.surface,
                    context.colors.surfaceContainer,
                  ],
                ),
              ),
              padding: const EdgeInsets.all(8),
              child: Material(
                type: MaterialType.transparency,
                child: Row(
                  children: [
                    MouseRegion(
                      cursor: SystemMouseCursors.move,
                      child: Tooltip(
                        message: '拖动迷你播放器',
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(2, 16, 8, 16),
                          child: Icon(
                            Icons.drag_indicator_rounded,
                            color: context.colors.onSurfaceVariant,
                            size: 20,
                          ),
                        ),
                      ),
                    ),
                    Expanded(child: widget.title),
                    _Skip(widget.player, forward: false),
                    _PlayButton(widget.player),
                    _Skip(widget.player, forward: true),
                    IconButton(
                      tooltip: '停靠到底栏',
                      icon: const Icon(Icons.vertical_align_bottom_rounded),
                      onPressed: _toggle,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
