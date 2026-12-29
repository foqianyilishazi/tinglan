import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/app_preferences.dart';
import '../core/desktop_panels.dart';
import '../core/gateway.dart';
import '../core/l10n.dart';
import '../core/library.dart';
import '../core/lyrics.dart';
import '../core/track.dart';
import '../playback/dlna.dart';
import '../playback/lan_audio.dart';
import '../playback/output_session.dart';
import '../playback/player.dart';
import 'audio_quality.dart';
import 'desktop_controls.dart';
import 'duo_viewport.dart';
import 'playback_queue.dart';
import 'player_backdrop.dart';
import 'sleep_timer.dart';
import 'style.dart';
import 'tracks.dart';

part 'floating_player.dart';
part 'immersive_lyrics.dart';
part 'player_actions.dart';
part 'output_panel.dart';
part 'player_labels.dart';

String _playbackStatus(BuildContext context, Player player) {
  final strings = AppStrings.of(context);
  if (player.playbackIssue case final issue?) {
    return strings.playbackHint(issue);
  }
  return player.error ??
      (player.buffering ? strings.bufferingAudio : strings.loadingAudio);
}

// Keep the detached player legible even over text. An opaque tint avoids
// filtering the scrolling library behind it.
BoxDecoration _glass(BuildContext context) {
  final colors = context.colors;
  final solid = MediaQuery.highContrastOf(context);
  final dark = colors.brightness == Brightness.dark;
  final base = dark ? colors.surfaceContainer : colors.surfaceContainerLowest;
  return BoxDecoration(
    color: base,
    gradient: solid
        ? null
        : LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              base,
              Color.alphaBlend(colors.primary.withValues(alpha: .04), base),
            ],
          ),
    borderRadius: BorderRadius.circular(20),
    border: Border.all(
      color: solid
          ? colors.outline
          : colors.outlineVariant.withValues(alpha: .75),
    ),
    boxShadow: [
      if (!solid)
        BoxShadow(
          color: colors.shadow.withValues(alpha: dark ? .24 : .09),
          offset: const Offset(0, 5),
          blurRadius: 20,
          spreadRadius: -3,
        ),
    ],
  );
}

class MiniPlayer extends StatelessWidget {
  const MiniPlayer(
    this.player,
    this.library, {
    super.key,
    required this.gateway,
    this.desktopPanels,
  });
  final Player player;
  final Library library;
  final Gateway gateway;
  final DesktopPanels? desktopPanels;
  @override
  Widget build(BuildContext context) {
    final track = player.current;
    if (track == null) return const SizedBox.shrink();
    final message = player.error != null || player.busy
        ? _playbackStatus(context, player)
        : track.artist;
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 760;
    final inset = width >= 960 ? 36.0 : 24.0;
    void expand() => Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => DesktopPlaybackShortcuts(
          player: player,
          child: _NowPlaying(
            player,
            library,
            gateway,
            desktopPanels: desktopPanels,
          ),
        ),
      ),
    );
    Widget title() => Semantics(
      button: true,
      label: context.labels.expand,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: expand,
        child: _trackInfo(track, message, wide),
      ),
    );
    final desktop = isDesktopPlayer(context);
    final audio = player;
    final volume = desktop && audio is VolumePlayer
        ? DesktopVolumeButton(audio)
        : null;
    final panels = desktopPanels != null && desktopPanels!.supported
        ? _DesktopPanelsButton(desktopPanels!)
        : null;
    Widget dock([VoidCallback? float]) => Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1160),
        child: Container(
          margin: wide
              ? EdgeInsets.fromLTRB(inset, 8, inset, 16)
              : const EdgeInsets.fromLTRB(12, 4, 12, 6),
          padding: wide
              ? const EdgeInsets.symmetric(horizontal: 14, vertical: 8)
              : const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: _glass(context),
          child: Material(
            type: MaterialType.transparency,
            child: LayoutBuilder(
              builder: (context, box) {
                final detach = float == null
                    ? null
                    : IconButton(
                        tooltip: context.l10n.floatingMiniPlayer,
                        icon: const Icon(Icons.picture_in_picture_alt_rounded),
                        color: context.colors.onSurfaceVariant,
                        onPressed: float,
                      );
                if (wide && box.maxWidth >= 464) {
                  return _wideDock(
                    box.maxWidth,
                    title(),
                    detach,
                    volume,
                    panels,
                  );
                }
                return Row(
                  children: [
                    Expanded(child: title()),
                    ?detach,
                    _ModeButton(player),
                    if (box.maxWidth >= 480) _Skip(player, forward: false),
                    _PlayButton(player),
                    if (box.maxWidth >= 330) _Skip(player, forward: true),
                    if (box.maxWidth >= 420) ?volume,
                    QueueButton(player, gateway, library),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    if (!desktop || !wide) return dock();
    return _DockableMini(
      player: player,
      dock: dock,
      title: title(),
      volume: volume,
    );
  }

  Widget _wideDock(
    double width,
    Widget title,
    Widget? detach,
    Widget? volume,
    Widget? panels,
  ) {
    // Symmetric sides keep play/pause fixed when changing track or mode.
    // Reserve three to five 48px targets and a narrow trailing divider.
    final divider = width >= 560 ? 20.0 : 8.0;
    final showVolume = volume != null && width >= 584;
    final showPanels = panels != null && width >= (showVolume ? 680 : 584);
    final slots = 3 + (showVolume ? 1 : 0) + (showPanels ? 1 : 0);
    final side = slots * 48 + divider;
    final center = math.min(width - 2 * side, math.min(width * .42, 400.0));
    final duration = player.duration;
    return Row(
      children: [
        Expanded(child: title),
        SizedBox(
          width: center,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: center >= 192 ? 12 : 4,
                children: [
                  _Skip(player, forward: false),
                  _PlayButton(player),
                  _Skip(player, forward: true),
                ],
              ),
              if (duration != null && duration > Duration.zero)
                RepaintBoundary(
                  child: _Progress(
                    player,
                    key: ValueKey((player, player.current?.key, player.index)),
                    mini: true,
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (showVolume) volume,
              _ModeButton(player),
              QueueButton(player, gateway, library),
              if (showPanels) panels,
              if (detach != null) ...[
                SizedBox(height: 20, child: VerticalDivider(width: divider)),
                detach,
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _trackInfo(Track track, String message, bool wide) => LayoutBuilder(
    builder: (context, box) {
      final coverSize = wide ? 56.0 : 44.0;
      final title = context.type.titleMedium!;
      // Keep room for two characters and an ellipsis at large text sizes.
      final minTitle =
          3 * MediaQuery.textScalerOf(context).scale(title.fontSize!);
      return Row(
        children: [
          if (box.maxWidth >= coverSize + 12 + minTitle) ...[
            Cover(track, gateway: gateway, size: coverSize),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: title.copyWith(
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  message,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.type.bodySmall?.copyWith(
                    height: 1.25,
                    fontSize: wide ? 13 : 12,
                    color: player.error == null
                        ? context.colors.onSurfaceVariant
                        : context.colors.error,
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

class _NowPlaying extends StatefulWidget {
  const _NowPlaying(
    this.player,
    this.library,
    this.gateway, {
    this.desktopPanels,
  });
  final Player player;
  final Library library;
  final Gateway gateway;
  final DesktopPanels? desktopPanels;
  @override
  State<_NowPlaying> createState() => _NowPlayingState();
}

class _NowPlayingState extends State<_NowPlaying> {
  bool _immersive = false;
  bool _immersiveInitialized = false;
  // Keep the in-flight request, parsed lines and position subscription when
  // the same panel moves between the album layout and the lyrics stage.
  final _lyricsKey = GlobalKey();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_immersiveInitialized) {
      _immersive = context.prefs.preferImmersiveLyrics;
      _immersiveInitialized = true;
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.player, widget.library]),
    builder: (context, _) {
      final player = widget.player;
      final library = widget.library;
      final gateway = widget.gateway;
      final song = player.current;
      final colors = context.colors;
      final phone = _phoneLayout(context);
      final sleep = player is QueuePlayer
          ? context.labels.status(player)
          : null;
      return PopScope(
        canPop: !_immersive || song == null,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) setState(() => _immersive = false);
        },
        child: Scaffold(
          extendBodyBehindAppBar: true,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            scrolledUnderElevation: 0,
            centerTitle: true,
            titleSpacing: 4,
            title: sleep != null
                ? FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      sleep,
                      style: context.type.titleSmall?.copyWith(
                        color: colors.primary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  )
                : _immersive && song != null
                ? Text(
                    song.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.graphic_eq_rounded,
                        size: 20,
                        color: colors.primary,
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          song == null
                              ? context.labels.play
                              : '${phone ? context.labels.queue : song.source.label}  ·  ${player.index + 1} / ${queueLengthLabel(player)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.type.labelLarge?.copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
            leading: IconButton(
              tooltip: context.l10n.collapsePlayerTooltip,
              icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 32),
              onPressed: () => Navigator.pop(context),
            ),
            actions: [
              if (_immersive &&
                  player is VolumePlayer &&
                  isDesktopPlayer(context) &&
                  MediaQuery.sizeOf(context).width >= 520)
                DesktopVolumeButton(player),
              if (song != null)
                IconButton(
                  tooltip: _immersive
                      ? context.l10n.exitImmersiveLyricsTooltip
                      : context.l10n.immersiveLyricsTooltip,
                  onPressed: () => setState(() => _immersive = !_immersive),
                  icon: Icon(
                    _immersive ? Icons.album_outlined : Icons.lyrics_outlined,
                  ),
                ),
              if (widget.desktopPanels case final panels? when panels.supported)
                _DesktopPanelsButton(panels),
              if (song != null && phone)
                IconButton(
                  tooltip: context.labels.more,
                  icon: const Icon(Icons.more_horiz_rounded),
                  onPressed: () =>
                      _showActions(context, player, library, gateway),
                )
              else if (song != null) ...[
                IconButton(
                  tooltip: context.labels.quality,
                  icon: const Icon(Icons.graphic_eq_rounded),
                  onPressed: () => showAudioQuality(context, player),
                ),
                IconButton(
                  tooltip: context.labels.output,
                  icon: const Icon(Icons.cast),
                  onPressed: () =>
                      _outputs(context, player, library, gateway, song),
                ),
                if (Platform.isIOS)
                  const SizedBox.square(
                    dimension: 48,
                    child: UiKitView(viewType: 'app.openm/audio-routes'),
                  ),
                if (player is QueuePlayer) SleepTimerButton(player),
                SongMenu(song, library, player, gateway: gateway),
              ],
            ],
          ),
          body: PlayerBackdrop(
            track: song,
            gateway: gateway,
            child: SafeArea(
              child: song == null
                  ? Center(child: Text(context.labels.empty))
                  : LayoutBuilder(
                      builder: (context, box) {
                        final split = DuoViewport.isSplit(context);
                        final lyrics = _LyricsPanel(
                          key: _lyricsKey,
                          track: song,
                          player: player,
                          library: library,
                          gateway: gateway,
                          immersive: _immersive,
                          previewLines: split && box.maxHeight < 540 ? 1 : 3,
                        );
                        if (_immersive) {
                          return _LyricsStage(player, gateway, library, lyrics);
                        }
                        // The artwork already occupies the other face when
                        // partly folded. Keep transport above the fold here.
                        if (split) {
                          return Center(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 8,
                              ),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 460,
                                ),
                                child: _Controls(
                                  player,
                                  song,
                                  library,
                                  gateway,
                                  lyrics,
                                  compact: true,
                                ),
                              ),
                            ),
                          );
                        }
                        final wide =
                            box.maxWidth >= 680 ||
                            (box.maxWidth >= 520 && box.maxHeight < 400);
                        final largeText =
                            MediaQuery.textScalerOf(context).scale(16) > 23;
                        final compact = box.maxHeight < 540 || largeText;
                        final inset = box.maxWidth < 360 || compact
                            ? 16.0
                            : 28.0;
                        final width = math.min(
                          1024.0,
                          box.maxWidth - 2 * inset,
                        );
                        final gap = wide && width >= 710 ? width * .084 : 24.0;
                        // Reserve the title, progress and transport first. On
                        // phones, source details sit below the transport.
                        final controlsHeight = switch ((phone, largeText)) {
                          (true, true) => 312,
                          (true, false) when compact => 252,
                          (false, true) => 390,
                          _ => 302,
                        };
                        // Leave enough room for five 48dp touch targets and
                        // the larger central play button in landscape.
                        final artWidth = wide
                            ? math.min(
                                math.min(width * .46, width - gap - 264),
                                box.maxHeight - 32,
                              )
                            : math.min(
                                width * .96,
                                box.maxHeight - controlsHeight,
                              );
                        final art = _AlbumArt(
                          track: song,
                          gateway: gateway,
                          playing: player.playing,
                          size: artWidth.clamp(96.0, 460.0),
                        );
                        final controls = _Controls(
                          player,
                          song,
                          library,
                          gateway,
                          lyrics,
                          compact: compact,
                        );
                        return Center(
                          child: SingleChildScrollView(
                            padding: EdgeInsets.symmetric(
                              horizontal: inset,
                              vertical: compact ? 10 : 24,
                            ),
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: wide ? 1024 : 460,
                              ),
                              child: wide
                                  ? Row(
                                      children: [
                                        art,
                                        SizedBox(width: gap),
                                        Expanded(child: controls),
                                      ],
                                    )
                                  : Column(
                                      children: [
                                        art,
                                        SizedBox(height: compact ? 16 : 34),
                                        controls,
                                      ],
                                    ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ),
      );
    },
  );
}

class _AlbumArt extends StatelessWidget {
  const _AlbumArt({
    required this.track,
    required this.gateway,
    required this.playing,
    required this.size,
  });

  final Track track;
  final Gateway gateway;
  final bool playing;
  final double size;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(math.max(22.0, size * .072));
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final solid = MediaQuery.highContrastOf(context);
    final duration = reducedMotion
        ? Duration.zero
        : const Duration(milliseconds: 320);
    final cover = Cover(
      track,
      key: ValueKey(track.key),
      gateway: gateway,
      size: size,
    );
    return AnimatedScale(
      duration: duration,
      curve: Curves.easeOutCubic,
      scale: playing || reducedMotion ? 1 : .94,
      child: AnimatedContainer(
        duration: duration,
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: solid
              ? null
              : [
                  BoxShadow(
                    color: context.colors.shadow.withValues(alpha: .18),
                    offset: Offset(0, playing ? 22 : 12),
                    blurRadius: 44,
                    spreadRadius: -12,
                  ),
                  BoxShadow(
                    color: context.colors.shadow.withValues(alpha: .15),
                    offset: const Offset(0, 6),
                    blurRadius: 15,
                    spreadRadius: -3,
                  ),
                ],
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: reducedMotion
              ? cover
              : AnimatedSwitcher(
                  duration: duration,
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeIn,
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: ScaleTransition(
                      scale: Tween(begin: 1.04, end: 1.0).animate(animation),
                      child: child,
                    ),
                  ),
                  child: cover,
                ),
        ),
      ),
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls(
    this.player,
    this.track,
    this.library,
    this.gateway,
    this.lyrics, {
    required this.compact,
  });
  final bool compact;
  final Widget lyrics;
  final Player player;
  final Track track;
  final Library library;
  final Gateway gateway;

  @override
  Widget build(BuildContext context) {
    final audio = player;
    final phone = _phoneLayout(context);
    final details = track.audioDetails;
    final source = details == null
        ? null
        : Text(
            '${context.labels.source} · $details',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: context.type.labelMedium?.copyWith(
              color: context.colors.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title,
                    maxLines: phone && compact ? 1 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.headlineSmall?.copyWith(
                      fontSize: compact ? 22 : 28,
                      fontWeight: FontWeight.w800,
                      height: 1.16,
                      letterSpacing: -.6,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    [
                      track.artist,
                      if (track.album.isNotEmpty) track.album,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.bodyLarge?.copyWith(
                      color: context.colors.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (!phone && source != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: source,
                    ),
                ],
              ),
            ),
            if (track.source != MusicSource.local)
              ServerFavorite(track, gateway)
            else if (!phone)
              Favorite(library, track),
          ],
        ),
        if (player.error != null || player.busy)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _playbackStatus(context, player),
              style: TextStyle(
                color: player.error == null
                    ? context.colors.primary
                    : context.colors.error,
              ),
            ),
          ),
        _Progress(player, key: ValueKey(track.key)),
        SizedBox(height: compact ? 8 : 16),
        _Transport(player, gateway, library, compact: compact),
        if (phone && (source != null || audio is QueuePlayer))
          Row(
            children: [
              Expanded(child: source ?? const SizedBox.shrink()),
              if (audio is QueuePlayer)
                IconButton(
                  tooltip: context.labels.timer,
                  icon: const Icon(Icons.bedtime_outlined),
                  color: context.labels.status(audio) == null
                      ? context.colors.onSurfaceVariant
                      : context.colors.primary,
                  onPressed: () => _showActions(
                    context,
                    audio,
                    library,
                    gateway,
                    timerOnly: true,
                  ),
                ),
            ],
          ),
        if (audio is VolumePlayer && isDesktopPlayer(context))
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: DesktopVolumeSlider(audio),
          ),
        SizedBox(height: compact ? 14 : 24),
        lyrics,
      ],
    );
  }
}

class _Transport extends StatelessWidget {
  const _Transport(
    this.player,
    this.gateway,
    this.library, {
    this.compact = false,
  });
  final Library library;
  final Player player;
  final Gateway gateway;
  final bool compact;

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      _ModeButton(player),
      _Skip(player, forward: false),
      _PlayButton(player, diameter: compact ? 56 : 72),
      _Skip(player, forward: true),
      QueueButton(player, gateway, library, expanded: true),
    ],
  );
}

class _LyricsPanel extends StatefulWidget {
  const _LyricsPanel({
    super.key,
    required this.immersive,
    required this.previewLines,
    required this.track,
    required this.player,
    required this.library,
    required this.gateway,
  });

  final bool immersive;
  final int previewLines;
  final Track track;
  final Player player;
  final Library library;
  final Gateway gateway;

  @override
  State<_LyricsPanel> createState() => _LyricsPanelState();
}

class _LyricsPanelState extends State<_LyricsPanel>
    with WidgetsBindingObserver {
  Lyrics? _lyrics;
  String? _error;
  bool _loading = false;
  int _generation = 0;
  int _active = -1;
  final _scroll = ScrollController();
  double _lineHeight = 64;
  StreamSubscription<Duration>? _subscription;
  bool _current = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _current = ModalRoute.isCurrentOf(context) == true;
    _syncSubscription();
  }

  void _follow() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.immersive || !_scroll.hasClients || _active < 0) {
        return;
      }
      final position = _scroll.position;
      final offset =
          (_active * _lineHeight -
                  position.viewportDimension / 2 +
                  _lineHeight / 2)
              .clamp(0.0, position.maxScrollExtent);
      if (MediaQuery.disableAnimationsOf(context)) {
        _scroll.jumpTo(offset);
        return;
      }
      _scroll.animateTo(
        offset,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutQuart,
      );
    });
  }

  void _syncSubscription() {
    if (_current &&
        _lyrics?.timed == true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      _active = _lyrics!.currentIndex(widget.player.position);
      _subscription ??= widget.player.positionStream.listen((position) {
        final next = _lyrics?.currentIndex(position) ?? -1;
        if (mounted && next != _active) {
          setState(() => _active = next);
          _follow();
        }
      });
    } else {
      _subscription?.cancel();
      _subscription = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _syncSubscription();
    if (state == AppLifecycleState.resumed) {
      setState(() {});
      _follow();
    }
  }

  @override
  void didUpdateWidget(covariant _LyricsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track.key != widget.track.key ||
        oldWidget.gateway != widget.gateway) {
      _load();
    } else if (!widget.immersive &&
        (oldWidget.immersive ||
            oldWidget.previewLines != widget.previewLines)) {
      _follow();
    }
  }

  void _show(String? raw) {
    setState(() {
      _loading = false;
      _lyrics = raw == null ? null : Lyrics.parse(raw);
      _active = _lyrics?.currentIndex(widget.player.position) ?? -1;
    });
    _syncSubscription();
    _follow();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    final track = widget.track;
    _subscription?.cancel();
    _subscription = null;
    _error = null;
    final cached = widget.library.lyric(track.key);
    if (cached != null && cached.trim().isNotEmpty) {
      _show(cached);
      return;
    }
    _show(null);
    if (!widget.gateway.canAccess(track)) return;
    setState(() => _loading = true);
    try {
      final raw = await widget.gateway.sharedLyrics(track);
      if (!mounted || generation != _generation) return;
      if (raw != null && raw.trim().isNotEmpty) {
        widget.library.saveLyric(track, raw);
      }
      _show(raw);
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          _error = error is MusicError ? error.message : '歌词加载失败';
        });
      }
    }
  }

  Future<void> _import() async {
    final track = widget.track;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['lrc', 'txt'],
        dialogTitle: '选择歌词',
      );
      final path = result?.files.single.path;
      if (path == null || !mounted) return;
      final file = File(path);
      if (await file.length() > 1024 * 1024) throw const MusicError('歌词文件过大');
      final raw = await file.readAsString();
      if (!mounted) return;
      if (Lyrics.parse(raw).lines.isEmpty) throw const MusicError('没有可读取的歌词');
      widget.library.saveLyric(track, raw);
      if (track.key == widget.track.key) _load();
    } catch (error) {
      if (mounted) {
        notice(
          context,
          error is MusicError
              ? error.message
              : '无法读取歌词，请选择 UTF-8 的 LRC 或 TXT 文件',
        );
      }
    }
  }

  @override
  void dispose() {
    _generation++;
    WidgetsBinding.instance.removeObserver(this);
    _subscription?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lyrics = _lyrics;
    if (lyrics == null || lyrics.lines.isEmpty) {
      final feedback = Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        constraints: const BoxConstraints(minHeight: 52),
        decoration: BoxDecoration(
          color: context.colors.onSurface.withValues(alpha: .045),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          children: [
            Icon(
              Icons.lyrics_outlined,
              size: 20,
              color: context.colors.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _loading
                    ? context.labels.loading
                    : _error ?? context.labels.noLyrics,
                style: context.type.bodyMedium?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ),
            if (!_loading && widget.track.source == MusicSource.local)
              Flexible(
                child: TextButton(
                  onPressed: _import,
                  child: Text(context.labels.importLyrics),
                ),
              )
            else if (_error != null)
              Flexible(
                child: TextButton(
                  onPressed: _load,
                  child: Text(context.labels.retryLyrics),
                ),
              ),
          ],
        ),
      );
      return widget.immersive
          ? Center(child: SingleChildScrollView(child: feedback))
          : feedback;
    }
    if (widget.immersive) {
      return _ImmersiveLines(
        key: ValueKey(widget.track.key),
        lyrics: lyrics,
        active: _active,
        seek: widget.player.seek,
      );
    }
    final colors = context.colors;
    final solid = MediaQuery.highContrastOf(context);
    final lyricScale = context.prefs.lyricFontScale;
    _lineHeight = MediaQuery.textScalerOf(context).scale(17 * lyricScale) * 3.5;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: solid
            ? colors.surface
            : colors.surfaceContainerLowest.withValues(alpha: .45),
        borderRadius: BorderRadius.circular(23),
        border: Border.all(
          color: solid
              ? colors.outline
              : colors.onSurface.withValues(alpha: .07),
        ),
      ),
      child: SizedBox(
        height:
            math.min(lyrics.lines.length, widget.previewLines) * _lineHeight,
        child: ListView.builder(
          key: ValueKey(widget.track.key),
          controller: _scroll,
          itemExtent: _lineHeight,
          itemCount: lyrics.lines.length,
          itemBuilder: (context, index) {
            final line = lyrics.lines[index];
            final selected = index == _active;
            return Semantics(
              selected: selected,
              child: Material(
                color: selected
                    ? colors.primaryContainer.withValues(alpha: solid ? 1 : .74)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(15),
                child: InkWell(
                  onTap: line.at == null
                      ? null
                      : () => widget.player.seek(line.at!),
                  borderRadius: BorderRadius.circular(15),
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        line.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: context.type.bodyLarge?.copyWith(
                          fontSize: (selected ? 18 : 16) * lyricScale,
                          height: 1.34,
                          color: selected
                              ? colors.onPrimaryContainer
                              : colors.onSurfaceVariant,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ModeButton extends StatelessWidget {
  const _ModeButton(this.player);
  final Player player;

  @override
  Widget build(BuildContext context) {
    final icon = switch (player.repeat) {
      RepeatMode.off => Icons.trending_flat_rounded,
      RepeatMode.all => Icons.repeat_rounded,
      RepeatMode.one => Icons.repeat_one_rounded,
      RepeatMode.shuffle => Icons.shuffle_rounded,
    };
    final mode = context.l10n.repeatModeLabel(player.repeat);
    return Semantics(
      hint: context.labels.mode,
      liveRegion: true,
      child: IconButton(
        tooltip: mode,
        onPressed: player.cycleRepeat,
        style: IconButton.styleFrom(
          minimumSize: const Size.square(48),
          visualDensity: VisualDensity.standard,
        ),
        icon: Icon(
          icon,
          color: player.repeat == RepeatMode.off
              ? context.colors.onSurfaceVariant
              : context.colors.primary,
        ),
      ),
    );
  }
}

class _PlayButton extends StatelessWidget {
  const _PlayButton(this.player, {this.diameter = 48});
  final Player player;
  final double diameter;
  bool get large => diameter > 48;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      boxShadow: MediaQuery.highContrastOf(context)
          ? null
          : [
              BoxShadow(
                color: (large ? context.colors.shadow : context.colors.primary)
                    .withValues(alpha: large ? .18 : .28),
                blurRadius: large ? 22 : 12,
                offset: Offset(0, large ? 8 : 4),
                spreadRadius: -3,
              ),
            ],
    ),
    child: IconButton.filled(
      tooltip: player.error != null
          ? AppStrings.of(context).retryPlayback
          : player.playing
          ? context.labels.pause
          : context.labels.play,
      onPressed: player.manualToggle,
      style: IconButton.styleFrom(
        backgroundColor: large ? context.colors.onSurface : null,
        foregroundColor: large ? context.colors.surface : null,
        fixedSize: Size.square(diameter),
        shape: const CircleBorder(),
        visualDensity: VisualDensity.standard,
      ),
      iconSize: diameter * 7 / 12,
      icon: Icon(
        player.error != null
            ? Icons.refresh_rounded
            : player.playing
            ? Icons.pause_rounded
            : Icons.play_arrow_rounded,
      ),
    ),
  );
}

class _Skip extends StatelessWidget {
  const _Skip(this.player, {required this.forward});
  final Player player;
  final bool forward;
  @override
  Widget build(BuildContext context) {
    final player = this.player;
    final enabled = canSkipTrack(player, forward: forward);
    return IconButton(
      tooltip: forward ? context.labels.next : context.labels.previous,
      iconSize: 32,
      icon: Icon(
        forward ? Icons.skip_next_rounded : Icons.skip_previous_rounded,
      ),
      onPressed: !enabled
          ? null
          : forward
          ? player.skipToNext
          : player.skipToPrevious,
    );
  }
}

class _Progress extends StatefulWidget {
  const _Progress(this.player, {super.key, this.mini = false});
  final Player player;
  final bool mini;
  @override
  State<_Progress> createState() => _ProgressState();
}

class _ProgressState extends State<_Progress> with WidgetsBindingObserver {
  double? _drag;
  StreamSubscription<Duration>? _subscription;
  bool _current = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _current = ModalRoute.isCurrentOf(context) == true;
    _syncSubscription();
  }

  // The OS may stop rendering frames immediately on backgrounding. Cancel
  // here instead of waiting for a StreamBuilder to rebuild on the next frame.
  void _syncSubscription() {
    if (_current &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      _subscription ??= widget.player.positionStream.listen((_) {
        if (_drag == null) setState(() {});
      });
    } else {
      _subscription?.cancel();
      _subscription = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _subscription?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _syncSubscription();
    if (state == AppLifecycleState.resumed) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final duration = player.duration;
    final length = math.max(0.0, duration?.inMilliseconds.toDouble() ?? 0.0);
    final enabled = length > 0 && player.error == null && !player.busy;
    final pos = _drag ?? player.position.inMilliseconds.toDouble();
    final elapsed = clock(Duration(milliseconds: pos.round()));
    final mini = widget.mini;
    final slider = SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: mini ? 3 : 6,
        showValueIndicator: mini ? ShowValueIndicator.onDrag : null,
        trackShape: const RoundedRectSliderTrackShape(),
        thumbShape: RoundSliderThumbShape(enabledThumbRadius: mini ? 4 : 6),
        activeTrackColor: mini ? null : context.colors.onSurface,
        thumbColor: mini ? null : context.colors.onSurface,
        overlayShape: RoundSliderOverlayShape(overlayRadius: mini ? 12 : 24),
        inactiveTrackColor: context.colors.onSurface.withValues(alpha: .15),
      ),
      child: Slider(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        label: mini ? elapsed : null,
        value: pos.clamp(0.0, length),
        max: length > 0 ? length : 1,
        semanticFormatterCallback: (v) =>
            clock(Duration(milliseconds: v.round())),
        onChanged: enabled ? (v) => setState(() => _drag = v) : null,
        onChangeEnd: enabled
            ? (v) {
                setState(() => _drag = null);
                player.seek(Duration(milliseconds: v.round()));
              }
            : null,
      ),
    );
    final timeStyle = context.type.labelMedium!.copyWith(
      color: context.colors.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    if (mini) {
      return SizedBox(
        height: 26,
        child: LayoutBuilder(
          builder: (context, box) {
            // Don't sacrifice the seek target to time labels on a narrow
            // window or at large text sizes.
            final font = MediaQuery.textScalerOf(context).scale(12);
            final total = clock(duration);
            if (font > 18 || box.maxWidth < 100 + font * total.length * 2) {
              return slider;
            }
            return Row(
              children: [
                Text(elapsed, style: timeStyle),
                Expanded(child: slider),
                Text(total, style: timeStyle),
              ],
            );
          },
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // An explicit horizontal padding disables Flutter's minimum touch
        // height. Keep the seekable region larger than the visible thumb.
        SizedBox(height: 40, child: slider),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: DefaultTextStyle(
            style: timeStyle,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              children: [Text(elapsed), Text(clock(duration))],
            ),
          ),
        ),
      ],
    );
  }
}

class _DesktopPanelsButton extends StatelessWidget {
  const _DesktopPanelsButton(this.panels);
  final DesktopPanels panels;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: panels,
    builder: (context, _) {
      final l10n = context.l10n;
      final active = panels.floatingPlayer || panels.desktopLyrics;
      return PopupMenuButton<String>(
        tooltip: l10n.desktopPanelsMenu,
        icon: Icon(
          Icons.desktop_mac_outlined,
          color: active ? context.colors.primary : null,
        ),
        onSelected: (action) {
          switch (action) {
            case 'floating':
              panels.setFloatingPlayer(!panels.floatingPlayer);
            case 'lyrics':
              panels.setDesktopLyrics(!panels.desktopLyrics);
            case 'lock':
              panels.setLyricsLocked(!panels.lyricsLocked);
          }
        },
        itemBuilder: (context) => [
          CheckedPopupMenuItem<String>(
            value: 'floating',
            checked: panels.floatingPlayer,
            child: Text(l10n.desktopFloatingTitle),
          ),
          CheckedPopupMenuItem<String>(
            value: 'lyrics',
            checked: panels.desktopLyrics,
            child: Text(l10n.desktopLyricsTitle),
          ),
          if (panels.desktopLyrics)
            CheckedPopupMenuItem<String>(
              value: 'lock',
              checked: panels.lyricsLocked,
              child: Text(l10n.desktopLyricsLockTitle),
            ),
        ],
      );
    },
  );
}
