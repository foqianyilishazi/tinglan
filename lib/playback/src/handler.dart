import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' hide ShuffleOrder;

import '../../core/resume.dart';
import '../../core/song_pages.dart';
import '../../core/track.dart';
import '../android_catalog.dart';
import 'protected_audio.dart';
import 'shuffle_order.dart';
import 'upcoming.dart';
import 'wave_eq.dart';
part 'crossfade.dart';

enum PlaybackUpdate { state, finished, cleared }

extension PlaybackStatus on Player {
  Future<void> manualToggle() => this is PlaybackHandler
      ? (this as PlaybackHandler)._manualToggle()
      : toggle();
  bool get buffering =>
      this is PlaybackHandler &&
      (this as PlaybackHandler)._state == AudioProcessingState.buffering;
  PlaybackIssue? get playbackIssue =>
      this is PlaybackHandler ? (this as PlaybackHandler)._issue : null;
}

abstract interface class Player implements Listenable {
  List<Track> get tracks;
  int get index;
  Track? get current;
  bool get playing;
  bool get busy;
  Duration get position;
  Duration? get duration;
  Stream<Duration> get positionStream;
  RepeatMode get repeat;
  String? get error;

  Future<void> start(
    List<Track> tracks,
    int index, {
    Duration initialPosition = Duration.zero,
    RepeatMode? initialRepeat,
  });
  Future<void> skipToQueueItem(int index);
  Future<void> toggle();
  Future<void> skipToNext();
  Future<void> skipToPrevious();
  Future<void> seek(Duration position);
  Future<void> cycleRepeat();
  Future<void> stop();
}

abstract interface class QueuePlayer implements Player {
  Future<void> enqueue(Track song, {bool next = false});
  Future<void> removeAt(int index);
  void move(int from, int to);

  /// The known destination of a manual skip, without advancing the cursor.
  int? get nextQueueIndex;
  void moveNext(int slot);

  DateTime? get sleepDeadline;
  bool get sleepAfterTrack;
  void setSleepTimer({Duration? duration, bool afterTrack = false});
}

abstract interface class RestorablePlayer implements Player {
  Future<void> restore(PlaybackBookmark saved);
}

abstract interface class PagedPlayer implements Player {
  bool get hasQueueTail;
  Future<void> startPaged(SongPages pages, int index);
}

/// Application gain, independent of system output volume and the queue.
abstract interface class VolumePlayer implements Player {
  double get volume;
  Stream<double> get volumeStream;
  Future<void> setVolume(double value);
  Future<void> toggleMute();
}

abstract interface class ReplayGainPlayer implements Player {
  bool get replayGainEnabled;
  Future<void> setReplayGainEnabled(bool enabled);
}

/// Only verified offline runs may share a native playlist. Streams stay isolated.
final class PlaybackHandler extends BaseAudioHandler
    with ChangeNotifier, AndroidCatalogHandler
    implements
        QueuePlayer,
        RestorablePlayer,
        PagedPlayer,
        VolumePlayer,
        ReplayGainPlayer {
  PlaybackHandler(
    this._audio,
    this._resolve, {
    StreamHeaders? headers,
    this.prepareAhead,
    this.offlineFile,
    this.createDeck,
  }) : _headers = headers {
    // just_audio emits synchronously. Calling stop() or pause() inside its
    // completion callback writes to that same stream while it is firing.
    // Leave the dispatch first, and drop events superseded by a user action.
    _listen();
    _positions.onListen = _syncTicker;
    _positions.onCancel = _syncTicker;
  }

  void _listen() {
    _runClock = null;
    _audio.playerEventStream.listen((event) {
      if (!_attached) return;
      final generation = _generation;
      scheduleMicrotask(() {
        if (generation == _generation) _onEvent(event);
      });
    });
  }

  AudioPlayer _audio;
  final AudioPlayer Function()? createDeck;
  int _seconds = 0;
  int get crossfade => _seconds;
  Timer? _mixTimer;
  AudioPlayer? _incoming;
  double _blend = 0;
  Uri? _localUri;
  WaveEq? _wave;
  List<int> get bands => _wave?.bands ?? const [0, 0, 0];
  String? get wavePath {
    final song = current;
    if (!_loaded ||
        song == null ||
        song.runtimeType != Track ||
        song.source != MusicSource.local ||
        _localUri == null ||
        sleepAfterTrack ||
        _state != AudioProcessingState.ready) {
      return null;
    }
    return offlineFile?.call(song);
  }

  Future<void> applyBands(String path, List<int> values) async {
    if (wavePath != path) return;
    final generation = _generation, slot = index;
    final source = await WaveEq.inspect(File(path));
    if (source == null ||
        generation != _generation ||
        slot != index ||
        wavePath != path) {
      return;
    }
    source.setBands(values);
    await _load(index, position, playWhenReady: playing, wave: source);
  }

  void setCrossfade(int seconds) {
    if (seconds < 0 ||
        seconds > 10 ||
        createDeck == null ||
        _seconds == seconds) {
      return;
    }
    _cancelMix();
    _seconds = seconds;
    if (seconds > 0) _endRun();
    _scheduleMix();
    notifyListeners();
  }

  double _beforeMute = 1;
  late double _userVolume = _audio.volume;
  final _volumeChanges = StreamController<double>.broadcast();
  bool _replayGainEnabled = false;
  double _factor = 1;
  late Future<void> _volumeWrites = Future.value();

  @override
  bool get replayGainEnabled => _replayGainEnabled;

  @override
  Future<void> setReplayGainEnabled(bool enabled) async {
    if (_replayGainEnabled == enabled) return;
    _replayGainEnabled = enabled;
    if (enabled) _endRun();
    final update = _applyGain();
    _scheduleMix();
    notifyListeners();
    await update;
  }

  Future<void> _applyGain() {
    final tag = replayGainEnabled ? current?.replayGain : null;
    var factor = 1.0;
    if (tag != null) {
      // Bound boosts even for misleading tags, and respect a reported peak.
      factor = math.pow(10, math.min(6.0, tag.decibels) / 20).toDouble();
      if (tag.peak case final peak?) factor = math.min(factor, 1 / peak);
    }
    if (factor == _factor) return _volumeWrites;
    _factor = factor;
    return _writeVolume();
  }

  // Serialize native writes so late gain changes can't undo a mute or skip.
  Future<void> _writeVolume() {
    final write = _volumeWrites.then((_) async {
      final level = (volume * _factor).clamp(0.0, 1.0) * _envelope;
      await Future.wait([
        _audio.setVolume(level * (1 - _blend)),
        if (_incoming case final deck?) deck.setVolume(level * _blend),
      ]);
    });
    _volumeWrites = write.catchError((Object _) {});
    return write;
  }

  @override
  double get volume => _userVolume;
  @override
  Stream<double> get volumeStream => _volumeChanges.stream;
  @override
  Future<void> setVolume(double value) async {
    if (!value.isFinite) return;
    final level = value.clamp(0.0, 1.0);
    if (level == volume) return;
    if (level == 0 && volume > 0) _beforeMute = volume;
    _userVolume = level;
    _volumeChanges.add(level);
    await _writeVolume();
  }

  @override
  Future<void> toggleMute() => setVolume(volume == 0 ? _beforeMute : 0);

  final StreamHeaders? _headers;
  ProtectedAudio? _protected;
  Completer<Duration?>? _streamError;

  AudioSource _source(Track track, Uri uri) {
    final headers = _headers?.call(track, uri) ?? const <String, String>{};
    // Navidrome signs the query rather than sending an Authorization header.
    final signed =
        track.source == MusicSource.subsonic && uri.isScheme('https');
    if (!signed && headers.isEmpty) return AudioSource.uri(uri);
    return _protected = ProtectedAudio(uri, headers);
  }

  Future<Duration?> _setSource(AudioSource source) {
    final load = _audio.setAudioSource(
      source,
      initialPosition: _loadingPosition,
    );
    if (source is! ProtectedAudio) return load;
    // A decoder error can arrive while the native load is still pending.
    // Whichever settles first owns the retry; late failures are consumed.
    final signal = _streamError = Completer<Duration?>();
    return Future.any([load, signal.future]).whenComplete(() {
      if (identical(_streamError, signal)) _streamError = null;
    });
  }

  final String? Function(Track)? offlineFile;
  int? _runStart;
  int _runLength = 0;
  PlaybackEvent? _runClock;

  // AVQueuePlayer can announce a new index before just_audio updates its
  // clock. Keep the original owner across repeated metadata/buffer events.
  bool _inheritsRunClock(PlaybackEvent event) {
    final clock = _runClock;
    return clock != null &&
        clock.currentIndex != event.currentIndex &&
        clock.updateTime == event.updateTime &&
        clock.updatePosition == event.updatePosition;
  }

  // The cache index may have changed since this decoder loaded its files.
  Uri? _loadedFileUri(int offset) {
    final source = _audio.audioSources.elementAtOrNull(offset);
    if (source is! UriAudioSource || !source.uri.isScheme('file')) return null;
    return source.uri;
  }

  List<AudioSource> _offlineRun(Uri uri) {
    final path = offlineFile;
    if (path == null ||
        _seconds > 0 ||
        !uri.isScheme('file') ||
        _tail != null ||
        repeat == RepeatMode.one ||
        repeat == RepeatMode.shuffle ||
        replayGainEnabled ||
        sleepAfterTrack ||
        index + 1 >= tracks.length) {
      return const [];
    }
    final sources = <AudioSource>[];
    for (final song in tracks.skip(index).take(48)) {
      // Car integrations use session-bound Track subclasses. Always route
      // those through the catalog resolver at the time of selection.
      if (song.runtimeType != Track) break;
      final file = path(song);
      if (file == null || (sources.isEmpty && Uri.file(file) != uri)) break;
      sources.add(AudioSource.file(file));
    }
    return sources;
  }

  void _endRun() {
    _cancelMix();
    final start = _runStart;
    if (start == null) return;
    _runStart = null;
    final remaining = index - start + 1;
    if (remaining >= _runLength) return;
    // Trim future items without stopping the current decoder. If the queue
    // is still loading, invalidate that load before it can start playing.
    if (!_loaded || remaining < 1) {
      unawaited(
        _load(index, position, playWhenReady: playing, resumeAfterError: true),
      );
      return;
    }
    unawaited(
      _guard(() => _audio.removeAudioSourceRange(remaining, _runLength)),
    );
  }

  void _releaseStream() {
    _cancelMix();
    _localUri = null;
    _wave?.revoke();
    _wave = null;
    _cancelFade();
    _runStart = null;
    _runClock = null;
    _streamError?.complete();
    _streamError = null;
    _protected?.close();
    _protected = null;
  }

  final Future<Playable> Function(Track) _resolve;
  // Synchronous so an automatic transition can't replace the outgoing item
  // before its final checkpoint. This is independent of slider subscriptions.
  void Function(PlaybackUpdate)? onUpdate;
  final _positions = StreamController<Duration>.broadcast();
  Timer? _ticker;

  // Read the native playback clock only while a visible slider needs it.
  void _syncTicker() {
    if (_positions.hasListener &&
        playing &&
        _state == AudioProcessingState.ready) {
      _ticker ??= Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => _recordPosition(),
      );
    } else {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  AudioProcessingState _state = AudioProcessingState.idle;
  int _generation = 0;
  int _pauseVersion = 0;
  bool _attached = false;
  Future<void> Function()? _resumeAfterInterruption;
  Duration _loadingPosition = Duration.zero;
  Duration _checkpoint = Duration.zero;

  // Some decoders reset their clock before publishing an error. Reuse normal
  // player events and visible slider ticks rather than polling in background.
  void _recordPosition() {
    _checkpoint = position;
    if (_positions.hasListener) _positions.add(_checkpoint);
  }

  /// Pause for calls, navigation prompts, or another app's audio focus.
  /// Resume only when this handler was playing before the interruption.
  Future<void> onInterruption(AudioInterruptionEvent event) async {
    if (event.begin) {
      if (playing) _resumeAfterInterruption = _fadingOut ? null : play;
      // Even when paused, invalidate a pending lock-screen skip's autoplay.
      await _pause();
    } else {
      final resume = _resumeAfterInterruption;
      _resumeAfterInterruption = null;
      // On iOS an unknown end event means the OS did not request a resume.
      if (event.type != AudioInterruptionType.unknown) await resume?.call();
    }
  }

  /// A wired or Bluetooth output disappearing must not leave playback running.
  Future<void> onBecomingNoisy() => pause();

  @override
  List<Track> tracks = const [];
  @override
  int index = -1;
  @override
  Track? get current => index < 0 ? null : tracks[index];
  @override
  bool playing = false;
  @override
  bool get busy =>
      _state == AudioProcessingState.loading ||
      _state == AudioProcessingState.buffering;
  @override
  Duration? duration;
  @override
  Duration get position {
    if (_state == AudioProcessingState.loading) return _loadingPosition;
    if (_state == AudioProcessingState.error) return _checkpoint;
    if (!_loaded) return Duration.zero;
    if (_runClock != null &&
        _inheritsRunClock(_audio.playerEvent.playbackEvent)) {
      return Duration.zero;
    }
    return _audio.position;
  }

  @override
  late final positionStream = _positions.stream.distinct();
  @override
  RepeatMode repeat = RepeatMode.off;
  ShuffleOrder? _shuffle;
  ShuffleSnapshot? get shuffleSnapshot => _shuffle?.snapshot;
  final Duration? prepareAhead;
  final _upcoming = Upcoming();
  SongPages? _tail;
  Future<void>? _expanding;
  bool _retryPage = false;

  @override
  bool get hasQueueTail => _tail?.hasMore ?? false;

  Timer? _sleepTimer;
  @override
  DateTime? sleepDeadline;
  @override
  bool sleepAfterTrack = false;

  void _clearSleep() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    sleepDeadline = null;
    sleepAfterTrack = false;
  }

  @override
  void setSleepTimer({Duration? duration, bool afterTrack = false}) {
    _clearSleep();
    if (current != null) {
      if (afterTrack) {
        _endRun();
        sleepAfterTrack = true;
        _upcoming.clear();
      } else if (duration != null && duration > Duration.zero) {
        sleepDeadline = DateTime.now().add(duration);
        _sleepTimer = Timer(duration, () {
          _clearSleep();
          unawaited(pause());
          notifyListeners();
        });
      }
    }
    _planUpcoming();
    _scheduleMix();
    notifyListeners();
  }

  @override
  String? get error => _legacyMessage ?? _issue?.message;
  PlaybackIssue? _issue;
  String? _legacyMessage;

  void _clearError() {
    _issue = null;
    _legacyMessage = null;
  }

  bool get _loaded => _attached && _state != AudioProcessingState.loading;

  @override
  Future<void> start(
    List<Track> tracks,
    int index, {
    Duration initialPosition = Duration.zero,
    RepeatMode? initialRepeat,
  }) => _start(tracks, index, initialPosition, initialRepeat);

  @override
  Future<void> startPaged(SongPages pages, int index) => _start(
    pages.songs,
    index,
    Duration.zero,
    null,
    tail: pages.continuation(),
  );

  @override
  Future<void> restore(PlaybackBookmark saved) => _start(
    saved.tracks,
    saved.index,
    saved.position,
    saved.repeat,
    shuffle: saved.shuffle,
  );

  Future<void> _start(
    List<Track> tracks,
    int index,
    Duration position,
    RepeatMode? mode, {
    SongPages? tail,
    ShuffleSnapshot? shuffle,
  }) async {
    if (index < 0 || index >= tracks.length) return;
    if (mode != null) repeat = mode;
    _tail = tail;
    _expanding = null;
    _shuffle = shuffle == null
        ? null
        : ShuffleOrder.restore(tracks.length, shuffle);
    _replaceTracks(tracks);
    await _load(index, position);
  }

  String? _androidTrackLabel;

  /// Refresh sanitized labels without replacing the queue, its controller
  /// IDs, or the live playback position when the app language changes.
  void updateAndroidTrackLabel(String label) {
    if (_androidTrackLabel == label) return;
    _androidTrackLabel = label;
    if (tracks.isEmpty) return;
    final previous = queue.value;
    queue.add([
      for (final (i, track) in tracks.indexed)
        androidQueueItem(track, id: previous[i].id, fallback: label),
    ]);
    if (current != null) {
      mediaItem.add(queue.value[index].copyWith(duration: duration));
    }
  }

  void _replaceTracks(List<Track> tracks) {
    this.tracks = List.unmodifiable(tracks);
    queue.add([
      for (final track in tracks)
        // CarPlay and Android Auto also see the system queue, not just the
        // browse channel. Never publish a path or account-scoped source ID.
        if (_androidTrackLabel != null || Platform.isAndroid || Platform.isIOS)
          androidQueueItem(track, fallback: _androidTrackLabel ?? '歌曲')
        else
          MediaItem(
            id: track.key,
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration: track.duration,
          ),
    ]);
  }

  @override
  Future<void> enqueue(Track song, {bool next = false}) async {
    if (current == null) return start([song], 0);
    final slot = next ? index + 1 : tracks.length;
    _shuffle?.edit((i) => i >= slot ? i + 1 : i, added: [slot], next: next);
    _endRun();
    _replaceTracks(tracks.toList()..insert(slot, song));
    _publish(itemChanged: true);
  }

  @override
  int? get nextQueueIndex {
    if (tracks.length < 2 || (hasQueueTail && _atBoundary)) return null;
    if (repeat == RepeatMode.shuffle) return _shuffle?.upcoming;
    return _canSkip(1) ? (index + 1) % tracks.length : null;
  }

  @override
  void moveNext(int slot) {
    if (slot < 0 ||
        slot >= tracks.length ||
        slot == index ||
        slot == nextQueueIndex) {
      return;
    }
    final shuffle = _shuffle;
    if (shuffle != null) {
      // Only change the traversal order. The visible and system queues stay put.
      shuffle.moveNext(slot);
      _publish();
      return;
    }
    // Removing an earlier occurrence shifts the current item one slot left.
    move(slot, slot < index ? index : index + 1);
  }

  @override
  void move(int from, int to) {
    if (from == to ||
        from < 0 ||
        to < 0 ||
        from >= tracks.length ||
        to >= tracks.length) {
      return;
    }
    int remap(int i) {
      if (i == from) return to;
      if (from < i && i <= to) return i - 1;
      if (to <= i && i < from) return i + 1;
      return i;
    }

    final updated = tracks.toList();
    updated.insert(to, updated.removeAt(from));
    _shuffle?.edit(remap);
    _endRun();
    index = remap(index);
    _replaceTracks(updated);
    _publish(itemChanged: true);
  }

  @override
  Future<void> removeAt(int slot) async {
    if (slot < 0 || slot >= tracks.length) return;
    if (tracks.length == 1) return stop();
    final updated = tracks.toList()..removeAt(slot);
    int remap(int i) => i == slot ? -1 : (i > slot ? i - 1 : i);
    if (slot == index) {
      final next = _shuffle?.move(1);
      _shuffle?.edit(remap);
      _replaceTracks(updated);
      return _load(
        next == null ? slot.clamp(0, updated.length - 1) : remap(next),
        Duration.zero,
        playWhenReady: playing,
      );
    }
    _endRun();
    _shuffle?.edit(remap);
    index = remap(index);
    _replaceTracks(updated);
    _publish(itemChanged: true);
  }

  // A list may scroll or refresh independently while an old queue plays.
  // Never attach late results to a different queue or a different account.
  Future<void> _expand() {
    final tail = _tail;
    if (tail == null || !tail.hasMore) return Future.value();
    return _expanding ??= tail
        .takeNext()
        .then((batch) {
          if (!identical(tail, _tail)) return;
          if (batch.isNotEmpty) {
            _shuffle?.edit(
              (i) => i,
              added: List.generate(batch.length, (i) => tracks.length + i)
                ..shuffle(),
            );
            _replaceTracks([...tracks, ...batch]);
          }
          _publish();
        })
        .whenComplete(() {
          if (identical(tail, _tail)) _expanding = null;
        });
  }

  bool get _atBoundary => _shuffle?.atRoundEnd ?? (index == tracks.length - 1);

  void _planUpcoming() {
    final ahead = prepareAhead;
    final end = duration;
    if (ahead == null ||
        !playing ||
        sleepAfterTrack ||
        _state != AudioProcessingState.ready ||
        end == null ||
        repeat == RepeatMode.one) {
      _upcoming.clear();
      return;
    }
    final next = nextQueueIndex;
    if (next == null || tracks[next].offlineAvailable) {
      _upcoming.clear();
      return;
    }
    _upcoming.schedule(tracks[next], end - position - ahead, _resolve);
  }

  @override
  Future<void> skipToQueueItem(int index) {
    if (index < 0 || index >= tracks.length) return Future.value();
    // An explicit new selection starts a round; retrying the same song does not.
    if (index != this.index) _shuffle = null;
    return _load(index, Duration.zero);
  }

  Duration _resumePosition(Duration position, Duration? end) =>
      position.isNegative || (end != null && position >= end)
      ? Duration.zero
      : position;

  Future<void> _load(
    int index,
    Duration initialPosition, {
    bool playWhenReady = true,
    int? automaticSkips,
    bool retry = false,
    bool resumeAfterError = false,
    WaveEq? wave,
  }) async {
    if (index < 0 || index >= tracks.length) return;
    cancelPendingAndroidPlay();
    final generation = ++_generation;
    final clock = const bool.fromEnvironment('OPENM_AUDIO_TIMINGS')
        ? (Stopwatch()..start())
        : null;
    _releaseStream();
    final track = tracks[index];
    final prepared = automaticSkips != null ? _upcoming.take(track) : null;
    _upcoming.clear();
    if (sleepAfterTrack && !retry && !resumeAfterError) _clearSleep();
    _retryPage = false;
    this.index = index;
    if (repeat == RepeatMode.shuffle) {
      _shuffle ??= ShuffleOrder(tracks.length, index);
    }
    _resumeAfterInterruption = null;
    _attached = false;
    _state = AudioProcessingState.loading;
    // Playback intent, including while resolving or buffering.
    playing = playWhenReady;
    duration = track.duration;
    _clearError();
    _loadingPosition = _resumePosition(initialPosition, track.duration);
    _positions.add(_loadingPosition);
    _publish(itemChanged: true);

    try {
      // Never put resolution or loading behind another track's pending Future.
      if (generation != _generation) return;
      await _audio.stop();
      if (generation != _generation) return;
      if (replayGainEnabled || _factor != 1) {
        await _applyGain();
        if (generation != _generation) return;
      }
      final cached = prepared == null ? null : await prepared;
      if (generation != _generation) return;
      final playable = wave == null
          ? cached ?? await _resolve(track)
          : (uri: wave.file.uri, duration: track.duration);
      final resolvedUs = clock?.elapsedMicroseconds;
      if (generation != _generation) return;
      _loadingPosition = _resumePosition(_loadingPosition, playable.duration);
      _attached = true;
      _wave = wave;
      final run = resumeAfterError || retry || wave != null
          ? const <AudioSource>[]
          : _offlineRun(playable.uri);
      _localUri = playable.uri.isScheme('file') ? playable.uri : null;
      Duration? length;
      if (run.length > 1) {
        _runStart = this.index;
        _runLength = run.length;
        try {
          length = await _audio.setAudioSources(
            run,
            initialIndex: 0,
            initialPosition: _loadingPosition,
          );
        } catch (_) {
          if (generation != _generation) return;
          return _load(
            this.index,
            _loadingPosition,
            playWhenReady: playing,
            resumeAfterError: true,
          );
        }
      } else {
        length = await _setSource(
          wave != null && wave.bands.any((v) => v != 0)
              ? wave
              : _source(track, playable.uri),
        );
      }
      if (generation != _generation) return;
      // A successful load result may race an already published error.
      final failure = _protected?.failure;
      if (failure != null &&
          _audio.playerEvent.playbackEvent.errorCode != null) {
        throw failure;
      }
      duration = length ?? playable.duration ?? track.duration;
      // Decoder readiness is not the first audible sample or a gap measurement.
      if (clock != null) {
        Timeline.instantSync(
          'openm.decoderReady',
          arguments: {
            'source': track.source == MusicSource.local
                ? 'local'
                : playable.uri.isScheme('file')
                ? 'cache'
                : 'network',
            'automatic': automaticSkips != null,
            'prepared': cached != null,
            'resolvedUs': resolvedUs,
            'readyUs': clock.elapsedMicroseconds,
          },
        );
      }
      // The decoder can report a shorter duration than the saved metadata.
      if (length != null &&
          _loadingPosition > Duration.zero &&
          _loadingPosition >= length) {
        await _audio.seek(Duration.zero);
        if (generation != _generation) return;
      }
      _state = AudioProcessingState.ready;
      if (_runStart != null) _runClock = _audio.playerEvent.playbackEvent;
      _recordPosition();
      if (playing) _beginPlay();
      _publish(itemChanged: true);
      if (generation == _generation &&
          hasQueueTail &&
          !sleepAfterTrack &&
          repeat != RepeatMode.one &&
          (_shuffle == null ? this.index >= tracks.length - 2 : _atBoundary)) {
        _expand().ignore();
      }
    } catch (e) {
      if (generation != _generation) return;
      final cause = _protected?.failure ?? e;
      if (!ProtectedAudio.canRetry(cause)) return _fail(cause);
      if (!retry && (playing || _resumeAfterInterruption != null)) {
        _attached = false;
        await Future<void>.delayed(const Duration(milliseconds: 350));
        if (generation != _generation) return;
        Future<void> retryLoad() => _load(
          this.index,
          _loadingPosition,
          automaticSkips: automaticSkips,
          retry: true,
        );
        if (playing) return retryLoad();
        // Defer the one remaining attempt until the OS permits resuming.
        // A regular play() here would replenish the retry budget.
        if (_resumeAfterInterruption != null) {
          return _fail(cause, onResume: retryLoad);
        }
      } else if (retry &&
          playing &&
          automaticSkips != null &&
          automaticSkips > 0 &&
          repeat != RepeatMode.one &&
          !sleepAfterTrack &&
          (!_atBoundary || hasQueueTail)) {
        return _forward(automatic: true, skips: automaticSkips - 1);
      }
      _fail(cause);
    }
  }

  bool _canSkip(int step) {
    if (tracks.isEmpty) return false;
    if (repeat == RepeatMode.shuffle) return tracks.length > 1;
    return repeat == RepeatMode.all ||
        (index + step >= 0 && index + step < tracks.length);
  }

  // Only navigation consumes a shuffle step, never publishing system controls.
  int? _advance(int step, {bool automatic = false}) {
    if (automatic && repeat == RepeatMode.one) return index;
    if (!_canSkip(step)) return null;
    if (repeat == RepeatMode.shuffle) {
      return _shuffle!.move(step);
    }
    return (index + step) % tracks.length;
  }

  @override
  Future<void> skipToNext() => _forward();

  Future<void> _forward({bool automatic = false, int skips = 2}) async {
    if (current == null) return;
    if (!automatic) cancelPendingAndroidPlay();
    final pauseVersion = _pauseVersion;
    if (hasQueueTail &&
        _atBoundary &&
        !(automatic && repeat == RepeatMode.one)) {
      final generation = _generation;
      // A manual selection supersedes the old item before the page arrives.
      if (!automatic) _resumeAfterInterruption = null;
      if (automatic) {
        final wasLoaded = _loaded;
        _attached = false;
        // At EOF just_audio keeps the playing intent. Release it even when
        // the final server page turns out to be empty.
        if (wasLoaded) unawaited(_guard(_audio.pause));
        _state = AudioProcessingState.loading;
        _loadingPosition = Duration.zero;
        _publish();
      }
      try {
        await _expand();
      } catch (e) {
        if (generation == _generation && _atBoundary) {
          _retryPage = true;
          _fail(e);
          return;
        }
      }
      if (generation != _generation) return;
    }
    final next = _advance(1, automatic: automatic);
    if (next != null) {
      return _load(
        next,
        Duration.zero,
        playWhenReady: playing || (!automatic && pauseVersion == _pauseVersion),
        automaticSkips: automatic ? skips : null,
      );
    }
    if (automatic || _retryPage) {
      _resumeAfterInterruption = null;
      _retryPage = false;
      _clearError();
      _state = AudioProcessingState.completed;
      if (playing) {
        await pause();
      } else {
        _publish();
      }
    }
  }

  @override
  Future<void> skipToPrevious() => _load(_advance(-1) ?? -1, Duration.zero);

  @override
  Future<void> toggle() => playing ? pause() : play();

  Stream<int?>? get effectSessions =>
      Platform.isAndroid ? _audio.androidAudioSessionIdStream : null;
  int? get effectSession =>
      Platform.isAndroid ? _audio.androidAudioSessionId : null;
  bool _smooth = false;
  bool get smooth => _smooth;
  double _envelope = 1;
  Object? _fade;
  bool _fadingOut = false;

  void setSmooth(bool enabled) {
    if (_smooth == enabled) return;
    _smooth = enabled;
    if (!enabled) {
      if (_fadingOut) unawaited(pause());
      _cancelFade();
    }
    notifyListeners();
  }

  void _cancelFade() {
    if (_fade == null) return;
    _fade = null;
    _fadingOut = false;
    if (_envelope != 1) {
      _envelope = 1;
      _writeVolume().ignore();
    }
    // A manual fade suspends overlap. Resume from the decoder's current clock.
    if (playing) _scheduleMix();
  }

  Future<void> _manualToggle() async {
    _cancelMix();
    if (_fade != null) {
      if (!_fadingOut && playing) return pause();
      _cancelFade();
      return;
    }
    if (!_smooth ||
        volume == 0 ||
        !_loaded ||
        _state != AudioProcessingState.ready) {
      return toggle();
    }
    final token = _fade = Object();
    final out = _fadingOut = playing;
    try {
      if (!out) {
        _envelope = 0;
        await _writeVolume();
        if (_fade != token) return;
        await play();
      }
      for (var step = 1; step <= 8 && _fade == token; step++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        if (_fade != token) return;
        _envelope = out ? 1 - step / 8 : step / 8;
        await _writeVolume();
      }
    } catch (_) {
      // A backend without volume control must still honor the command.
      if (_fade == token && !out && !playing) await play();
    } finally {
      if (_fade == token) {
        if (out) await pause();
        if (_fade == token) _cancelFade();
      }
    }
  }

  @override
  Future<void> play() async {
    _resumeAfterInterruption = null;
    if (_fadingOut) _cancelFade();
    if (current != null) cancelPendingAndroidPlay();
    if (current == null || playing) return;
    if (_retryPage) return _forward();
    if (error != null) return _load(index, _checkpoint, resumeAfterError: true);
    if (_state == AudioProcessingState.completed) {
      return skipToQueueItem(index);
    }
    playing = true;
    if (_loaded) {
      ++_generation;
      _beginPlay();
    }
    _publish();
  }

  void _beginPlay() {
    // play() completes on pause/end, not when playback starts.
    unawaited(_guard(_audio.play));
  }

  @override
  Future<void> pause() {
    // An explicit pause also cancels a pending auto-resume when already paused.
    _resumeAfterInterruption = null;
    return _pause();
  }

  Future<void> _pause() async {
    cancelPendingAndroidPlay();
    _cancelMix();
    ++_pauseVersion;
    if (!playing) _cancelFade();
    if (!playing) return;
    playing = false;
    // Invalidate the previous play Future, but not a pending source load.
    Future<void>? paused;
    if (_loaded) {
      ++_generation;
      paused = _guard(_audio.pause);
    }
    _cancelFade();
    _publish();
    await paused;
  }

  // Android forwards these headset and car commands even without separate
  // notification buttons. Use the decoder clock and the same bounds as seek.
  static const seekInterval = Duration(seconds: 10);

  @override
  Future<void> fastForward() => seek(position + seekInterval);

  @override
  Future<void> rewind() => seek(position - seekInterval);

  @override
  Future<void> seek(Duration position) async {
    _cancelMix();
    if (!_loaded) return;
    final end = duration;
    if (position.isNegative) position = Duration.zero;
    if (end != null && position > end) position = end;
    final generation = _generation;
    await _guard(() => _audio.seek(position));
    if (generation == _generation) {
      _checkpoint = position;
      _upcoming.clear();
      _planUpcoming();
      _scheduleMix();
      _broadcastState();
    }
  }

  Future<void> _guard(Future<void> Function() command) async {
    final generation = _generation;
    try {
      await command();
    } catch (e) {
      if (generation == _generation) _fail(e);
    }
  }

  void _onEvent(PlayerEvent event) {
    // Ignore queued events from the previous source, including completion.
    if (!_attached || !identical(event, _audio.playerEvent)) return;
    final playback = event.playbackEvent;
    // just_audio can copy the old error code into its initial loading event.
    if (!_loaded && playback.processingState == ProcessingState.loading) return;
    if (playback.errorCode != null) {
      final failure = _protected?.failure;
      if (!_loaded && failure != null) {
        _streamError?.completeError(failure);
        _streamError = null;
        return;
      }
      _fail(null);
      return;
    }
    // Enforce pause without discarding an index change in the same event.
    if (!playing && event.playing) unawaited(_guard(_audio.pause));
    if (!_loaded) return;
    final start = _runStart;
    final offset = playback.currentIndex;
    var advanced = false;
    if (start != null && offset != null) {
      if (offset < 0 || offset >= _runLength || start + offset < index) return;
      if (!_inheritsRunClock(playback)) _runClock = playback;
      if (start + offset > index) {
        _resumeAfterInterruption = null;
        _cancelFade();
        onUpdate?.call(PlaybackUpdate.finished);
        index = start + offset;
        _localUri = _loadedFileUri(offset);
        duration = current!.duration;
        advanced = true;
      }
    }
    _recordPosition();
    final state = switch (playback.processingState) {
      ProcessingState.completed => AudioProcessingState.completed,
      ProcessingState.buffering ||
      ProcessingState.loading => AudioProcessingState.buffering,
      ProcessingState.ready => AudioProcessingState.ready,
      ProcessingState.idle => AudioProcessingState.idle,
    };
    if (state == AudioProcessingState.completed) {
      _resumeAfterInterruption = null;
    }
    if (state == AudioProcessingState.completed && _state != state && playing) {
      if (_promote()) return;
      onUpdate?.call(PlaybackUpdate.finished);
      if (sleepAfterTrack) {
        _clearSleep();
        _state = state;
        unawaited(pause());
      } else {
        unawaited(_forward(automatic: true));
      }
      return;
    }
    final length = playback.duration ?? duration;
    final itemChanged = advanced || length != duration;
    final stillPlaying = playing && event.playing;
    if (state == _state && playing == stillPlaying && !itemChanged) return;
    _state = state;
    playing = stillPlaying;
    duration = length;
    _publish(itemChanged: itemChanged);
  }

  void _fail(Object? cause, {Future<void> Function()? onResume}) {
    final clock = position;
    final reset = _loaded && clock == Duration.zero;
    _checkpoint = _retryPage
        ? Duration.zero
        : _resumePosition(reset ? _checkpoint : clock, duration);
    ++_generation;
    _resumeAfterInterruption = onResume;
    _attached = false;
    playing = false;
    _state = AudioProcessingState.error;
    // Never forward exception text, even if it looks like harmless prose.
    _issue =
        (_retryPage ? null : _protected?.issue) ??
        ProtectedAudio.classify(cause);
    _legacyMessage = null;
    if (_issue == PlaybackIssue.unknown && cause is MusicError) {
      switch (cause.message) {
        case '暂无音源':
        case '音源暂不可用':
          _issue = PlaybackIssue.unavailable;
          _legacyMessage = cause.message;
        case '连接超时':
          _issue = PlaybackIssue.timeout;
        case '身份验证失败':
          _issue = PlaybackIssue.access;
          _legacyMessage = cause.message;
      }
    }
    _releaseStream();
    _audio.stop().ignore();
    _positions.add(_checkpoint);
    _publish();
  }

  @override
  Future<void> stop() {
    onUpdate?.call(PlaybackUpdate.cleared);
    return _stop();
  }

  @override
  Future<void> onNotificationDeleted() => endSession();

  Future<void> endSession() {
    // Leaving a service releases audio, not the offline bookmark.
    onUpdate?.call(PlaybackUpdate.state);
    return _stop();
  }

  Future<void> _stop() async {
    cancelPendingAndroidPlay();
    final generation = ++_generation;
    _releaseStream();
    _resumeAfterInterruption = null;
    _checkpoint = Duration.zero;
    _attached = false;
    _state = AudioProcessingState.idle;
    _clearSleep();
    _tail = null;
    _expanding = null;
    _retryPage = false;
    tracks = const [];
    _shuffle = null;
    index = -1;
    playing = false;
    duration = null;
    _clearError();
    queue.add(const []);
    _positions.add(Duration.zero);
    final stopped = _guard(_audio.stop);
    _publish(itemChanged: true);
    await stopped;
    if (generation == _generation && _factor != 1) await _guard(_applyGain);
    if (generation == _generation) await _guard(_audio.clearAudioSources);
  }

  @override
  Future<void> cycleRepeat() async {
    _setMode(RepeatMode.values[(repeat.index + 1) % RepeatMode.values.length]);
  }

  /// Applies the user's preferred repeat mode before a queue starts.
  void applyDefaultRepeat(RepeatMode mode) {
    if (current == null) _setMode(mode);
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    _setMode(switch (repeatMode) {
      AudioServiceRepeatMode.none => RepeatMode.off,
      AudioServiceRepeatMode.one => RepeatMode.one,
      _ => RepeatMode.all,
    });
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    if (shuffleMode != AudioServiceShuffleMode.none) {
      _setMode(RepeatMode.shuffle);
    } else if (repeat == RepeatMode.shuffle) {
      _setMode(RepeatMode.off);
    }
  }

  void _setMode(RepeatMode mode) {
    if (mode == repeat) return;
    repeat = mode;
    if (mode == RepeatMode.one || mode == RepeatMode.shuffle) _endRun();
    _shuffle = mode == RepeatMode.shuffle && current != null
        ? ShuffleOrder(tracks.length, index)
        : null;
    _publish();
  }

  void _publish({bool itemChanged = false}) {
    _syncTicker();
    _scheduleMix();
    _planUpcoming();
    if (itemChanged) {
      mediaItem.add(
        current == null
            ? null
            : queue.value[index].copyWith(duration: duration),
      );
    }
    _broadcastState();
    notifyListeners();
  }

  void _broadcastState() {
    final controls = <MediaControl>[
      if (_canSkip(-1)) MediaControl.skipToPrevious,
      if (current != null) playing ? MediaControl.pause : MediaControl.play,
      if (_canSkip(1) || hasQueueTail) MediaControl.skipToNext,
      if (current != null) MediaControl.stop,
    ];
    playbackState.add(
      PlaybackState(
        processingState: _state,
        playing: playing,
        controls: controls,
        androidCompactActionIndices: [
          for (var i = 0; i < controls.length - 1; i++) i,
        ],
        systemActions: {
          if (androidCatalog != null || Platform.isAndroid) ...{
            MediaAction.playFromMediaId,
            MediaAction.playFromSearch,
            if (_loaded) MediaAction.fastForward,
            if (_loaded) MediaAction.rewind,
          },
          if (_loaded) MediaAction.seek,
          if (current != null) ...{
            MediaAction.playPause,
            MediaAction.skipToQueueItem,
            MediaAction.setRepeatMode,
            MediaAction.setShuffleMode,
          },
        },
        updatePosition: position,
        bufferedPosition: _loaded
            ? _audio.playerEvent.playbackEvent.bufferedPosition
            : Duration.zero,
        queueIndex: current == null ? null : index,
        repeatMode: switch (repeat) {
          RepeatMode.off || RepeatMode.shuffle => AudioServiceRepeatMode.none,
          RepeatMode.all => AudioServiceRepeatMode.all,
          RepeatMode.one => AudioServiceRepeatMode.one,
        },
        shuffleMode: repeat == RepeatMode.shuffle
            ? AudioServiceShuffleMode.all
            : AudioServiceShuffleMode.none,
        errorCode: error == null ? null : 1,
        errorMessage: error,
      ),
    );
    onUpdate?.call(PlaybackUpdate.state);
  }
}
