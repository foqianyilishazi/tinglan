import 'dart:async';

import '../../core/track.dart';

/// One short-lived resolution per transition. No audio, headers or stream
/// addresses are persisted, and the current decoder remains the only player.
class Upcoming {
  Timer? _timer;
  Track? _track;
  DateTime? _started;
  Future<Playable?>? _pending;

  void clear() {
    _timer?.cancel();
    _timer = null;
    _track = null;
    _started = null;
    _pending = null;
  }

  void schedule(
    Track track,
    Duration delay,
    Future<Playable> Function(Track) resolve,
  ) {
    if (identical(_track, track)) return;
    clear();
    _track = track;
    _timer = Timer(delay, () {
      _started = DateTime.now();
      _pending = _tryResolve(track, resolve);
    });
  }

  Future<Playable?> _tryResolve(
    Track track,
    Future<Playable> Function(Track) resolve,
  ) async {
    try {
      final playable = await resolve(track);
      // A cache file can be removed between preflight and the transition.
      return playable.uri.scheme == 'file' ? null : playable;
    } catch (_) {
      // A speculative failure must never interrupt the current song.
      return null;
    }
  }

  Future<Playable?>? take(Track track) {
    final started = _started;
    final valid =
        identical(track, _track) &&
        started != null &&
        DateTime.now().difference(started) < const Duration(seconds: 20);
    final result = valid ? _pending : null;
    clear();
    return result;
  }
}
