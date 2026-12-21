import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../playback/player.dart';
import 'gateway.dart';
import 'library.dart';
import 'lyrics.dart';
import 'track.dart';

const MethodChannel desktopPanelsChannel = MethodChannel(
  'app.openm/desktop-panels',
);

/// Bridges macOS native floating player and desktop lyrics panels to Flutter.
///
/// Registers playback and library listeners only while at least one panel is
/// visible, and subscribes to [Player.positionStream] only when desktop lyrics
/// are visible for a timed lyric track.
class DesktopPanels extends ChangeNotifier {
  DesktopPanels({
    required Player player,
    required Library library,
    required Gateway? Function() currentGateway,
    MethodChannel? channel,
    bool? supported,
  }) : _player = player,
       _library = library,
       _currentGateway = currentGateway,
       _channel = channel ?? desktopPanelsChannel,
       supported =
           supported ??
           (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
    if (this.supported) {
      _channel.setMethodCallHandler(_onNativeCall);
    }
  }

  final Player _player;
  final Library _library;
  final Gateway? Function() _currentGateway;
  final MethodChannel _channel;
  final bool supported;

  bool _floatingPlayer = false;
  bool _desktopLyrics = false;
  bool _lyricsLocked = false;
  bool _attached = false;
  bool _disposed = false;

  StreamSubscription<Duration>? _positionSub;

  int _artworkGen = 0;
  int _lyricGen = 0;

  (bool, String, String, bool, bool, bool)? _lastPlayerSig;
  (Gateway?, String, String, String?)? _lastArtworkKey;
  (String, String)? _lastLyricsSig;

  String? _loadedLyricTrackKey;
  String? _loadedLyricRaw;
  Lyrics? _parsedLyrics;
  bool _loadingLyrics = false;

  bool get floatingPlayer => _floatingPlayer;
  bool get desktopLyrics => _desktopLyrics;
  bool get lyricsLocked => _lyricsLocked;
  bool get _anyOpen => _floatingPlayer || _desktopLyrics;

  Future<void> setFloatingPlayer(bool value) async {
    if (!supported || _disposed || _floatingPlayer == value) return;
    _floatingPlayer = value;
    _syncLifecycle();
    notifyListeners();
    await _pushPanels();
    if (_floatingPlayer && !_disposed) {
      _pushPlayer(force: true);
      _syncArtwork(force: true);
    }
  }

  Future<void> setDesktopLyrics(bool value) async {
    if (!supported || _disposed || _desktopLyrics == value) return;
    _desktopLyrics = value;
    if (!value) {
      _positionSub?.cancel();
      _positionSub = null;
      _lyricGen++;
      _loadedLyricTrackKey = null;
      _loadedLyricRaw = null;
      _parsedLyrics = null;
      _loadingLyrics = false;
      _lastLyricsSig = null;
    }
    _syncLifecycle();
    notifyListeners();
    await _pushPanels();
    if (_desktopLyrics && !_disposed) {
      _pushPlayer(force: true);
      _syncLyrics(force: true);
    }
  }

  Future<void> setLyricsLocked(bool value) async {
    if (!supported || _disposed || _lyricsLocked == value) return;
    _lyricsLocked = value;
    notifyListeners();
    await _pushPanels();
  }

  /// Called when the active music service/gateway changes or disconnects.
  void onGatewayChanged() {
    if (!supported || _disposed || !_anyOpen) return;
    _lastArtworkKey = null;
    _loadedLyricTrackKey = null;
    _loadedLyricRaw = null;
    _parsedLyrics = null;
    _loadingLyrics = false;
    _lastLyricsSig = null;
    _pushPlayer(force: true);
    if (_floatingPlayer) _syncArtwork(force: true);
    if (_desktopLyrics) _syncLyrics(force: true);
  }

  void _syncLifecycle() {
    if (_anyOpen && !_attached) {
      _attached = true;
      _player.addListener(_onPlayerChanged);
      _library.addListener(_onLibraryChanged);
    } else if (!_anyOpen && _attached) {
      _detach();
    }
  }

  void _detach() {
    if (_attached) {
      _attached = false;
      _player.removeListener(_onPlayerChanged);
      _library.removeListener(_onLibraryChanged);
    }
    _positionSub?.cancel();
    _positionSub = null;
    _artworkGen++;
    _lyricGen++;
    _lastPlayerSig = null;
    _lastArtworkKey = null;
    _lastLyricsSig = null;
    _loadedLyricTrackKey = null;
    _loadedLyricRaw = null;
    _parsedLyrics = null;
    _loadingLyrics = false;
  }

  void _onPlayerChanged() {
    if (_disposed || !_anyOpen) return;
    _pushPlayer();
    if (_floatingPlayer) _syncArtwork();
    if (_desktopLyrics) _syncLyrics();
  }

  void _onLibraryChanged() {
    if (_disposed || !_desktopLyrics) return;
    final track = _player.current;
    if (track == null) return;
    final cached = _library.lyric(track.key);
    final normalized = (cached != null && cached.trim().isNotEmpty)
        ? cached
        : null;
    if (track.key == _loadedLyricTrackKey && normalized == _loadedLyricRaw) {
      return;
    }
    _syncLyrics(force: true);
  }

  bool _canSkip(int step) {
    if (_player.tracks.isEmpty || _player.current == null) return false;
    final forward = step > 0;
    return (forward && _player is PagedPlayer && _player.hasQueueTail) ||
        _player.repeat == RepeatMode.all ||
        (_player.repeat == RepeatMode.shuffle && _player.tracks.length > 1) ||
        (forward
            ? _player.index + 1 < _player.tracks.length
            : _player.index > 0);
  }

  Future<void> _pushPanels() => _invoke('setPanels', {
    'floating': _floatingPlayer,
    'lyrics': _desktopLyrics,
    'lyricsLocked': _lyricsLocked,
  });

  void _pushPlayer({bool force = false}) {
    if (!_anyOpen) return;
    final track = _player.current;
    final hasTrack = track != null;
    final title = track?.title ?? '听澜';
    final artist = track == null
        ? '暂无正在播放的歌曲'
        : (_player.error ??
              (_player.buffering
                  ? '缓冲中…'
                  : _player.busy
                  ? '加载中…'
                  : track.artist));
    final playing = hasTrack && _player.playing;
    final canPrev = hasTrack && _canSkip(-1);
    final canNext = hasTrack && _canSkip(1);
    final sig = (hasTrack, title, artist, playing, canPrev, canNext);
    if (!force && sig == _lastPlayerSig) return;
    _lastPlayerSig = sig;
    unawaited(
      _invoke('updatePlayer', {
        'hasTrack': hasTrack,
        'title': title,
        'artist': artist,
        'playing': playing,
        'canPrevious': canPrev,
        'canNext': canNext,
      }),
    );
  }

  void _syncArtwork({bool force = false}) {
    final track = _player.current;
    final gateway = _currentGateway();
    final key = track == null
        ? null
        : (gateway, gateway?.address() ?? '', track.key, track.artworkId);
    if (!force && key == _lastArtworkKey) return;
    _lastArtworkKey = key;
    final generation = ++_artworkGen;
    if (track == null ||
        track.source == MusicSource.local ||
        gateway == null ||
        !gateway.canAccess(track)) {
      unawaited(_invoke('updateArtwork', {'bytes': null}));
      return;
    }
    unawaited(_invoke('updateArtwork', {'bytes': null}));
    gateway
        .artwork(track)
        .then(
          (bytes) {
            if (_disposed || !_floatingPlayer || generation != _artworkGen) {
              return;
            }
            unawaited(
              _invoke('updateArtwork', {
                'bytes': (bytes == null || bytes.isEmpty) ? null : bytes,
              }),
            );
          },
          onError: (_, _) {
            // Keep the fallback cover when artwork cannot be loaded.
          },
        );
  }

  void _syncLyrics({bool force = false}) {
    final track = _player.current;
    if (track == null) {
      _lyricGen++;
      _positionSub?.cancel();
      _positionSub = null;
      _loadedLyricTrackKey = null;
      _loadedLyricRaw = null;
      _parsedLyrics = null;
      _loadingLyrics = false;
      _pushLyricsLines('听澜', '暂无正在播放的歌曲', force: force);
      return;
    }

    if (!force && track.key == _loadedLyricTrackKey) {
      _syncPositionSub();
      _emitCurrentLyrics(track, force: force);
      return;
    }

    _loadedLyricTrackKey = track.key;
    final generation = ++_lyricGen;
    _positionSub?.cancel();
    _positionSub = null;

    final cached = _library.lyric(track.key);
    if (cached != null && cached.trim().isNotEmpty) {
      _loadedLyricRaw = cached;
      _parsedLyrics = Lyrics.parse(cached);
      _loadingLyrics = false;
      _syncPositionSub();
      _emitCurrentLyrics(track, force: force);
      return;
    }

    _loadedLyricRaw = null;
    _parsedLyrics = null;
    final gateway = _currentGateway();
    if (gateway == null || !gateway.canAccess(track)) {
      _loadingLyrics = false;
      _emitCurrentLyrics(track, force: force);
      return;
    }

    _loadingLyrics = true;
    _emitCurrentLyrics(track, force: force);
    gateway
        .sharedLyrics(track)
        .then(
          (raw) {
            if (_disposed || !_desktopLyrics || generation != _lyricGen) return;
            _loadingLyrics = false;
            if (raw != null && raw.trim().isNotEmpty) {
              _loadedLyricRaw = raw;
              _parsedLyrics = Lyrics.parse(raw);
              try {
                _library.saveLyric(track, raw);
              } catch (_) {
                // Displaying lyrics should not fail when storage is full.
              }
            } else {
              _loadedLyricRaw = null;
              _parsedLyrics = null;
            }
            _syncPositionSub();
            _emitCurrentLyrics(track);
          },
          onError: (_, _) {
            if (_disposed || !_desktopLyrics || generation != _lyricGen) return;
            _loadingLyrics = false;
            _loadedLyricRaw = null;
            _parsedLyrics = null;
            _emitCurrentLyrics(track);
          },
        );
  }

  void _syncPositionSub() {
    if (_desktopLyrics && _parsedLyrics?.timed == true) {
      _positionSub ??= _player.positionStream.listen((position) {
        if (_disposed || !_desktopLyrics) return;
        final track = _player.current;
        if (track != null) {
          _emitCurrentLyrics(track, at: position);
        }
      });
    } else {
      _positionSub?.cancel();
      _positionSub = null;
    }
  }

  void _emitCurrentLyrics(Track track, {Duration? at, bool force = false}) {
    final lyrics = _parsedLyrics;
    if (_loadingLyrics) {
      _pushLyricsLines(track.title, '正在加载歌词…', force: force);
      return;
    }
    if (lyrics == null || lyrics.lines.isEmpty) {
      _pushLyricsLines(track.title, track.artist, force: force);
      return;
    }
    if (!lyrics.timed) {
      final first = lyrics.lines.first.text;
      final second = lyrics.lines.length > 1
          ? lyrics.lines[1].text
          : track.artist;
      _pushLyricsLines(first, second, force: force);
      return;
    }
    final index = lyrics.currentIndex(at ?? _player.position);
    if (index < 0) {
      _pushLyricsLines(track.title, lyrics.lines.first.text, force: force);
      return;
    }
    final current = lyrics.lines[index].text;
    final next = index + 1 < lyrics.lines.length
        ? lyrics.lines[index + 1].text
        : '';
    _pushLyricsLines(current, next, force: force);
  }

  void _pushLyricsLines(String current, String next, {bool force = false}) {
    final sig = (current, next);
    if (!force && sig == _lastLyricsSig) return;
    _lastLyricsSig = sig;
    unawaited(_invoke('updateLyrics', {'current': current, 'next': next}));
  }

  Future<dynamic> _onNativeCall(MethodCall call) async {
    if (_disposed || call.method != 'command') return null;
    final args = call.arguments;
    final action = args is Map ? args['action'] : null;
    switch (action) {
      case 'toggle':
        if (_player.current != null) unawaited(_player.manualToggle());
      case 'previous':
        if (_canSkip(-1)) unawaited(_player.skipToPrevious());
      case 'next':
        if (_canSkip(1)) unawaited(_player.skipToNext());
      case 'closeFloating':
        await setFloatingPlayer(false);
      case 'closeLyrics':
        await setDesktopLyrics(false);
      case 'toggleLyrics':
        await setDesktopLyrics(!_desktopLyrics);
      case 'toggleLyricsLock':
        await setLyricsLocked(!_lyricsLocked);
    }
    return null;
  }

  Future<void> _invoke(String method, Map<String, Object?> arguments) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      // Running in a test harness or host without the macOS runner plugin.
    } on PlatformException {
      // Ignore transient platform channel errors to keep playback unaffected.
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final wasOpen = _anyOpen;
    _floatingPlayer = false;
    _desktopLyrics = false;
    _detach();
    if (supported) {
      _channel.setMethodCallHandler(null);
      if (wasOpen) {
        unawaited(
          _invoke('setPanels', {
            'floating': false,
            'lyrics': false,
            'lyricsLocked': _lyricsLocked,
          }),
        );
      }
    }
    super.dispose();
  }
}
