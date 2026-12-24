import 'dart:async';
import 'dart:io';

import '../core/gateway.dart';
import '../core/library.dart';
import '../core/track.dart';
import 'cast.dart';
import 'dlna.dart';
import 'lan_audio.dart';
import 'player.dart';

/// A single selection, scoped to the open output panel and current queue item.
class OutputSession {
  OutputSession(this.player, this.db, this.gateway, this.song, this.onEnd)
    : index = player.index {
    player.addListener(_check);
    db.addListener(_check);
    _closing = gateway.closing.listen((_) => stop());
  }
  final Player player;
  final Library db;
  final Gateway gateway;
  final Track song;
  final int index;
  final void Function() onEnd;
  late final StreamSubscription<void> _closing;
  LanAudio? _audio;
  CastSession? _cast;
  DlnaSpeaker? _speaker;
  bool ended = false, _playing = false;
  String? _path;
  Timer? _timer;
  Duration? _position;

  bool get _same =>
      !gateway.closed &&
      player.index == index &&
      identical(player.current, song) &&
      !player.busy &&
      player.error == null;
  bool get _valid =>
      !ended &&
      _same &&
      (!_playing || !player.playing) &&
      (_path == null || shareableAudio(db, song) == _path);
  void _check() {
    if (!_valid) unawaited(stop());
  }

  Future<void> start(DlnaSpeaker? speaker) async {
    try {
      if (!_valid || _path != null) throw StateError('Unavailable');
      _path = shareableAudio(db, song);
      if (_path == null) throw const FormatException();
      InternetAddress local, peer;
      if (speaker == null) {
        final cast = await CastSession.connect();
        if (!_valid) {
          await cast.stop();
          return;
        }
        _cast = cast;
        unawaited(
          cast.disconnected.then((_) {
            if (!ended) return stop();
          }),
        );
        peer = cast.receiver;
        final networks = await NetworkInterface.list(
          type: InternetAddressType.IPv4,
        );
        local = networks
            .expand((n) => n.addresses)
            .where(privateV4)
            .singleWhere(
              (a) =>
                  a.address.split('.').take(3).join('.') ==
                  peer.address.split('.').take(3).join('.'),
            );
      } else {
        local = speaker.local;
        peer = speaker.receiver;
      }
      if (!_valid) return stop();
      final audio = await LanAudio.open(_path!, local, peer);
      if (!_valid) {
        await audio.close();
        return stop();
      }
      _audio = audio;
      unawaited(
        audio.done.then((_) {
          if (!ended) return stop();
        }),
      );
      final start = player.position;
      if (speaker != null) {
        _speaker = speaker;
        await speaker.play(audio, start);
      } else {
        await _cast!.play(audio.uri, audio.mime, start);
      }
      if (!_valid) return stop();
      if (player.playing) await player.toggle();
      _playing = true;
      if (!_valid) return stop();
      if (speaker != null) _poll(speaker, audio);
    } catch (_) {
      await stop();
      rethrow;
    }
  }

  void _poll(DlnaSpeaker speaker, LanAudio audio) {
    _timer = Timer(const Duration(seconds: 3), () async {
      try {
        if (!_valid || !await speaker.active()) return stop();
        _position = await speaker.position(audio);
        if (_valid) _poll(speaker, audio);
      } catch (_) {
        await stop();
      }
    });
  }

  Future<void> stop({bool resume = false}) async {
    if (ended) return;
    ended = true;
    _timer?.cancel();
    player.removeListener(_check);
    db.removeListener(_check);
    unawaited(_closing.cancel());
    final audio = _audio;
    final speaker = _speaker;
    final closing = audio?.close();
    try {
      if (speaker != null && audio != null) {
        // A renderer may change media after the first position query. Recheck
        // the URI immediately before Stop so a late stop cannot stop the new item.
        await speaker.position(audio);
        _position = await speaker.position(audio);
        await speaker.stop();
      } else if (_cast != null) {
        _position = await _cast!.stop().timeout(const Duration(seconds: 5));
      }
    } catch (_) {
      /* The receiver may have gone offline. */
    }
    await closing;
    try {
      if (_playing &&
          _same &&
          !player.playing &&
          shareableAudio(db, song) == _path) {
        final pos = _position;
        if (pos != null &&
            pos > Duration.zero &&
            (player.duration == null || pos < player.duration!)) {
          await player.seek(pos);
        }
        if (resume &&
            _same &&
            !player.playing &&
            shareableAudio(db, song) == _path) {
          await player.toggle();
        }
      }
    } finally {
      onEnd();
    }
  }
}
