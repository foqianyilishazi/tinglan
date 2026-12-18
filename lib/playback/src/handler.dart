import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../../core/track.dart';
import 'protected_audio.dart';

enum PlaybackUpdate { state, finished, cleared }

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

/// The queue belongs to the handler. Only the selected URI reaches just_audio.
final class PlaybackHandler extends BaseAudioHandler
    with ChangeNotifier
    implements Player {
  PlaybackHandler(this._audio, this._resolve, {StreamHeaders? headers})
    : _headers = headers {
    // just_audio emits synchronously. Calling stop() or pause() inside its
    // completion callback writes to that same stream while it is firing.
    // Leave the dispatch first, and drop events superseded by a user action.
    _audio.playerEventStream.listen((event) {
      if (!_attached) return;
      final generation = _generation;
      scheduleMicrotask(() {
        if (generation == _generation) _onEvent(event);
      });
    });
    _positions.onListen = _syncTicker;
    _positions.onCancel = _syncTicker;
  }

  final AudioPlayer _audio;
  final StreamHeaders? _headers;
  ProtectedAudio? _protected;

  AudioSource _source(Track track, Uri uri) {
    final headers = _headers?.call(track, uri);
    if (headers == null || headers.isEmpty) return AudioSource.uri(uri);
    return _protected = ProtectedAudio(uri, headers);
  }

  void _releaseStream() {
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
        (_) => _positions.add(position),
      );
    } else {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  AudioProcessingState _state = AudioProcessingState.idle;
  int _generation = 0;
  bool _attached = false;
  bool _resumeAfterInterruption = false;
  Duration _loadingPosition = Duration.zero;

  /// Pause for calls, navigation prompts, or another app's audio focus.
  /// Resume only when this handler was playing before the interruption.
  Future<void> onInterruption(AudioInterruptionEvent event) async {
    if (event.begin) {
      _resumeAfterInterruption = playing;
      if (playing) await _pause();
    } else if (_resumeAfterInterruption) {
      _resumeAfterInterruption = false;
      // On iOS an unknown end event means the OS did not request a resume.
      if (event.type != AudioInterruptionType.unknown) await play();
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
    return _loaded ? _audio.position : Duration.zero;
  }

  @override
  late final positionStream = _positions.stream.distinct();
  @override
  RepeatMode repeat = RepeatMode.off;
  _ShuffleOrder? _shuffle;
  @override
  String? error;

  bool get _loaded => _attached && _state != AudioProcessingState.loading;

  @override
  Future<void> start(
    List<Track> tracks,
    int index, {
    Duration initialPosition = Duration.zero,
    RepeatMode? initialRepeat,
  }) async {
    if (index < 0 || index >= tracks.length) return;
    if (initialRepeat != null) repeat = initialRepeat;
    this.tracks = List.unmodifiable(tracks);
    _shuffle = null;
    queue.add([
      for (final track in tracks)
        MediaItem(
          id: track.key,
          title: track.title,
          artist: track.artist,
          album: track.album,
          duration: track.duration,
        ),
    ]);
    await _load(index, initialPosition);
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

  Future<void> _load(int index, Duration initialPosition) async {
    if (index < 0 || index >= tracks.length) return;
    final generation = ++_generation;
    _releaseStream();
    final track = tracks[index];
    this.index = index;
    _resumeAfterInterruption = false;
    _attached = false;
    _state = AudioProcessingState.loading;
    playing = true; // Playback intent, including while resolving or buffering.
    duration = track.duration;
    error = null;
    _loadingPosition = _resumePosition(initialPosition, track.duration);
    _positions.add(_loadingPosition);
    _publish(itemChanged: true);

    try {
      // Never put resolution or loading behind another track's pending Future.
      if (generation != _generation) return;
      await _audio.stop();
      if (generation != _generation) return;
      final playable = await _resolve(track);
      if (generation != _generation) return;
      _loadingPosition = _resumePosition(_loadingPosition, playable.duration);
      _attached = true;
      final length = await _audio.setAudioSource(
        _source(track, playable.uri),
        initialPosition: _loadingPosition,
      );
      if (generation != _generation) return;
      duration = length ?? playable.duration ?? track.duration;
      // The decoder can report a shorter duration than the saved metadata.
      if (length != null &&
          _loadingPosition > Duration.zero &&
          _loadingPosition >= length) {
        await _audio.seek(Duration.zero);
        if (generation != _generation) return;
      }
      _state = AudioProcessingState.ready;
      if (_positions.hasListener) _positions.add(position);
      if (playing) _beginPlay();
      _publish(itemChanged: true);
    } catch (e) {
      if (generation == _generation) _fail(e);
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
      final order = _shuffle ??= _ShuffleOrder(tracks.length, index);
      return order.move(step);
    }
    return (index + step) % tracks.length;
  }

  @override
  Future<void> skipToNext() => _load(_advance(1) ?? -1, Duration.zero);

  @override
  Future<void> skipToPrevious() => _load(_advance(-1) ?? -1, Duration.zero);

  @override
  Future<void> toggle() => playing ? pause() : play();

  @override
  Future<void> play() async {
    _resumeAfterInterruption = false;
    if (current == null || playing) return;
    if (error != null || _state == AudioProcessingState.completed) {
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
    _resumeAfterInterruption = false;
    return _pause();
  }

  Future<void> _pause() async {
    if (!playing) return;
    playing = false;
    // Invalidate the previous play Future, but not a pending source load.
    Future<void>? paused;
    if (_loaded) {
      ++_generation;
      paused = _guard(_audio.pause);
    }
    _publish();
    await paused;
  }

  @override
  Future<void> seek(Duration position) async {
    if (!_loaded) return;
    final end = duration;
    if (position.isNegative) position = Duration.zero;
    if (end != null && position > end) position = end;
    final generation = _generation;
    await _guard(() => _audio.seek(position));
    if (generation == _generation) _broadcastState();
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
      _fail(null);
      return;
    }
    if (!_loaded) return;
    if (_positions.hasListener) _positions.add(position);
    final state = switch (playback.processingState) {
      ProcessingState.completed => AudioProcessingState.completed,
      ProcessingState.buffering ||
      ProcessingState.loading => AudioProcessingState.buffering,
      ProcessingState.ready => AudioProcessingState.ready,
      ProcessingState.idle => AudioProcessingState.idle,
    };
    if (state == AudioProcessingState.completed && _state != state && playing) {
      final next = _advance(1, automatic: true);
      if (next != null) {
        onUpdate?.call(PlaybackUpdate.finished);
        unawaited(_load(next, Duration.zero));
        return;
      }
      _state = state;
      unawaited(pause());
      return;
    }
    final length = playback.duration ?? duration;
    final itemChanged = length != duration;
    if (state == _state && playing == event.playing && !itemChanged) return;
    _state = state;
    playing = event.playing;
    duration = length;
    _publish(itemChanged: itemChanged);
  }

  void _fail(Object? cause) {
    ++_generation;
    _resumeAfterInterruption = false;
    _attached = false;
    playing = false;
    _state = AudioProcessingState.error;
    // Native exceptions may contain signed URLs. Only relay plain Chinese text.
    final message = cause is MusicError ? cause.message.trim() : '';
    final plainText = RegExp(r'^[\u3400-\u9fffA-Za-z0-9 ，。！？、（）【】；：-]{1,100}$');
    final chinese = RegExp(r'[\u3400-\u9fff]');
    error = plainText.hasMatch(message) && chinese.hasMatch(message)
        ? message
        : '播放失败，请重试';
    _audio.stop().ignore();
    _positions.add(Duration.zero);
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
    final generation = ++_generation;
    _releaseStream();
    _resumeAfterInterruption = false;
    _attached = false;
    _state = AudioProcessingState.idle;
    tracks = const [];
    _shuffle = null;
    index = -1;
    playing = false;
    duration = null;
    error = null;
    queue.add(const []);
    _positions.add(Duration.zero);
    final stopped = _guard(_audio.stop);
    _publish(itemChanged: true);
    await stopped;
    if (generation == _generation) await _guard(_audio.clearAudioSources);
  }

  @override
  Future<void> cycleRepeat() async {
    _setMode(RepeatMode.values[(repeat.index + 1) % RepeatMode.values.length]);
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
    _shuffle = null;
    _publish();
  }

  void _publish({bool itemChanged = false}) {
    _syncTicker();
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
      if (_canSkip(1)) MediaControl.skipToNext,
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

/// Shuffle occurrences, not song IDs. Keep at most two rounds so that going
/// back across a boundary and then forward retraces the actual selections.
class _ShuffleOrder {
  _ShuffleOrder(this._count, int current)
    : _indices = List.generate(_count, (i) => i)..shuffle() {
    _indices[_indices.indexOf(current)] = _indices.first;
    _indices.first = current;
  }

  final int _count;
  final List<int> _indices;
  int _cursor = 0;

  int move(int step) {
    if (_cursor + step == _indices.length) {
      final next = _roundAfter(_indices.last);
      if (_indices.length > _count) {
        _indices.removeRange(0, _count);
        _cursor -= _count;
      }
      _indices.addAll(next);
    } else if (_cursor + step < 0) {
      if (_indices.length > _count) _indices.length = _count;
      _indices.insertAll(0, _roundAfter(_indices.first).reversed);
      _cursor += _count;
    }
    _cursor += step;
    return _indices[_cursor];
  }

  List<int> _roundAfter(int previous) {
    final order = List.generate(_count, (i) => i)..shuffle();
    if (order.first == previous) {
      order.first = order.last;
      order.last = previous;
    }
    return order;
  }
}
