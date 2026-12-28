part of 'handler.dart';

extension _Overlap on PlaybackHandler {
  void _cancelMix() {
    _mixTimer?.cancel();
    _mixTimer = null;
    final deck = _incoming;
    _incoming = null;
    if (deck != null) deck.dispose().ignore();
    if (_blend != 0) {
      _blend = 0;
      _writeVolume().ignore();
    }
  }

  void _scheduleMix() {
    if (_seconds == 0) return;
    final length = duration;
    final span = Duration(seconds: _seconds);
    if (!playing ||
        !_loaded ||
        _state != AudioProcessingState.ready ||
        _localUri == null ||
        length == null ||
        length <= span * 2 ||
        sleepAfterTrack ||
        _tail != null ||
        _runStart != null ||
        repeat == RepeatMode.one ||
        repeat == RepeatMode.shuffle ||
        replayGainEnabled ||
        _fade != null ||
        index + 1 >= tracks.length ||
        current.runtimeType != Track ||
        tracks[index + 1].runtimeType != Track) {
      _cancelMix();
      return;
    }
    if (_incoming != null) return;
    _mixTimer?.cancel();
    _mixTimer = Timer(
      length - position - span - const Duration(seconds: 1),
      () {
        _mix(length, span).catchError((Object _) {});
      },
    );
  }

  Future<void> _mix(Duration length, Duration span) async {
    final file = offlineFile;
    if (file == null || _fade != null) return;
    final next = tracks[index + 1];
    final path = file(next);
    final currentPath = _localUri!.toFilePath();
    if (path == null || file(current!) != currentPath) return;
    final deck = _incoming = createDeck!();
    bool active() => identical(deck, _incoming);
    try {
      await deck.setVolume(0);
      if (!active()) return;
      final total =
          await deck.setAudioSource(AudioSource.file(path)) ?? next.duration;
      if (!active()) return;
      if (total == null || total <= span * 2) return _cancelMix();
      final delay = length - position - span;
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      if (!active()) return;
      if (file(current!) != currentPath ||
          file(next) != path ||
          position >= length ||
          _fade != null) {
        return _cancelMix();
      }
      final generation = _generation;
      deck.play().catchError((Object error) {
        if (active()) {
          _cancelMix();
        } else if (_generation == generation + 1 &&
            identical(_audio, deck) &&
            _localUri == Uri.file(path) &&
            playing) {
          _fail(error);
        }
      });
      // Follow the outgoing decoder rather than accumulating timer drift.
      while (active()) {
        final event = deck.playerEvent;
        if (!event.playing ||
            event.playbackEvent.errorCode != null ||
            event.playbackEvent.processingState == ProcessingState.completed) {
          return _cancelMix();
        }
        if (event.playbackEvent.processingState == ProcessingState.ready) {
          _blend =
              (1 - (length - position).inMicroseconds / span.inMicroseconds)
                  .clamp(0.0, 1.0);
          await _writeVolume();
          if (!active() || _blend == 1) return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 32));
      }
    } catch (_) {
      if (active()) _cancelMix();
    }
  }

  bool _promote() {
    final deck = _incoming;
    if (deck == null ||
        !deck.playerEvent.playing ||
        deck.playerEvent.playbackEvent.processingState !=
            ProcessingState.ready ||
        deck.playerEvent.playbackEvent.errorCode != null) {
      return false;
    }
    final old = _audio;
    onUpdate?.call(PlaybackUpdate.finished);
    ++_generation;
    _incoming = null;
    _blend = 0;
    _audio = deck;
    ++index;
    _wave?.revoke();
    _wave = null;
    _localUri = _loadedFileUri(0);
    duration = deck.playerEvent.playbackEvent.duration ?? current!.duration;
    _checkpoint = deck.position;
    _positions.add(_checkpoint);
    _upcoming.clear();
    _listen();
    old.dispose().ignore();
    _writeVolume().ignore();
    _publish(itemChanged: true);
    return true;
  }
}
