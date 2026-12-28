import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/widgets.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/library.dart';
import '../core/online_history.dart';
import 'src/handler.dart';

/// App-scoped, like the audio service. No subscription to the slider clock.
class PlaybackHistory with WidgetsBindingObserver {
  PlaybackHistory(this._player, this._library, {this.currentHistory}) {
    WidgetsBinding.instance.addObserver(this);
    _player.onUpdate = _onUpdate;
  }

  final OnlineHistory? Function()? currentHistory;
  final PlaybackHandler _player;
  final Library _library;
  Timer? _timer;
  String? _marked;
  bool _hasPlayed = false;

  void _onUpdate(PlaybackUpdate update) {
    if (_player.current == null || update == PlaybackUpdate.cleared) {
      _marked = null;
      _hasPlayed = false;
    }
    if (update == PlaybackUpdate.cleared) {
      _timer?.cancel();
      _timer = null;
      final active = currentHistory?.call();
      final track = _player.current;
      if (track == null) return;
      if (active != null && active.accepts(track)) _write(active.clearResume);
      if (_library.hasOfflineCopy(track)) _write(_library.clearPlayback);
      return;
    }
    final state = _player.playbackState.value;
    // Native queues can advance to a different occurrence (even the same
    // song) directly in buffering, without an intervening load notification.
    final active =
        state.playing && state.processingState == AudioProcessingState.ready;
    if (update == PlaybackUpdate.finished ||
        state.processingState == AudioProcessingState.loading) {
      _hasPlayed = false;
    } else if (active) {
      _hasPlayed = true;
    }
    if (active) {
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
    final buffering = _hasPlayed && state == AudioProcessingState.buffering;
    if (track == null ||
        (!ended && !buffering && state != AudioProcessingState.ready)) {
      return;
    }
    final online = currentHistory?.call();
    final position = ended ? Duration.zero : _player.position;
    _write(() {
      if (_player.playing && !ended && !buffering && _marked != track.key) {
        online?.markPlayed(track);
        _library.markPlayed(track);
        _marked = track.key;
      }
      online?.resume.save(
        _player.tracks,
        _player.index,
        position,
        _player.repeat,
        shuffle: _player.shuffleSnapshot,
      );
      _library.savePlayback(
        _player.tracks,
        _player.index,
        position,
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
