import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/track.dart';
import 'package:openm/playback/history.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/playback/src/handler.dart' show PlaybackHandler;

const local = Track(
  id: '1',
  title: '本地',
  artist: '甲',
  path: '/music/a.mp3',
  duration: Duration(seconds: 50),
);
const remote = Track(
  id: '1',
  title: '在线',
  artist: '乙',
  album: '专辑',
  source: MusicSource.netease,
);
const songs = [local, remote];
const secret = 'https://music.invalid/song?token=private';
const minute = Duration(minutes: 1);

Playable source(Track track) => (
  uri: track.path == null ? Uri.parse(secret) : Uri.file(track.path!),
  duration: track.path == null ? minute : null,
);

Future<void> flush() => Future<void>.delayed(Duration.zero);

void main() {
  late _Audio audio;
  late Player player;
  late PlaybackHandler handler;
  late Future<Playable> Function(Track) resolve;
  late List<Track> resolved;

  setUp(() {
    audio = _Audio();
    resolved = [];
    resolve = (track) async => source(track);
    handler = PlaybackHandler(audio, (track) {
      resolved.add(track);
      return resolve(track);
    });
    player = handler;
    addTearDown(audio.dispose);
  });

  test('空队列与越界操作不播放、不替换现有队列', () async {
    await player.start([], 0);
    await player.toggle();
    await player.skipToNext();
    await player.skipToPrevious();
    await player.seek(minute);
    expect(player.current, isNull);
    expect(player.index, -1);
    expect(resolved, isEmpty);

    final input = songs.toList();
    await player.start(input, 0);
    input.clear();
    await player.start([remote], -1, initialRepeat: RepeatMode.all);
    expect(player.repeat, RepeatMode.off);
    await player.skipToQueueItem(2);
    await player.skipToPrevious();
    expect(player.tracks, songs);
    expect(() => player.tracks.clear(), throwsUnsupportedError);
    expect(player.current, local);
    expect(resolved, [local]);
    expect(audio.sources, [source(local).uri]);
    expect(player.duration, local.duration);
  });

  testWidgets('续播记录按播放状态、低频定时和生命周期保存，冷启动不清空也不播放', (tester) async {
    final home = Directory.systemTemp.createTempSync('openm-history-');
    addTearDown(() => home.deleteSync(recursive: true));
    final db = Library.open(home);
    addTearDown(db.dispose);
    final copy = File(db.cachePath(remote))..writeAsBytesSync([1]);
    db.cacheTrack(remote, copy.path);
    db.savePlayback(songs, 1, const Duration(seconds: 5), RepeatMode.one);
    final history = PlaybackHistory(handler, db);
    try {
      await tester.pump();
      expect(db.bookmark?.position.inSeconds, 5);
      expect(player.current, isNull);
      expect(resolved, isEmpty);
      await player.start(songs, 1);
      await tester.pump();
      audio.tick(const Duration(seconds: 11));
      await tester.pump(const Duration(seconds: 14));
      expect(db.bookmark?.position, Duration.zero);
      await tester.pump(const Duration(seconds: 1));
      expect(db.bookmark?.position.inSeconds, 11);
      audio.tick(const Duration(seconds: 13));
      history.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(db.bookmark?.position.inSeconds, 13);
      audio.tick(const Duration(seconds: 14));
      await handler.pause();
      await tester.pump();
      expect(db.bookmark?.position.inSeconds, 14);
      await player.seek(const Duration(seconds: 25));
      await tester.pump();
      expect(db.bookmark?.position.inSeconds, 25);
      await player.cycleRepeat();
      await tester.pump();
      expect(db.bookmark?.repeat, RepeatMode.all);
      await handler.setShuffleMode(AudioServiceShuffleMode.all);
      await tester.pump();
      expect(db.bookmark?.repeat, RepeatMode.shuffle);
      expect(db.bookmark?.position.inSeconds, 25);
      expect(audio.plays, hasLength(1));
      await player.stop();
      await tester.pump();
      expect(db.bookmark, isNull);
    } finally {
      history.dispose();
    }
  });

  test('加载错误不抹掉有效记录，正常播完末曲从零开始', () async {
    final home = Directory.systemTemp.createTempSync('openm-complete-');
    addTearDown(() => home.deleteSync(recursive: true));
    final db = Library.open(home);
    addTearDown(db.dispose);
    final copy = File(db.cachePath(remote))..writeAsBytesSync([1]);
    db.cacheTrack(remote, copy.path);
    db.savePlayback(songs, 1, const Duration(seconds: 5), RepeatMode.off);
    final history = PlaybackHistory(handler, db);
    try {
      resolve = (_) async => throw const MusicError('音源暂不可用');
      await player.start(songs, 1);
      await flush();
      expect(db.bookmark?.position.inSeconds, 5);
      resolve = (track) async => source(track);
      await handler.play();
      await player.seek(const Duration(seconds: 12));
      await flush();
      expect(db.bookmark?.position.inSeconds, 12);
      audio.emit(ProcessingState.completed);
      await flush();
      expect(
        handler.playbackState.value.processingState,
        AudioProcessingState.completed,
      );
      expect(db.bookmark?.position, Duration.zero);
    } finally {
      history.dispose();
    }
  });

  test('划走通知保留书签，播完后切至无缓存歌曲不会重复上一首末尾', () async {
    final home = Directory.systemTemp.createTempSync('openm-mixed-');
    addTearDown(() => home.deleteSync(recursive: true));
    final db = Library.open(home);
    addTearDown(db.dispose);
    final copy = File(db.cachePath(remote))..writeAsBytesSync([1]);
    db.cacheTrack(remote, copy.path);
    final history = PlaybackHistory(handler, db);
    addTearDown(history.dispose);
    const other = Track(
      id: '2',
      source: MusicSource.tencent,
      title: '下一首',
      artist: '丙',
    );
    const list = [remote, other];
    await handler.start(list, 0);
    audio.tick(const Duration(seconds: 28));
    await handler.onNotificationDeleted();
    expect(db.bookmark?.position.inSeconds, 28);
    expect(player.current, isNull);
    await handler.start(list, 0, initialPosition: db.bookmark!.position);
    audio.emit(ProcessingState.completed);
    await flush();
    expect(player.current, other);
    expect(db.bookmark?.position, Duration.zero);
  });

  test('手动续播仅为首曲设置起点，暂停再播不重载，切歌从零开始', () async {
    const offset = Duration(milliseconds: 23500);
    await player.start(
      songs,
      1,
      initialPosition: offset,
      initialRepeat: RepeatMode.all,
    );
    expect(audio.initialPositions, [offset]);
    expect(player.position, offset);
    expect(player.repeat, RepeatMode.all);
    expect(handler.playbackState.value.updatePosition, offset);
    expect(handler.playbackState.value.repeatMode, AudioServiceRepeatMode.all);
    expect(handler.playbackState.value.queueIndex, 1);
    await player.toggle();
    await player.toggle();
    await player.skipToNext();
    expect(player.current, local);
    expect(player.position, Duration.zero);
    expect(audio.initialPositions, [offset, Duration.zero]);
  });

  test('负进度、达到或超过曲目或解析时长时归零，解码后时长缩短也能播放', () async {
    await player.start(songs, 0, initialPosition: const Duration(seconds: -1));
    await player.start(songs, 0, initialPosition: local.duration!);
    await player.start(songs, 1, initialPosition: minute * 2);
    expect(audio.initialPositions, List.filled(3, Duration.zero));

    const offset = Duration(seconds: 40);
    audio.nextLoad = Future.value(const Duration(seconds: 30));
    await player.start(songs, 1, initialPosition: offset);
    expect(audio.initialPositions.last, offset);
    expect(player.duration, const Duration(seconds: 30));
    expect(player.position, Duration.zero);
    expect(player.playing, isTrue);
  });

  test('续播解析期间可暂停，过期的续播请求不影响切歌', () async {
    const offset = Duration(seconds: 15);
    final pending = Completer<Playable>();
    resolve = (_) => pending.future;
    final first = player.start(songs, 0, initialPosition: offset);
    await flush();
    expect(player.position, offset);
    expect(handler.playbackState.value.updatePosition, offset);
    await player.toggle();
    pending.complete(source(local));
    await first;
    expect(player.playing, isFalse);
    expect(audio.plays, isEmpty);
    expect(player.position, offset);

    final stale = Completer<Playable>();
    resolve = (_) => stale.future;
    final second = player.start(songs, 1, initialPosition: offset);
    await flush();
    resolve = (track) async => source(track);
    await player.skipToPrevious();
    stale.complete(source(remote));
    await second;
    expect(audio.initialPositions, [offset, Duration.zero]);
    expect(player.current, local);
    expect(player.position, Duration.zero);
    expect(audio.plays, hasLength(1));
  });

  test('按需解析；蓝牙按钮、系统队列与 UI 控制同一个播放器', () async {
    await player.start(songs, 1);
    expect(resolved, [remote]);
    expect(audio.plays.single.isCompleted, isFalse);
    expect(handler.queue.value.map((item) => item.id), [
      'local:1',
      'netease:1',
    ]);
    final item = handler.mediaItem.value!;
    expect(item.title, remote.title);
    expect(item.artist, remote.artist);
    expect(item.album, remote.album);
    expect(item.duration, minute);
    expect(item.extras, isNull);
    expect(handler.playbackState.value.queueIndex, 1);
    expect(
      handler.playbackState.value.systemActions,
      contains(MediaAction.seek),
    );
    await handler.click();
    expect(player.playing, isFalse);
    await player.toggle();
    expect(handler.playbackState.value.playing, isTrue);
    expect(audio.plays, hasLength(2));
    expect(resolved, [remote]);
    await handler.click(MediaButton.previous);
    await handler.click(MediaButton.next);
    expect(resolved, [remote, local, remote]);
  });

  test('音频中断暂停并按原播放状态恢复，拔出耳机保持暂停', () async {
    await player.start(songs, 0);
    expect(player.playing, isTrue);

    await handler.onInterruption(
      AudioInterruptionEvent(true, AudioInterruptionType.pause),
    );
    expect(player.playing, isFalse);

    await handler.onInterruption(
      AudioInterruptionEvent(false, AudioInterruptionType.pause),
    );
    expect(player.playing, isTrue);
    expect(audio.plays, hasLength(2));

    await handler.onBecomingNoisy();
    expect(player.playing, isFalse);
    await handler.onInterruption(
      AudioInterruptionEvent(false, AudioInterruptionType.pause),
    );
    expect(player.playing, isFalse);
  });

  test('中断中显式暂停、拔出耳机或系统未请求恢复时均不重播', () async {
    final begin = AudioInterruptionEvent(true, AudioInterruptionType.unknown);
    final end = AudioInterruptionEvent(false, AudioInterruptionType.pause);
    await player.start(songs, 0);
    await handler.onInterruption(begin);
    await handler.pause();
    await handler.onInterruption(end);
    expect(player.playing, isFalse);
    await handler.play();
    await handler.onInterruption(begin);
    await handler.onBecomingNoisy();
    await handler.onInterruption(end);
    expect(player.playing, isFalse);
    await handler.play();
    await handler.onInterruption(begin);
    await handler.onInterruption(
      AudioInterruptionEvent(false, AudioInterruptionType.unknown),
    );
    await handler.onInterruption(end);
    expect(player.playing, isFalse);
    expect(audio.plays, hasLength(3));
  });

  test('中断前的自动恢复意图不跨曲目，也不能在停止后恢复', () async {
    final begin = AudioInterruptionEvent(true, AudioInterruptionType.pause);
    final end = AudioInterruptionEvent(false, AudioInterruptionType.pause);
    await player.start(songs, 0);
    await handler.onInterruption(begin);
    await player.skipToNext();
    audio.emit(ProcessingState.ready, playing: false);
    await flush();
    await handler.onInterruption(end);
    expect(player.current, remote);
    expect(player.playing, isFalse);
    await handler.play();
    await handler.onInterruption(begin);
    await player.stop();
    await handler.onInterruption(end);
    expect(player.current, isNull);
    expect(player.playing, isFalse);
    expect(audio.plays, hasLength(3));
  });

  test('后选先到：旧解析成功或失败都不干扰最新选择', () async {
    final first = Completer<Playable>();
    final second = Completer<Playable>();
    resolve = (track) => first.future;
    final a = player.start(songs, 0);
    await flush();
    expect(player.busy, isTrue);
    resolve = (track) => second.future;
    final b = player.skipToNext();
    await flush();
    resolve = (track) async => source(track);
    await player.skipToPrevious();
    second.completeError(const MusicError('旧的失败'));
    first.complete(source(local));
    await Future.wait([a, b]);
    expect(resolved, [local, remote, local]);
    expect(audio.sources, [source(local).uri]);
    expect(player.current, local);
    expect(player.error, isNull);
    expect(player.busy, isFalse);
    expect(player.playing, isTrue);
  });

  test('旧加载、旧 play 错误、旧完成事件都不能抢占下一首', () async {
    final loading = Completer<Duration?>();
    audio.nextLoad = loading.future;
    final first = player.start(songs, 0);
    await flush();
    expect(audio.sources, hasLength(1));
    await player.skipToNext();
    loading.complete(const Duration(hours: 1));
    await first;
    expect(player.duration, minute);
    expect(audio.plays, hasLength(1));
    audio.emit(ProcessingState.completed);
    await player.skipToPrevious();
    audio.plays.first.completeError(StateError(secret));
    await flush();
    expect(resolved, [local, remote, local]);
    expect(player.playing, isTrue);
    expect(player.error, isNull);
  });

  test('加载期间暂停不偷播，恢复复用当前音源', () async {
    final pending = Completer<Playable>();
    resolve = (_) => pending.future;
    final started = player.start(songs, 1);
    await player.toggle();
    pending.complete(source(remote));
    await started;
    expect(player.busy, isFalse);
    expect(player.playing, isFalse);
    expect(audio.plays, isEmpty);
    await handler.play();
    expect(audio.plays, hasLength(1));
    expect(resolved, [remote]);
    audio.emit(ProcessingState.ready, playing: false);
    await flush();
    expect(player.playing, isFalse);
  });

  test('顺序播放只跳一次；末曲暂停保留队列，再播放从头解析', () async {
    await player.start(songs, 0);
    audio.emit(ProcessingState.completed);
    audio.emit(ProcessingState.completed);
    await flush();
    expect(resolved, songs);
    expect(player.current, remote);
    audio.emit(ProcessingState.completed);
    await flush();
    expect(player.playing, isFalse);
    expect(player.tracks, songs);
    expect(
      handler.playbackState.value.processingState,
      AudioProcessingState.completed,
    );
    await player.skipToNext();
    await player.toggle();
    expect(resolved, [local, remote, remote]);
  });

  test('列表循环首尾衔接，单曲循环只影响自动切歌', () async {
    await player.start(songs, 0);
    await player.cycleRepeat();
    expect(player.repeat, RepeatMode.all);
    await player.skipToPrevious();
    expect(player.current, remote);
    audio.emit(ProcessingState.completed);
    await flush();
    expect(player.current, local);
    await player.cycleRepeat();
    expect(handler.playbackState.value.repeatMode, AudioServiceRepeatMode.one);
    audio.emit(ProcessingState.completed);
    await flush();
    await player.skipToNext();
    expect(resolved, [local, remote, local, local, remote]);
    await player.cycleRepeat();
    expect(player.repeat, RepeatMode.shuffle);
    expect(
      handler.playbackState.value.shuffleMode,
      AudioServiceShuffleMode.all,
    );
    expect(handler.playbackState.value.repeatMode, AudioServiceRepeatMode.none);
    await player.cycleRepeat();
    expect(player.repeat, RepeatMode.off);
    expect(
      handler.playbackState.value.shuffleMode,
      AudioServiceShuffleMode.none,
    );
    expect(resolved, [local, remote, local, local, remote]);
  });

  test('自然播完时的旧事件不能抢占手动选曲或停止', () async {
    await player.start([local, remote, local], 0);
    audio.emit(ProcessingState.completed);
    await player.skipToQueueItem(2);
    await flush();
    expect(player.index, 2);
    expect(resolved, [local, local]);
    await player.cycleRepeat();
    audio.emit(ProcessingState.completed);
    await player.stop();
    await flush();
    expect(player.current, isNull);
    expect(player.error, isNull);
    expect(resolved, [local, local]);
  });

  test('自动切歌遇到真实解析错误不连跳，可重试后自然播完', () async {
    await player.start(songs, 0);
    resolve = (_) async => throw const MusicError('音源暂不可用');
    audio.emit(ProcessingState.completed);
    await flush();
    expect(player.error, '音源暂不可用');
    expect(player.playing, isFalse);
    expect(player.index, 1);
    resolve = (track) async => source(track);
    await player.toggle();
    audio.emit(ProcessingState.completed);
    await flush();
    expect(resolved, [local, remote, remote]);
    expect(player.error, isNull);
    expect(player.playing, isFalse);
    expect(
      handler.playbackState.value.processingState,
      AudioProcessingState.completed,
    );
  });

  test('随机按队列位置走完整轮，跨轮不连播同一项，上一首可回退', () async {
    const queue = [local, remote, remote, local, remote];
    await player.start(queue, 3, initialRepeat: RepeatMode.shuffle);
    final state = handler.playbackState.value;
    expect(state.systemActions, contains(MediaAction.setShuffleMode));
    expect(state.shuffleMode, AudioServiceShuffleMode.all);
    expect(state.controls, contains(MediaControl.skipToNext));
    expect(state.controls, contains(MediaControl.skipToPrevious));
    final visits = [player.index];
    for (var i = 1; i < queue.length * 3; i++) {
      if (i.isOdd) {
        audio.emit(ProcessingState.completed);
        await flush();
      } else {
        await player.skipToNext();
      }
      expect(player.index, isNot(visits.last));
      expect(player.error, isNull);
      expect(handler.playbackState.value.queueIndex, player.index);
      visits.add(player.index);
    }
    for (var i = 0; i < visits.length; i += queue.length) {
      expect(visits.sublist(i, i + queue.length).toSet(), {0, 1, 2, 3, 4});
    }
    expect(player.tracks, queue);
    expect(resolved, hasLength(visits.length));
    for (final index in visits.reversed.skip(1).take(queue.length)) {
      await player.skipToPrevious();
      expect(player.index, index);
    }
    for (final index in visits.skip(queue.length * 2)) {
      await player.skipToNext();
      expect(player.index, index);
    }
    await player.skipToQueueItem(1);
    await handler.setShuffleMode(AudioServiceShuffleMode.none);
    await player.skipToNext();
    expect(player.index, 2);
    expect(player.repeat, RepeatMode.off);
  });

  test('系统随机开关不重载歌曲，单首和换队列不会沿用旧下标', () async {
    await player.start(songs, 0);
    await handler.setShuffleMode(AudioServiceShuffleMode.all);
    expect(player.repeat, RepeatMode.shuffle);
    expect(resolved, [local]);
    await player.skipToPrevious();
    expect(player.index, 1);
    await player.skipToNext();
    expect(player.index, 0);
    await player.start([remote], 0);
    expect(
      handler.playbackState.value.controls,
      isNot(contains(MediaControl.skipToNext)),
    );
    await player.skipToNext();
    await player.skipToPrevious();
    audio.emit(ProcessingState.completed);
    await flush();
    expect(resolved, [local, remote, local, remote]);
    expect(player.playing, isFalse);
    expect(player.error, isNull);
    await handler.setRepeatMode(AudioServiceRepeatMode.one);
    expect(player.repeat, RepeatMode.one);
    expect(
      handler.playbackState.value.shuffleMode,
      AudioServiceShuffleMode.none,
    );
  });

  test('进度与 seek 不触发全局通知；时间限幅，缓冲和实际时长通知 UI', () async {
    await player.start(songs, 1);
    var changes = 0;
    player.addListener(() => changes++);
    final positions = <Duration>[];
    final subscription = player.positionStream.listen(positions.add);
    addTearDown(subscription.cancel);
    const tick = Duration(seconds: 5);
    audio.tick(tick);
    await flush();
    expect(player.position, tick);
    await player.seek(const Duration(minutes: 3));
    expect(handler.playbackState.value.updatePosition, minute);
    await player.seek(const Duration(seconds: -1));
    await flush();
    expect(positions, [tick, minute, Duration.zero]);
    expect(changes, 0);
    audio.emit(ProcessingState.buffering);
    await flush();
    expect(player.busy, isTrue);
    audio.emit(ProcessingState.ready, duration: tick);
    await flush();
    expect(player.duration, tick);
    expect(handler.mediaItem.value?.duration, tick);
    expect(player.busy, isFalse);
    expect(changes, 2);
  });

  test('解析失败可重试，不把地址传给 UI 或系统', () async {
    resolve = (_) async => throw const MusicError('暂无音源');
    await player.start(songs, 1);
    expect(player.error, '暂无音源');
    expect(player.busy, isFalse);
    expect(player.playing, isFalse);
    resolve = (_) async => throw const MusicError('无法访问 $secret');
    await player.toggle();
    expect(player.error, '播放失败，请重试');
    expect(handler.playbackState.value.errorMessage, player.error);
    resolve = (track) async => source(track);
    await player.toggle();
    expect(player.error, isNull);
    expect(player.playing, isTrue);
    expect(resolved, [remote, remote, remote]);
  });

  test('异步 play 和播放器运行时错误都可重试，不跳曲或泄露地址', () async {
    await player.start(songs, 0);
    audio.plays.single.completeError(StateError(secret));
    await flush();
    expect(player.error, '播放失败，请重试');
    await player.toggle();
    audio.emit(ProcessingState.idle, errorCode: 1);
    await flush();
    expect(
      handler.playbackState.value.processingState,
      AudioProcessingState.error,
    );
    expect(player.playing, isFalse);
    expect(player.error, '播放失败，请重试');
    expect(resolved, [local, local]);
  });

  test('原生加载失败后重试，忽略过渡态错误和暂停前的 play 回调', () async {
    final loading = Completer<Duration?>();
    audio.nextLoad = loading.future;
    final first = player.start(songs, 0);
    await flush();
    loading.completeError(StateError(secret));
    await first;
    expect(player.error, '播放失败，请重试');

    final retry = Completer<Duration?>();
    audio.nextLoad = retry.future;
    final restarted = player.toggle();
    await flush();
    audio.emit(ProcessingState.loading, errorCode: 1);
    await flush();
    retry.complete(minute);
    await restarted;
    expect(player.duration, minute);
    await player.toggle();
    await player.toggle();
    audio.plays.first.completeError(StateError(secret));
    await flush();
    expect(player.playing, isTrue);
    expect(player.error, isNull);
    expect(resolved, [local, local]);
  });

  test('stop 清空两端队列、进度和错误，晚到的解析不能复活播放', () async {
    await player.start(songs, 0);
    audio.tick(minute);
    final pending = Completer<Playable>();
    resolve = (_) => pending.future;
    final skipped = player.skipToNext();
    await flush();
    expect(player.position, Duration.zero);
    await player.stop();
    pending.complete(source(remote));
    await skipped;
    expect(player.tracks, isEmpty);
    expect(player.index, -1);
    expect(player.current, isNull);
    expect(player.position, Duration.zero);
    expect(player.duration, isNull);
    expect(player.busy || player.playing, isFalse);
    expect(player.error, isNull);
    expect(handler.queue.value, isEmpty);
    expect(handler.mediaItem.value, isNull);
    expect(
      handler.playbackState.value.processingState,
      AudioProcessingState.idle,
    );
    expect(audio.plays, hasLength(1));
  });
}

class _Audio extends Fake implements AudioPlayer {
  final sources = <Uri>[];
  final initialPositions = <Duration?>[];
  final plays = <Completer<void>>[];
  // just_audio publishes synchronously, including inside stop() and pause().
  // An asynchronous fake masks reentrant commands on the completion event.
  final _events = StreamController<PlayerEvent>.broadcast(sync: true);
  final _positions = StreamController<Duration>.broadcast();
  Future<Duration?>? nextLoad;

  @override
  PlayerEvent playerEvent = PlayerEvent();
  @override
  Stream<PlayerEvent> get playerEventStream => _events.stream;
  @override
  Duration position = Duration.zero;
  @override
  Stream<Duration> get positionStream => _positions.stream;

  void emit(
    ProcessingState state, {
    bool? playing,
    Duration? duration,
    int? errorCode,
  }) {
    playerEvent = PlayerEvent(
      playing: playing ?? playerEvent.playing,
      playbackEvent: PlaybackEvent(
        processingState: state,
        duration: duration,
        updatePosition: position,
        errorCode: errorCode,
        errorMessage: errorCode == null ? null : secret,
      ),
    );
    _events.add(playerEvent);
  }

  void tick(Duration value) {
    position = value;
    _positions.add(value);
    emit(ProcessingState.ready);
  }

  @override
  Future<Duration?> setAudioSource(
    AudioSource audioSource, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    sources.add((audioSource as UriAudioSource).uri);
    initialPositions.add(initialPosition);
    position = initialPosition ?? Duration.zero;
    final result = nextLoad;
    nextLoad = null;
    emit(result == null ? ProcessingState.ready : ProcessingState.loading);
    return result;
  }

  @override
  Future<void> play() {
    emit(ProcessingState.ready, playing: true);
    final pending = Completer<void>();
    plays.add(pending);
    return pending.future;
  }

  @override
  Future<void> pause() async =>
      emit(playerEvent.playbackEvent.processingState, playing: false);
  @override
  Future<void> stop() async => emit(ProcessingState.idle, playing: false);
  @override
  Future<void> seek(Duration? position, {int? index}) async => tick(position!);
  @override
  Future<void> clearAudioSources() async {}
  @override
  Future<void> dispose() async {
    await _events.close();
    await _positions.close();
  }
}
