part of 'now_playing.dart';

class _LyricsStage extends StatelessWidget {
  const _LyricsStage(this.player, this.gateway, this.library, this.lyrics);
  final Library library;
  final Player player;
  final Gateway gateway;
  final Widget lyrics;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final compact = box.maxHeight < 360 || box.maxWidth < 350;
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 24),
            child: Column(
              children: [
                Expanded(child: lyrics),
                if (player.error != null)
                  Text(
                    _playbackStatus(context, player),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: context.colors.error),
                  ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (box.maxHeight > 240)
                        _Progress(player, key: ValueKey(player.current?.key)),
                      Padding(
                        padding: EdgeInsets.symmetric(
                          vertical: compact ? 6 : 16,
                        ),
                        child: _Transport(
                          player,
                          gateway,
                          library,
                          compact: compact,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// Anchor the active verse in the viewport, rather than multiplying an index
/// by a guessed line height. Translations, long lines and large text can wrap
/// freely without measuring or building all earlier verses.
class _ImmersiveLines extends StatefulWidget {
  const _ImmersiveLines({
    super.key,
    required this.lyrics,
    required this.active,
    required this.seek,
  });
  final Lyrics lyrics;
  final int active;
  final ValueChanged<Duration> seek;

  @override
  State<_ImmersiveLines> createState() => _ImmersiveLinesState();
}

class _ImmersiveLinesState extends State<_ImmersiveLines> {
  final _scroll = ScrollController(keepScrollOffset: false);
  int? _readingFrom;

  void _follow() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _readingFrom = null);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Widget _line(int index) {
    final line = widget.lyrics.lines[index];
    final time = line.at;
    final active = index == widget.active;
    final colors = context.colors;
    final primary = active ? colors.primary : colors.onSurfaceVariant;
    final color = MediaQuery.highContrastOf(context)
        ? colors.onSurface
        : primary;
    return Semantics(
      selected: active,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: time == null
              ? null
              : () {
                  widget.seek(time);
                  _follow();
                },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
            child: Text(
              line.text,
              textAlign: TextAlign.center,
              style: context.type.headlineSmall?.copyWith(
                fontSize:
                    (MediaQuery.sizeOf(context).width > 680 ? 32 : 23) *
                    context.prefs.lyricFontScale,
                fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                color: color,
                height: 1.42,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final timed = widget.lyrics.timed;
    final pivot = _readingFrom ?? math.max(widget.active, 0);
    const center = ValueKey('current-line');
    final lines = CustomScrollView(
      controller: _scroll,
      center: center,
      anchor: timed ? .33 : 0,
      slivers: [
        if (pivot > 0)
          SliverList.builder(
            itemCount: pivot,
            itemBuilder: (_, i) => _line(pivot - i - 1),
          ),
        SliverList.builder(
          key: center,
          itemCount: widget.lyrics.lines.length - pivot,
          itemBuilder: (_, i) => _line(pivot + i),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 72)),
      ],
    );
    return Stack(
      children: [
        NotificationListener<ScrollUpdateNotification>(
          onNotification: (notification) {
            if (timed &&
                _readingFrom == null &&
                notification.metrics.pixels.abs() > 1) {
              setState(() => _readingFrom = pivot);
            }
            return false;
          },
          child: !timed || MediaQuery.highContrastOf(context)
              ? lines
              : ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.black,
                      Colors.black,
                      Colors.transparent,
                    ],
                    stops: [0, .07, .92, 1],
                  ).createShader,
                  child: lines,
                ),
        ),
        if (_readingFrom != null)
          Positioned(
            right: 8,
            bottom: 8,
            child: IconButton.filledTonal(
              tooltip: context.l10n.backToCurrentLine,
              icon: const Icon(Icons.my_location_rounded),
              onPressed: _follow,
            ),
          ),
      ],
    );
  }
}
