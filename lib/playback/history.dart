import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/widgets.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/library.dart';
import 'src/handler.dart';

/// App-scoped, like the audio service. No subscription to the slider clock.
class PlaybackHistory with WidgetsBindingObserver {
  PlaybackHistory(this._player, this._library) {
    WidgetsBinding.instance.addObserver(this);
    _player.onUpdate = _onUpdate;
  }

  final PlaybackHandler _player;
  final Library _library;
  Timer? _timer;
  String? _marked;

  void _onUpdate(PlaybackUpdate update) {
    if (_player.current == null || update == PlaybackUpdate.cleared) {
      _marked = null;
    }
    if (update == PlaybackUpdate.cleared) {
      _write(_library.clearPlayback);
      return;
    }
    final state = _player.playbackState.value;
    if (state.playing && state.processingState == AudioProcessingState.ready) {
      _timer ??= Timer.periodic(const Duration(seconds: 15), (_) => _save());
    } else {
      _timer?.cancel();
      _timer = null;
    }
    // Includes successful seeks even when the player is paused.
    _save(finished: update == PlaybackUpdate.finished);
  }

  void _save({bool finished = false}) {
    final track = _player.current;
    final state = _player.playbackState.value.processingState;
    final ended = finished || state == AudioProcessingState.completed;
    if (track == null || (!ended && state != AudioProcessingState.ready)) {
      return;
    }
    _write(() {
      if (_player.playing && !ended && _marked != track.key) {
        _library.markPlayed(track);
        _marked = track.key;
      }
      _library.savePlayback(
        _player.tracks,
        _player.index,
        ended ? Duration.zero : _player.position,
        _player.repeat,
        shuffle: _player.shuffleSnapshot,
      );
    });
  }

  void _write(VoidCallback callback) {
    try {
      callback();
    } on SqliteException {
      // A full or read-only disk should not interrupt playback.
      debugPrint('无法保存播放记录，请检查存储空间。');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _save();
  }

  void dispose() {
    _timer?.cancel();
    _player.onUpdate = null;
    WidgetsBinding.instance.removeObserver(this);
  }
}
