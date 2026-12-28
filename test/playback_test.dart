import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'data_test.dart' show makeWave;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart'
    show BaseCacheManager;
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:openm/core/app_preferences.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/music_server.dart';
import 'package:openm/core/song_pages.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/track.dart';
import 'package:openm/playback/android_catalog.dart';
import 'package:openm/playback/history.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/playback/src/handler.dart' show PlaybackHandler;
import 'package:openm/ui/audio_quality.dart';
import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/services.dart' show MethodCall, MethodChannel;

// AudioService would otherwise open the platform artwork cache during init.
class _NoArtwork extends Fake implements BaseCacheManager {}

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

  void initPlayer() {
    audio = _Audio();
    resolved = [];
    resolve = (track) async => source(track);
    handler = PlaybackHandler(audio, (track) {
      resolved.add(track);
      return resolve(track);
    });
    player = handler;
    addTearDown(audio.dispose);
  }

  setUp(initPlayer);
  test('暂停时应用 WAV 均衡器保留断点，归零恢复文件播放', () async {
    final dir = Directory.systemTemp.createTempSync('wave-player');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = makeWave(dir);
    final bytes = file.readAsBytesSync();
    ByteData.sublistView(bytes)
      ..setUint32(24, 48000, Endian.little)
      ..setUint32(28, 96000, Endian.little);
    file.writeAsBytesSync(bytes);
    final song = Track(
      id: 'wave',
      title: 'WAV',
      artist: '甲',
      path: file.path,
      duration: const Duration(milliseconds: 166),
    );
    handler = PlaybackHandler(
      audio,
      (t) async => source(t),
      offlineFile: (t) => t.path,
    );
    const mark = Duration(milliseconds: 80);
    await handler.start([song], 0, initialPosition: mark);
    await handler.pause();
    await handler.applyBands(file.path, [-5, 0, 3]);
    expect(handler.bands, [-5, 0, 3]);
    expect(handler.playing, isFalse);
    expect(audio.plays, hasLength(1));
    expect(audio.sources, hasLength(1));
    await handler.applyBands(file.path, [0, 0, 0]);
    expect(audio.sources, [file.uri, file.uri]);
    expect(audio.initialPositions.last, mark);
    expect(handler.playing, isFalse);
    await handler.start([song, song], 0, initialPosition: mark);
    final applying = handler.applyBands(file.path, [6, 6, 6]);
    await handler.skipToNext();
    await applying;
    expect(handler.index, 1);
    expect(handler.position, Duration.zero);
    expect(handler.bands, [0, 0, 0]);
    await handler.stop();
  });
  for (final cancel in [false, true]) {
    test('双路交叉淡化保留音量与重复位置，暂停撤销=$cancel', () async {
      final deck = _Audio();
      handler = PlaybackHandler(
        audio,
        (song) async => source(song),
        offlineFile: (song) => song.path,
        createDeck: () => deck,
      );
      handler.setCrossfade(4);
      await handler.setVolume(.6);
      await handler.start(
        [local, local],
        0,
        initialPosition: const Duration(seconds: 48),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(audio.playerEvent.playing, true);
      expect(deck.playerEvent.playing, true);
      expect(audio.volume, closeTo(.3, .001));
      expect(deck.volume, closeTo(.3, .001));
      await handler.toggleMute();
      expect([audio.volume, deck.volume], [0, 0]);
      await handler.toggleMute();
      if (cancel) {
        await handler.pause();
        await flush();
        expect(handler.index, 0);
        expect(handler.playing, false);
        expect(audio.volume, .6);
      } else {
        deck.position = const Duration(seconds: 2);
        audio.emit(ProcessingState.completed);
        await flush();
        expect(handler.index, 1);
        expect(handler.position, deck.position);
        expect(deck.plays, hasLength(1));
        expect(deck.volume, .6);
        await handler.stop();
        await deck.dispose();
      }
    });
  }
  testWidgets('原生预排后缓存路径已变化，不使用新路径替代解码中的文件做淡化', (tester) async {
    var path = local.path;
    var created = 0;
    handler = PlaybackHandler(
      audio,
      (song) async => source(song),
      offlineFile: (song) => song == local ? path : song.path,
      createDeck: () {
        created++;
        return _Audio();
      },
    );
    await handler.start([_third, local, local], 0);
    path = '/music/replaced.mp3';
    audio.position = const Duration(seconds: 48);
    audio.emit(ProcessingState.ready, currentIndex: 1);
    await tester.pump();
    handler.setCrossfade(4);
    await tester.pump(Duration.zero);
    expect(created, 0);
    expect(handler.index, 1);
    await handler.stop();
  });

  testWidgets('副路预载时当前缓存路径改变，放弃本次淡化', (tester) async {
    var path = local.path;
    final pending = Completer<Duration?>();
    final deck = _Audio()..nextLoad = pending.future;
    addTearDown(deck.dispose);
    handler = PlaybackHandler(
      audio,
      (song) async => source(song),
      offlineFile: (song) => song == local ? path : song.path,
      createDeck: () => deck,
    );
    handler.setCrossfade(4);
    await handler.start(
      [local, _third],
      0,
      initialPosition: const Duration(seconds: 48),
    );
    await tester.pump(Duration.zero);
    expect(deck.sources, [Uri.file(_third.path!)]);
    path = '/music/replaced.mp3';
    pending.complete(minute);
    await tester.pump();
    expect(deck.plays, isEmpty);
    expect(deck.disposed, isTrue);
    expect([handler.index, audio.volume], [0, 1]);
    await handler.stop();
  });

  testWidgets('副路接管时缓存路径已变化，不把新路径当作当前文件继续淡化', (tester) async {
    var path = local.path;
    final decks = <_Audio>[];
    handler = PlaybackHandler(
      audio,
      (song) async => source(song),
      offlineFile: (song) => path,
      createDeck: () {
        final deck = _Audio();
        decks.add(deck);
        return deck;
      },
    );
    handler.setCrossfade(4);
    const mark = Duration(seconds: 48);
    await handler.start([local, local, local], 0, initialPosition: mark);
    await tester.pump(Duration.zero);
    final second = decks.single;
    expect(second.plays, hasLength(1));
    path = '/music/replaced.mp3';
    second.position = const Duration(seconds: 2);
    audio.emit(ProcessingState.completed);
    await tester.pump();
    expect(handler.index, 1);
    expect(handler.position, second.position);
    await handler.seek(mark);
    await tester.pump(const Duration(milliseconds: 40));
    final level = second.volume;
    await handler.stop();
    await second.dispose();
    expect(decks, hasLength(1));
    expect(level, 1);
  });

  testWidgets('原生换曲后开启交叉淡化，连续两次交接不重播、不丢进度', (tester) async {
    final second = _Audio(), third = _Audio();
    final decks = [second, third].iterator;
    handler = PlaybackHandler(
      audio,
      (song) async {
        resolved.add(song);
        return source(song);
      },
      offlineFile: (song) => song.path,
      createDeck: () {
        decks.moveNext();
        return decks.current;
      },
    );
    await handler.setVolume(.6);
    await handler.start([_third, local, local, local], 0);
    expect(audio.run, hasLength(4));
    audio.position = const Duration(seconds: 48);
    audio.emit(ProcessingState.ready, currentIndex: 1);
    await tester.pump();
    expect(handler.index, 1);
    handler.setCrossfade(4);
    await tester.pump(Duration.zero);
    expect(audio.run, hasLength(2));
    expect(second.plays, hasLength(1));
    expect([audio.volume, second.volume], [.3, .3]);

    second.position = const Duration(seconds: 2);
    audio.emit(ProcessingState.completed, currentIndex: 1);
    await tester.pump();
    expect(audio.disposed, isTrue);
    expect(handler.playbackState.value.queueIndex, 2);
    expect(handler.position, second.position);
    expect(second.volume, .6);
    second.position = const Duration(seconds: 48);
    await tester.pump(const Duration(seconds: 43));
    expect([second.volume, third.volume], [.3, .3]);
    third.position = const Duration(seconds: 2);
    second.emit(ProcessingState.completed);
    await tester.pump(const Duration(milliseconds: 40));
    expect(second.disposed, isTrue);
    expect(handler.playbackState.value.queueIndex, 3);
    expect(handler.position, third.position);
    expect(third.volume, .6);
    expect(third.plays, hasLength(1));
    expect(resolved, [_third]);
    await handler.stop();
    await third.dispose();
  });

  const nearEnd = Duration(seconds: 48);
  Future<_Audio> startWithFades() async {
    final deck = _Audio();
    addTearDown(deck.dispose);
    handler = PlaybackHandler(
      audio,
      (song) async => source(song),
      offlineFile: (song) => song.path,
      createDeck: () => deck,
    );
    handler.setCrossfade(4);
    handler.setSmooth(true);
    await handler.start([local, local], 0, initialPosition: nearEnd);
    return deck;
  }

  for (final action in ['再次点按', '系统继续', '淡入结束', '淡入中关闭渐变']) {
    testWidgets('$action后仍按当前进度安排交叉淡化', (tester) async {
      final deck = await startWithFades();
      if (action.startsWith('淡入')) await handler.pause();
      final fade = handler.manualToggle();
      await tester.pump(const Duration(milliseconds: 40));
      expect(deck.plays, isEmpty);
      if (action == '再次点按') await handler.manualToggle();
      if (action == '系统继续') await handler.play();
      if (action == '淡入中关闭渐变') handler.setSmooth(false);
      await tester.pump(const Duration(milliseconds: 160));
      await fade;
      expect(handler.playing, isTrue);
      expect(handler.position, nearEnd);
      expect(deck.plays, hasLength(1));
      expect([audio.volume, deck.volume], [.5, .5]);
      await handler.stop();
      await tester.pump(const Duration(milliseconds: 40));
    });
  }

  testWidgets('手动淡出完成后保持暂停，不重启交叉淡化', (tester) async {
    final deck = await startWithFades();
    final fade = handler.manualToggle();
    await tester.pump(const Duration(seconds: 1));
    await fade;
    expect(handler.playing, isFalse);
    expect(audio.plays, hasLength(1));
    expect(deck.sources, isEmpty);
    expect(audio.volume, 1);
    await handler.stop();
  });

  for (final (action, cancel) in [
    ('再次点按', () => handler.manualToggle()),
    ('耳机断开', () => handler.onBecomingNoisy()),
    ('停止', () => handler.stop()),
  ]) {
    testWidgets('淡入中$action，不抢播或启动交叉淡化', (tester) async {
      final deck = await startWithFades();
      await handler.pause();
      final fade = handler.manualToggle();
      await tester.pump(const Duration(milliseconds: 40));
      expect(handler.playing, isTrue);
      await cancel();
      await tester.pump(const Duration(seconds: 1));
      await fade;
      expect(handler.playing, isFalse);
      expect(audio.plays, hasLength(2));
      expect(deck.sources, isEmpty);
      expect(audio.volume, 1);
    });
  }

  testWidgets('队列编辑会取消已开始的淡化，不让旧副路继续解码', (tester) async {
    final deck = _Audio();
    final pending = Completer<Duration?>();
    deck.nextLoad = pending.future;
    handler = PlaybackHandler(
      audio,
      (song) async => source(song),
      offlineFile: (song) => song.path,
      createDeck: () => deck,
    );
    handler.setCrossfade(4);
    await handler.start(
      [local, local],
      0,
      initialPosition: const Duration(seconds: 48),
    );
    await tester.pump(Duration.zero);
    expect(deck.sources, [Uri.file(local.path!)]);
    expect(
      deck.playerEvent.playbackEvent.processingState,
      ProcessingState.loading,
    );

    await handler.enqueue(remote, next: true);
    expect(deck.disposed, isTrue);
    pending.complete(minute);
    await tester.pump();
    expect(deck.plays, isEmpty);
    expect(handler.current, local);
    expect(handler.index, 0);
    await handler.stop();
  });

  testWidgets('下一项预解析被队列编辑替换后，旧 Future 不污染自动切歌', (tester) async {
    const oldNext = Track(
      id: 'old-next',
      title: '旧下一项',
      artist: '乙',
      source: MusicSource.netease,
    );
    const replacement = Track(
      id: 'replacement',
      title: '新下一项',
      artist: '丙',
      source: MusicSource.netease,
    );
    final pending = Completer<Playable>();
    final resolved = <Track>[];
    Playable playable(Track song) =>
        (uri: Uri.parse('https://audio.invalid/${song.id}'), duration: minute);
    handler = PlaybackHandler(audio, (song) {
      resolved.add(song);
      return song == oldNext ? pending.future : Future.value(playable(song));
    }, prepareAhead: const Duration(minutes: 2));
    await handler.start([remote, oldNext], 0);
    await tester.pump(Duration.zero);
    expect(resolved, contains(oldNext));

    await handler.enqueue(replacement, next: true);
    await tester.pump(Duration.zero);
    pending.complete(playable(oldNext));
    await tester.pump();
    expect(handler.current, remote);
    expect(audio.sources, [Uri.parse('https://audio.invalid/${remote.id}')]);

    audio.emit(ProcessingState.completed);
    await tester.pump();
    expect(handler.current, replacement);
    expect(audio.sources, [
      Uri.parse('https://audio.invalid/${remote.id}'),
      Uri.parse('https://audio.invalid/${replacement.id}'),
    ]);
    await handler.stop();
  });

  testWidgets('切换服务后同 ID 的下一首只复用新服务预解析，旧结果迟到无效', (tester) async {
    const other = Track(
      id: '1',
      title: '另一服务',
      artist: '丙',
      source: MusicSource.tencent,
    );
    final old = Completer<Playable>();
    final fresh = Uri.https('audio.invalid', '/new');
    handler = PlaybackHandler(audio, (song) async {
      resolved.add(song);
      if (song == remote) return old.future;
      if (song == other) return (uri: fresh, duration: minute);
      return source(song);
    }, prepareAhead: minute);
    await handler.start(songs, 0);
    await tester.pump(Duration.zero);
    expect(resolved, songs);
    audio.emit(ProcessingState.completed);
    await tester.pump();
    expect(handler.busy, isTrue);
    await handler.endSession();
    await handler.start([local, other], 0);
    await tester.pump(Duration.zero);
    expect(resolved, [local, remote, local, other]);
    old.complete(source(remote));
    await tester.pump();
    expect(handler.current, local);
    audio.emit(ProcessingState.completed);
    await tester.pump();
    expect(handler.current, other);
    expect(resolved, hasLength(4));
    expect(audio.sources, [
      Uri.file(local.path!),
      Uri.file(local.path!),
      fresh,
    ]);
    await handler.stop();
  });

  test('离线原生队列从选中项预排，重复曲目切换同步系统索引且不重新加载', () async {
    handler = PlaybackHandler(audio, (song) async {
      resolved.add(song);
      return source(song);
    }, offlineFile: (song) => song.path);
    await handler.start(
      [remote, local, local, local, remote],
      1,
      initialPosition: const Duration(seconds: 3),
    );
    expect(audio.run, hasLength(3));
    expect(audio.position.inSeconds, 3);
    audio.position = Duration.zero;
    audio.emit(ProcessingState.ready, currentIndex: 1, duration: minute);
    await flush();
    expect(handler.index, 2);
    expect(handler.playbackState.value.queueIndex, 2);
    expect(handler.duration, minute);
    expect(audio.plays, hasLength(1));
    expect(resolved, [local]);
    handler.setSleepTimer(afterTrack: true);
    expect(audio.run, hasLength(2));
    audio.emit(ProcessingState.completed, currentIndex: 1);
    await flush();
    expect(handler.playing, isFalse);
    expect(handler.index, 2);
  });

  test('原生换曲沿用旧时钟：等长重复项不发布上一首结尾，定位仍然生效', () async {
    handler = PlaybackHandler(
      audio,
      (song) async => source(song),
      offlineFile: (song) => song.path,
    );
    await handler.start([local, local], 0);
    audio.emit(
      ProcessingState.ready,
      currentIndex: 0,
      duration: local.duration,
    );
    await flush();
    final positions = <Duration>[];
    final sub = handler.positionStream.listen(positions.add);
    addTearDown(sub.cancel);
    audio.advanceWithOldClock(1, local.duration!);
    await flush();
    expect(handler.index, 1);
    expect(handler.playbackState.value.updatePosition, Duration.zero);
    expect(positions.last, Duration.zero);
    audio.advanceWithOldClock(1, local.duration!);
    await flush();
    expect(handler.position, Duration.zero);
    await handler.seek(const Duration(seconds: 8));
    expect(handler.position.inSeconds, 8);
    expect(handler.playbackState.value.updatePosition.inSeconds, 8);
    expect(audio.plays, hasLength(1));
    await handler.stop();
  });

  test('插播裁掉预排项，切换到未缓存歌曲不提前解析，单曲循环不预排', () async {
    handler = PlaybackHandler(audio, (song) async {
      resolved.add(song);
      return source(song);
    }, offlineFile: (song) => song.path);
    await handler.start([local, local], 0);
    await handler.enqueue(remote, next: true);
    expect(audio.run, hasLength(1));
    expect(resolved, [local]);
    audio.emit(ProcessingState.completed);
    await flush();
    expect(handler.current, remote);
    expect(resolved, [local, remote]);
    await handler.start([local, local], 0, initialRepeat: RepeatMode.one);
    expect(audio.sources.last, Uri.file(local.path!));
    expect(audio.run, hasLength(1));
  });

  final tagged = Track(
    id: 'g',
    title: 'G',
    artist: 'A',
    sampleRateHz: 48000,
    replayGain: ReplayGain.parse({'trackGain': -6}),
  );

  test('ReplayGain 默认关闭，增益不改变用户音量，静音切歌后恢复，停止重置', () async {
    final levels = <double>[];
    final sub = handler.volumeStream.listen(levels.add);
    addTearDown(sub.cancel);
    await handler.setVolume(.8);
    await player.start([tagged, local], 0);
    expect(handler.replayGainEnabled, isFalse);
    expect(audio.volume, .8);
    await handler.setReplayGainEnabled(true);
    expect(audio.volume, closeTo(.40095, .0001));
    expect(handler.volume, .8);
    await handler.toggleMute();
    await player.skipToNext();
    expect(audio.volume, 0);
    await handler.toggleMute();
    expect(audio.volume, .8);
    await player.skipToPrevious();
    expect(audio.volume, closeTo(.40095, .0001));
    await handler.setReplayGainEnabled(false);
    expect(audio.volume, .8);
    await handler.setReplayGainEnabled(true);
    await player.stop();
    expect(audio.volume, .8);
    expect(levels, [.8, 0, .8]);
  });

  test('专辑增益回退受峰值与播放器范围约束，无标签不沿用', () async {
    final album = Track(
      id: 'album',
      title: 'A',
      artist: 'A',
      replayGain: ReplayGain.parse({'albumGain': 6, 'albumPeak': .8}),
    );
    await handler.setReplayGainEnabled(true);
    await handler.setVolume(.4);
    await player.start([album, local], 0);
    expect(audio.volume, .5);
    await handler.setVolume(.9);
    expect(audio.volume, 1);
    await player.skipToNext();
    expect(audio.volume, .9);
  });

  testWidgets('淡化中开启 ReplayGain 撤销副路，异常标签和音量不破坏限幅', (tester) async {
    Track song(Map<String, Object> tags) => Track(
      id: local.id,
      title: local.title,
      artist: local.artist,
      path: local.path,
      duration: local.duration,
      replayGain: ReplayGain.parse(tags),
    );
    final deck = _Audio();
    handler = PlaybackHandler(
      audio,
      (song) async => source(song),
      offlineFile: (song) => song.path,
      createDeck: () => deck,
    );
    handler.setCrossfade(4);
    await handler.setVolume(.4);
    await handler.start(
      [
        song({'trackGain': 60, 'trackPeak': -1, 'albumPeak': 16}),
        song({'trackGain': 'Infinity', 'albumGain': 6, 'albumPeak': 16}),
        song({'trackGain': double.nan, 'albumGain': -61}),
      ],
      0,
      initialPosition: const Duration(seconds: 48),
    );
    await tester.pump(Duration.zero);
    expect([audio.volume, deck.volume], [.2, .2]);
    await handler.setReplayGainEnabled(true);
    expect(deck.disposed, isTrue);
    deck.plays.single.completeError(StateError('cancelled'));
    await tester.pump(const Duration(milliseconds: 40));
    expect(handler.error, isNull);
    expect(audio.volume, closeTo(.798105, .000001)); // +6 dB maximum
    await handler.setVolume(double.nan);
    await handler.setVolume(double.infinity);
    expect(handler.volume, .4);
    await handler.setVolume(2);
    expect([handler.volume, audio.volume], [1, 1]);
    await handler.skipToNext();
    expect(audio.volume, 1 / 16);
    await handler.setVolume(-1);
    await handler.skipToNext();
    expect(audio.volume, 0);
    await handler.toggleMute();
    expect(audio.volume, 1);
    await handler.stop();
  });

  test('手动渐变不更改用户音量，静音和切歌撤销旧渐变', () async {
    await handler.start(songs, 0);
    expect(handler.smooth, isFalse);
    await handler.setVolume(.8);
    handler.setSmooth(true);
    final fade = player.manualToggle();
    await Future<void>.delayed(const Duration(milliseconds: 55));
    expect(audio.volume, inExclusiveRange(0, .8));
    expect(handler.volume, .8);
    await fade;
    expect(player.playing, isFalse);
    await player.manualToggle();
    expect(player.playing, isTrue);
    expect(audio.volume, .8);
    final old = player.manualToggle();
    await handler.toggleMute();
    await player.skipToNext();
    await old;
    expect(player.playing, isTrue);
    expect(audio.volume, 0);
    await handler.toggleMute();
    expect(audio.volume, .8);
  });

  test('淡出期间系统播放指令撤销待执行的暂停', () async {
    await handler.start(songs, 0);
    handler.setSmooth(true);
    final pending = player.manualToggle();
    await handler.play();
    await pending;
    expect(handler.playing, isTrue);
    expect(audio.plays, hasLength(1));
  });

  test('原生队列进入重复歌曲后不继承上一首的淡出和暂停', () async {
    final queue = PlaybackHandler(
      audio,
      (song) async => source(song),
      offlineFile: (song) => song.path,
    );
    await queue.start([local, local], 0);
    await queue.setVolume(.6);
    queue.setSmooth(true);
    final pending = queue.manualToggle();
    await Future<void>.delayed(const Duration(milliseconds: 45));
    audio.emit(ProcessingState.ready, currentIndex: 1);
    await flush();
    await pending;
    expect(queue.index, 1);
    expect(queue.playing, isTrue);
    expect(audio.volume, .6);
  });

  test('手动淡出时来电立即暂停，结束后不抢播', () async {
    await player.start(songs, 0);
    handler.setSmooth(true);
    final pending = player.manualToggle();
    await handler.onInterruption(
      AudioInterruptionEvent(true, AudioInterruptionType.pause),
    );
    expect(player.playing, isFalse);
    await handler.onInterruption(
      AudioInterruptionEvent(false, AudioInterruptionType.pause),
    );
    await pending;
    expect(player.playing, isFalse);
    expect(audio.plays, hasLength(1));
  });

  testWidgets('系统均衡器仅发送当前有效会话，拒绝旧编号', (tester) async {
    final sessions = StreamController<int?>.broadcast();
    addTearDown(sessions.close);
    int? id;
    final opened = <Object?>[];
    const channel = MethodChannel('app.openm/effects');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'open') opened.add(call.arguments);
      return true;
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SystemEqualizer(sessions: sessions.stream, current: () => id),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final eq = find.text('系统均衡器');
    expect(eq, findsNothing);
    sessions.add(id = 42);
    await tester.pumpAndSettle();
    await tester.tap(eq);
    await tester.pump();
    expect(opened, [42]);
    id = 99;
    await tester.tap(eq);
    await tester.pumpAndSettle();
    expect(opened, [42]);
    expect(find.text('当前无法打开系统均衡器'), findsOneWidget);
    sessions.add(id = 0);
    await tester.pumpAndSettle();
    expect(eq, findsNothing);
  });

  testWidgets('音质面板开关实时生效，随切歌更新来源标签', (tester) async {
    await player.start([tagged, remote], 0);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AudioQualityPanel(player: player)),
      ),
    );
    expect(find.textContaining('48 kHz'), findsOneWidget);
    await tester.tap(find.text('播放与暂停渐变'));
    await tester.pumpAndSettle();
    expect(handler.smooth, isTrue);
    expect(handler.replayGainEnabled, isFalse);
    await tester.tap(find.text('ReplayGain'));
    await tester.pumpAndSettle();
    expect(handler.replayGainEnabled, isTrue);
    expect(audio.volume, closeTo(.5012, .0001));
    await player.skipToNext();
    await tester.pump();
    expect(find.textContaining('暂无音质信息'), findsOneWidget);
    expect(audio.volume, 1);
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

  test('applyDefaultRepeat 仅在空闲未播放时应用默认循环模式，播放中不覆盖当前模式', () async {
    expect(player.repeat, RepeatMode.off);
    handler.applyDefaultRepeat(RepeatMode.shuffle);
    expect(player.repeat, RepeatMode.shuffle);
    handler.applyDefaultRepeat(RepeatMode.all);
    expect(player.repeat, RepeatMode.all);

    await player.start(songs, 0);
    expect(player.current, local);
    expect(player.repeat, RepeatMode.all);

    handler.applyDefaultRepeat(RepeatMode.one);
    expect(player.repeat, RepeatMode.all);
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

  test('缓冲时退到后台、暂停和退出服务同步保存在线与离线断点', () async {
    final home = Directory.systemTemp.createTempSync('openm-buffering-');
    addTearDown(() => home.deleteSync(recursive: true));
    final db = Library.open(home);
    addTearDown(db.dispose);
    db.cacheTrack(
      remote,
      (File(db.cachePath(remote))..writeAsBytesSync([1])).path,
    );
    final online = db.openHistory('session', (song) => song.key == remote.key);
    final history = PlaybackHistory(handler, db, currentHistory: () => online);
    addTearDown(history.dispose);
    void check(int seconds) {
      expect(db.bookmark?.position.inSeconds, seconds);
      expect(online.resume.read()?.position.inSeconds, seconds);
    }

    await player.start([remote, remote], 1);
    audio.tick(const Duration(seconds: 16));
    await flush();
    audio.emit(ProcessingState.buffering);
    await flush();
    expect(player.buffering, isTrue);
    expect(handler.playbackState.value.updatePosition, player.position);
    check(16);
    audio.position = const Duration(seconds: 17);
    history.didChangeAppLifecycleState(AppLifecycleState.inactive);
    check(17);
    audio.position = const Duration(seconds: 18);
    await handler.onBecomingNoisy();
    expect(handler.playbackState.value.updatePosition, player.position);
    check(18);
    await handler.play();
    audio.emit(ProcessingState.buffering);
    await flush();
    audio.position = const Duration(seconds: 19);
    await handler.endSession();
    check(19);
    expect(db.bookmark?.index, 1);
    expect(online.resume.read()?.index, 1);
    expect(online.recent.single.key, remote.key);
  });

  test('原生换曲沿用旧时钟：更长的下一首不继承前曲的在线和离线断点', () async {
    final home = Directory.systemTemp.createTempSync('openm-clock-');
    addTearDown(() => home.deleteSync(recursive: true));
    final db = Library.open(home);
    addTearDown(db.dispose);
    const length = Duration(seconds: 12);
    const next = Track(
      id: '2',
      title: '下一首',
      artist: '甲',
      duration: minute,
      source: MusicSource.netease,
    );
    for (final song in [remote, next]) {
      final copy = File(db.cachePath(song))..writeAsBytesSync([1]);
      db.cacheTrack(song, copy.path);
    }
    final online = db.openHistory(
      'session',
      (song) => song.source == remote.source,
    );
    handler = PlaybackHandler(
      audio,
      (song) async => (uri: Uri.file(db.cachePath(song)), duration: length),
      offlineFile: db.cachePath,
    );
    final history = PlaybackHistory(handler, db, currentHistory: () => online);
    addTearDown(history.dispose);
    await handler.start([remote, next], 0);
    audio.emit(ProcessingState.ready, currentIndex: 0, duration: length);
    await flush();
    audio.advanceWithOldClock(1, minute);
    await flush();
    expect(db.bookmark?.index, 1);
    expect(db.bookmark?.position, Duration.zero);
    expect(online.resume.read()?.index, 1);
    expect(online.resume.read()?.position, Duration.zero);
    history.didChangeAppLifecycleState(AppLifecycleState.inactive);
    expect(db.bookmark?.position, Duration.zero);
    expect(online.recent.first.key, next.key);
    audio.position = const Duration(milliseconds: 2700);
    audio.emit(ProcessingState.ready, currentIndex: 1, duration: minute);
    await flush();
    await handler.pause();
    expect(db.bookmark?.position, audio.position);
    expect(online.resume.read()?.position, audio.position);
  });

  test('原生预排项只有缓冲、从未就绪时不写入历史或覆盖续播', () async {
    final home = Directory.systemTemp.createTempSync('openm-unplayed-');
    addTearDown(() => home.deleteSync(recursive: true));
    final db = Library.open(home);
    addTearDown(db.dispose);
    const other = Track(
      id: '2',
      title: '下一首',
      artist: '甲',
      source: MusicSource.netease,
    );
    for (final song in [remote, other]) {
      db.cacheTrack(
        song,
        (File(db.cachePath(song))..writeAsBytesSync([1])).path,
      );
    }
    final online = db.openHistory(
      'session',
      (song) => song.source == remote.source,
    );
    handler = PlaybackHandler(
      audio,
      (song) async => (uri: Uri.file(db.cachePath(song)), duration: minute),
      offlineFile: db.cachePath,
    );
    final history = PlaybackHistory(handler, db, currentHistory: () => online);
    addTearDown(history.dispose);
    await handler.start([remote, other], 0);
    expect(audio.run, hasLength(2));
    audio.emit(ProcessingState.buffering, currentIndex: 1);
    await flush();
    expect(handler.current, other);
    await handler.endSession();
    expect(online.recent.single.key, remote.key);
    expect(online.resume.read()?.index, 0);
    expect(db.bookmark?.index, 0);
  });

  test('成功播放才记录在线历史，退出保留进度，清空队列不抹掉独立离线书签', () async {
    final home = Directory.systemTemp.createTempSync('openm-online-');
    addTearDown(() => home.deleteSync(recursive: true));
    final db = Library.open(home);
    addTearDown(db.dispose);
    const offline = Track(
      id: 'cached',
      title: 'cached',
      artist: 'A',
      source: MusicSource.kugou,
    );
    db.cacheTrack(
      offline,
      (File(db.cachePath(offline))..writeAsBytesSync([1])).path,
    );
    db.savePlayback([offline], 0, minute, RepeatMode.one);
    final online = db.openHistory(
      'session',
      (song) => song.source == MusicSource.netease,
    );
    final observer = PlaybackHistory(handler, db, currentHistory: () => online);
    addTearDown(observer.dispose);
    resolve = (_) async => throw const MusicError('音源暂不可用');
    await handler.start(songs, 1);
    await flush();
    expect(online.recent, isEmpty);
    expect(online.resume.read(), isNull);
    resolve = (track) async => source(track);
    await handler.play();
    await flush();
    audio.tick(const Duration(seconds: 23));
    await handler.endSession();
    expect(handler.current, isNull);
    final saved = online.resume.read()!;
    expect(saved.tracks.single.key, remote.key);
    expect(saved.position.inSeconds, 23);
    expect(online.recent.single.key, remote.key);
    await handler.restore(saved);
    await flush();
    expect(handler.current?.key, remote.key);
    await handler.stop();
    expect(online.resume.read(), isNull);
    expect(online.recent.single.key, remote.key);
    expect(db.bookmark!.position, minute);
    await handler.stop();
    expect(db.bookmark!.position, minute);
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

  group('Android 车载系统媒体', () {
    late AndroidCatalog catalog;
    late Track song;
    late Completer<AndroidCatalog?> ready;
    setUp(() async {
      final dir = Directory.systemTemp.createTempSync('vehicle-controls-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final library = Library.open(dir);
      addTearDown(library.dispose);
      await library.importFiles([makeWave(dir).path]);
      song = library.tracks.single;
      final services = AndroidConnections(
        library,
        client: () => MockClient((_) async => fail('不应请求网络')),
      );
      addTearDown(services.leave);
      services.enter(await services.probe(ServiceProfile.local));
      catalog = services.catalog;
      ready = Completer<AndroidCatalog?>();
      handler.androidCatalog = ready.future;
      handler.updateAndroidTrackLabel('Track');
      resolve = catalog.resolve;
    });

    // AudioService.init is process-wide. Exercise the real plugin callbacks
    // once, with only the native ends of its two channels replaced.
    test('插件通道从首次浏览到系统控制和停止，共用脱敏队列', () async {
      const client = MethodChannel(
        'com.ryanheise.audio_service.client.methods',
      );
      const channel = MethodChannel(
        'com.ryanheise.audio_service.handler.methods',
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final refreshed = Completer<void>();
      String? watch;
      final sent = <MethodCall>[];
      Future<dynamic> native(
        String method, [
        Map<String, Object?> args = const {},
      ]) async {
        final reply = await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall(method, args)),
          null,
        );
        return channel.codec.decodeEnvelope(reply!);
      }

      dynamic last(String method, String key) =>
          sent.lastWhere((call) => call.method == method).arguments[key];
      late Future<dynamic> first;
      messenger.setMockMethodCallHandler(client, (call) async {
        sent.add(call);
        // Android can flush requests before configure returns to the builder.
        first = native('getChildren', {
          'parentMediaId': 'root',
          'options': null,
        });
        return null;
      });
      messenger.setMockMethodCallHandler(channel, (call) async {
        sent.add(call);
        if (call.method == 'notifyChildrenChanged' &&
            call.arguments['parentMediaId'] == watch &&
            !refreshed.isCompleted) {
          refreshed.complete();
        }
        return null;
      });
      addTearDown(() {
        channel.setMethodCallHandler(null);
        messenger.setMockMethodCallHandler(client, null);
        messenger.setMockMethodCallHandler(channel, null);
      });
      await AudioService.init(
        builder: () => handler,
        config: playbackServiceConfig,
        cacheManager: _NoArtwork(),
      );
      final config = last('configure', 'config');
      expect(
        config['androidBrowsableRootExtras']['android.media.browse.SEARCH_SUPPORTED'],
        isTrue,
      );
      expect(config['fastForwardInterval'], 10000);
      expect(config['rewindInterval'], 10000);
      final prefs = AppPreferences()..setLanguage(AppLanguage.en);
      addTearDown(prefs.dispose);
      catalog.bindAndroid(prefs, handler.updateAndroidTrackLabel);
      addTearDown(catalog.unbindAndroid);
      ready.complete(catalog);
      final root = (await first)['children'] as List;
      expect(root.last['title'], 'Offline');
      expect(root.last['playable'], isFalse);
      final folder = root.last['id'];
      final page = await native('getChildren', {'parentMediaId': folder});
      final item = page['children'].single;
      expect(item['playable'], isTrue);
      final byId = {'mediaId': item['id']};
      expect((await native('getMediaItem', byId))['mediaItem'], item);
      final query = {
        'query': song.artist,
        'extras': {'ignored': secret},
      };
      expect((await native('search', query))['mediaItems'].single, item);
      expect(item.toString(), isNot(contains(song.path!)));
      expect(item['id'], matches(RegExp(r'^[a-f0-9]{32}$')));
      expect(audio.plays, isEmpty);

      // Ignore the initial notification emitted by the plugin on subscribe.
      await flush();
      watch = folder;
      sent.clear();
      prefs.setLanguage(AppLanguage.ja);
      await refreshed.future.timeout(const Duration(seconds: 3));
      expect(
        sent
            .where((c) => c.method == 'notifyChildrenChanged')
            .map((c) => c.arguments['parentMediaId']),
        containsAll(['root', 'recent', folder]),
      );
      await native('playFromMediaId', {'mediaId': song.path});
      expect(audio.plays, isEmpty);
      await native('playFromMediaId', byId);
      await flush();
      final queue = last('setQueue', 'queue');
      expect(queue.single['id'], matches(RegExp(r'^[a-f0-9]{32}$')));
      expect(last('setMediaItem', 'mediaItem')['id'], queue.single['id']);
      final state = last('setState', 'state');
      expect(state['queueIndex'], 0);
      expect(state['playing'], isTrue);
      expect(
        state['systemActions'],
        containsAll([
          MediaAction.seek.index,
          MediaAction.fastForward.index,
          MediaAction.rewind.index,
          MediaAction.skipToQueueItem.index,
          MediaAction.playFromSearch.index,
          MediaAction.playFromMediaId.index,
        ]),
      );
      await native('click', {'button': MediaButton.media.index});
      await native('seek', {'position': 375000});
      await flush();
      expect(last('setState', 'state')['updatePosition'], 375);
      await native('fastForward');
      expect(player.position, song.duration);
      await native('rewind');
      expect(player.position, Duration.zero);
      expect(player.playing, isFalse);
      await native('playFromSearch', query);
      expect(audio.sources, List.filled(2, Uri.file(song.path!)));
      await native('onNotificationDeleted');
      await flush();
      expect(last('setQueue', 'queue'), isEmpty);
      expect(last('setState', 'state')['playing'], isFalse);
      expect(sent.where((call) => call.method == 'stopService'), hasLength(1));
      final outgoing = sent.map((call) => call.arguments).join();
      expect(outgoing, isNot(contains(song.path!)));
      expect(outgoing, isNot(contains(secret)));
    });

    test('点播等待期间的暂停、停止、中断、输出断开、退出使旧命令失效', () async {
      final id = catalog.search(song.title).single.id;
      for (final cancel in [
        handler.pause,
        handler.stop,
        handler.onBecomingNoisy,
        handler.endSession,
        () => handler.onInterruption(
          AudioInterruptionEvent(true, AudioInterruptionType.pause),
        ),
      ]) {
        for (final byId in [true, false]) {
          final pending = Completer<AndroidCatalog?>();
          handler.androidCatalog = pending.future;
          final play = byId
              ? handler.playFromMediaId(id)
              : handler.playFromSearch(song.title);
          final lookup = handler.getMediaItem(id);
          await cancel();
          pending.complete(catalog);
          await play;
          await handler.onInterruption(
            AudioInterruptionEvent(false, AudioInterruptionType.pause),
          );
          expect((await lookup)?.title, song.title);
          expect(player.current, isNull);
          expect(audio.sources, isEmpty);
          expect(audio.plays, isEmpty);
        }
      }
    });

    test('手机选歌优先于等待中的点播，不影响并发浏览和搜索', () async {
      final play = handler.playFromSearch(song.title);
      final browse = handler.getChildren(AudioService.browsableRootId);
      final search = handler.search(song.artist);
      resolve = (track) async => source(track);
      await player.start([local], 0);
      ready.complete(catalog);
      await play;
      expect(await browse, hasLength(4));
      expect((await search).single.title, song.title);
      expect(player.current, same(local));
      expect(audio.sources, [Uri.file(local.path!)]);
      expect(audio.plays, hasLength(1));
    });

    test('快进快退基于当前进度并限制在曲内，暂停时不触发播放', () async {
      ready.complete(catalog);
      await handler.fastForward();
      await handler.rewind();
      expect(handler.mediaItem.value, isNull);
      resolve = (track) async => source(track);
      await player.start([local, local], 0);
      expect(
        handler.playbackState.value.systemActions,
        containsAll([MediaAction.fastForward, MediaAction.rewind]),
      );
      audio.position = const Duration(seconds: 7);
      await handler.fastForward();
      expect(player.position, const Duration(seconds: 17));
      await handler.pause();
      await handler.rewind();
      expect(
        handler.playbackState.value.updatePosition,
        const Duration(seconds: 7),
      );
      await handler.rewind();
      expect(player.position, Duration.zero);
      await handler.seek(const Duration(seconds: 48));
      await handler.fastForward();
      expect(player.position, local.duration);
      expect(player.index, 0);
      expect(player.playing, isFalse);
      expect(audio.plays, hasLength(1));
      await handler.stop();
      expect(
        handler.playbackState.value.systemActions,
        isNot(contains(MediaAction.fastForward)),
      );
    });

    test('点播、按键和手机共用队列，暂停后输出断开不恢复', () async {
      var selections = 0;
      handler.addListener(() {
        if (handler.playbackState.value.processingState ==
            AudioProcessingState.loading) {
          selections++;
        }
      });
      final first = handler.playFromSearch(song.artist);
      final last = handler.playFromMediaId(
        catalog.search(song.title).single.id,
      );
      ready.complete(catalog);
      await Future.wait([first, last]);
      expect(selections, 1);
      expect(audio.sources, [Uri.file(song.path!)]);
      expect(audio.plays, hasLength(1));
      expect(player.current?.key, song.key);
      expect(
        handler.playbackState.value.systemActions,
        containsAll([
          MediaAction.playFromMediaId,
          MediaAction.playFromSearch,
          MediaAction.playPause,
          MediaAction.seek,
          MediaAction.skipToQueueItem,
        ]),
      );
      await handler.click();
      expect(player.playing, isFalse);
      await handler.click();
      expect(player.playing, isTrue);
      final begin = AudioInterruptionEvent(true, AudioInterruptionType.pause);
      final end = AudioInterruptionEvent(false, AudioInterruptionType.pause);
      await handler.onInterruption(begin);
      await handler.onInterruption(end);
      await handler.onInterruption(end);
      expect(audio.plays, hasLength(3));
      await handler.onInterruption(begin);
      await handler.onBecomingNoisy();
      await handler.onInterruption(end);
      expect(handler.playbackState.value.playing, isFalse);
      expect(audio.plays, hasLength(3));
      await handler.stop();
      expect(handler.queue.value, isEmpty);
      expect(handler.mediaItem.value, isNull);
    });

    test('系统队列按位置切换重复歌曲，语言更新保留匿名 ID、进度与暂停状态', () async {
      ready.complete(catalog);
      const hidden = Track(
        id: 'private',
        title: '/private/name',
        artist: 'Bearer test',
        album: 'token=test',
        path: '/private/file',
        duration: minute,
      );
      resolve = (track) async => source(track);
      await player.start([hidden, local, hidden], 0);
      final ids = handler.queue.value.map((it) => it.id).toList();
      expect(ids.toSet(), hasLength(3));
      expect(ids, everyElement(matches(RegExp(r'^[a-f0-9]{32}$'))));
      expect(handler.mediaItem.value?.title, 'Track');
      await handler.click(MediaButton.next);
      expect(player.index, 1);
      expect(handler.mediaItem.value?.id, ids[1]);
      await handler.click(MediaButton.previous);
      expect(player.index, 0);
      await handler.skipToQueueItem(2);
      await handler.skipToQueueItem(3);
      expect(handler.playbackState.value.queueIndex, 2);
      await handler.pause();
      const position = Duration(seconds: 12);
      await handler.seek(position);
      final queue = player.tracks;
      handler.updateAndroidTrackLabel('曲');
      final item = handler.mediaItem.value!;
      expect(item.id, ids[2]);
      expect(item.title, '曲');
      expect(item.artist, isEmpty);
      expect(item.album, isEmpty);
      expect(item.artUri, isNull);
      expect(item.extras, isNull);
      expect(handler.queue.value.map((it) => it.id), ids);
      expect(handler.queue.value.map((it) => it.title), [
        '曲',
        local.title,
        '曲',
      ]);
      expect(player.tracks, same(queue));
      expect(player.position, position);
      expect(handler.playbackState.value.updatePosition, position);
      expect(player.playing, isFalse);
      expect(audio.plays, hasLength(4));
    });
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

  test('iOS 通话中断同步系统播放状态，仅在原来播放且允许时续播一次', () async {
    final begin = AudioInterruptionEvent(true, AudioInterruptionType.unknown);
    final allowed = AudioInterruptionEvent(false, AudioInterruptionType.pause);
    await player.start(songs, 0);
    await handler.seek(const Duration(seconds: 7));
    final current = handler.mediaItem.value;
    await handler.onInterruption(begin);
    final paused = handler.playbackState.value;
    expect(paused.playing, isFalse);
    expect(paused.controls, contains(MediaControl.play));
    expect(paused.updatePosition, const Duration(seconds: 7));
    await handler.onInterruption(allowed);
    await handler.onInterruption(allowed);
    final resumed = handler.playbackState.value;
    expect(resumed.playing, isTrue);
    expect(resumed.controls, contains(MediaControl.pause));
    expect(resumed.queueIndex, 0);
    expect(handler.mediaItem.value, same(current));
    expect(resolved, [local]);
    expect(audio.plays, hasLength(2));

    await handler.pause();
    await handler.onInterruption(begin);
    await handler.onInterruption(allowed);
    expect(handler.playbackState.value.playing, isFalse);
    expect(audio.plays, hasLength(2));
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
  test('重复的系统中断开始事件不丢失原恢复意图', () async {
    final begin = AudioInterruptionEvent(true, AudioInterruptionType.pause);
    final end = AudioInterruptionEvent(false, AudioInterruptionType.pause);
    await player.start(songs, 0);
    await handler.onInterruption(begin);
    await handler.onInterruption(begin);
    await handler.onInterruption(end);
    expect(player.playing, isTrue);
    expect(audio.plays, hasLength(2));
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

  test('手动暂停或耳机断开后，迟到的播放事件不能抢播或触发自动切歌', () async {
    for (final pause in [handler.pause, handler.onBecomingNoisy]) {
      await player.start(songs, 0);
      await pause();
      final count = audio.plays.length;
      final states = <bool>[];
      void record() => states.add(player.playing);
      handler.addListener(record);
      for (final state in [ProcessingState.buffering, ProcessingState.ready]) {
        audio.emit(state, playing: true);
        await flush();
        expect(player.playing, isFalse);
        expect(handler.playbackState.value.playing, isFalse);
        expect(audio.playerEvent.playing, isFalse);
      }
      audio.emit(ProcessingState.completed);
      await flush();
      handler.removeListener(record);
      expect(states, isNot(contains(true)));
      expect(player.current, local);
      expect(audio.plays, hasLength(count));
    }
  });

  test('原生预排跨到重复项时，旧位置的来电恢复意图失效', () async {
    handler = PlaybackHandler(
      audio,
      (song) async => source(song),
      offlineFile: (song) => song.path,
    );
    for (final latePlay in [false, true]) {
      await handler.start([local, local], 0);
      final count = audio.plays.length;
      await handler.onInterruption(
        AudioInterruptionEvent(true, AudioInterruptionType.pause),
      );
      audio.emit(ProcessingState.ready, playing: latePlay, currentIndex: 1);
      await flush();
      expect(handler.index, 1);
      expect(audio.playerEvent.playing, isFalse);
      await handler.onInterruption(
        AudioInterruptionEvent(false, AudioInterruptionType.pause),
      );
      expect(handler.playing, isFalse);
      expect(audio.plays, hasLength(count));
    }
  });

  test('来电后补报末曲结束，恢复音频焦点不从头重播', () async {
    await player.start(songs, 1);
    await handler.onInterruption(
      AudioInterruptionEvent(true, AudioInterruptionType.pause),
    );
    audio.emit(ProcessingState.completed, playing: false);
    await flush();
    await handler.onInterruption(
      AudioInterruptionEvent(false, AudioInterruptionType.pause),
    );
    expect(player.playing, isFalse);
    expect(audio.plays, hasLength(1));
    await handler.play();
    expect(player.playing, isTrue);
    expect(audio.plays, hasLength(2));
  });

  test('后选先到：旧解析成功或失败都不干扰最新选择', () async {
    final first = Completer<Playable>();
    final second = Completer<Playable>();
    resolve = (track) => first.future;
    final a = player.start(songs, 0);
    await flush();
    expect(player.busy, isTrue);
    expect(player.buffering, isFalse);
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

  test('连续 2000 次切歌与周期中断不重复跳歌或丢失队列', () async {
    await player.start(songs, 0);
    await player.cycleRepeat();
    for (var i = 1; i <= 2000; i++) {
      audio.emit(ProcessingState.completed);
      audio.emit(ProcessingState.completed);
      await flush();
      if (i % 50 == 0) {
        await handler.onInterruption(
          AudioInterruptionEvent(true, AudioInterruptionType.pause),
        );
        expect(player.playing, isFalse);
        await handler.onInterruption(
          AudioInterruptionEvent(false, AudioInterruptionType.pause),
        );
      }
      expect(player.current, songs[i % songs.length]);
      expect(player.playing, isTrue);
      expect(player.error, isNull);
    }
    expect(player.tracks, songs);
    expect(resolved, hasLength(2001));
    await player.stop();
    await flush();
    expect(player.current, isNull);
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
    expect(player.buffering, isTrue);
    expect(player.playbackIssue, isNull);
    audio.emit(ProcessingState.ready, duration: tick);
    await flush();
    expect(player.duration, tick);
    expect(handler.mediaItem.value?.duration, tick);
    expect(player.busy, isFalse);
    expect(changes, 2);
  });

  test('Navidrome 签名流经过代理，401 脱敏，重试命中缓存时不再请求', () async {
    const song = Track(
      id: 'nas',
      title: '海',
      artist: '甲',
      source: MusicSource.subsonic,
    );
    var calls = 0;
    await http.runWithClient(
      () async {
        await player.start([song], 0);
      },
      () => MockClient((request) async {
        calls++;
        expect(request.url.toString(), secret);
        return http.Response('Bearer private', 401);
      }),
    );
    expect(calls, 1);
    expect(audio.sources, isEmpty);
    expect(player.playbackIssue, PlaybackIssue.access);
    expect(
      handler.playbackState.value.errorMessage,
      PlaybackIssue.access.message,
    );
    resolve = (_) async => source(local);
    await player.toggle();
    expect(audio.sources.single, source(local).uri);
    expect(player.playbackIssue, isNull);
    expect(handler.playbackState.value.errorMessage, isNull);
  });

  for (final eventFirst in [false, true]) {
    test('签名流首次连接中断仅重试一次，保留断点，原生错误事件优先=$eventFirst', () async {
      const song = Track(
        id: 'nas',
        title: '海',
        artist: '甲',
        source: MusicSource.subsonic,
      );
      const point = Duration(seconds: 12);
      audio.reportStreamError = eventFirst;
      var calls = 0;
      await http.runWithClient(
        () => player.start([song], 0, initialPosition: point),
        () => MockClient((request) async {
          if (++calls == 1) throw http.ClientException('private', request.url);
          return http.Response.bytes(
            [1, 2],
            200,
            headers: {'content-type': 'audio/mpeg'},
          );
        }),
      );
      expect(calls, 2);
      expect(resolved, [song, song]);
      expect(player.position, point);
      expect(audio.plays, hasLength(1));
      expect(player.playbackIssue, isNull);
      expect(handler.playbackState.value.errorMessage, isNull);
    });
  }

  test('签名流原生错误不等待挂起的加载，迟到异常不终止新播放', () async {
    const song = Track(
      id: 'nas',
      title: '海',
      artist: '甲',
      source: MusicSource.subsonic,
    );
    final stale = Completer<Duration?>();
    audio.reportStreamError = true;
    audio.nextLoad = stale.future;
    var calls = 0;
    final loading = http.runWithClient(
      () => player.start([song], 0),
      () => MockClient((_) async {
        if (++calls == 1) return http.Response(secret, 503);
        return http.Response.bytes([1, 2], 200);
      }),
    );
    // Only the second load can finish: the first is still held by stale.
    await loading.timeout(const Duration(seconds: 5));
    expect(calls, 2);
    expect(player.playbackIssue, isNull);
    expect(player.busy, isFalse);
    expect(audio.plays, hasLength(1));
    stale.completeError(PlayerException(1, secret, 0));
    await flush();
    expect(player.error, isNull);
    expect(player.playing, isTrue);
  });

  test('签名流连续超时只重试一次，拒绝访问与限流不重试，系统错误始终脱敏', () async {
    const song = Track(
      id: 'nas',
      title: '海',
      artist: '甲',
      source: MusicSource.subsonic,
    );
    for (final (status, issue, attempts) in [
      (504, PlaybackIssue.timeout, 2),
      (403, PlaybackIssue.access, 1),
      (429, PlaybackIssue.server, 1),
    ]) {
      var calls = 0;
      await http.runWithClient(
        () => player.start([song, local], 0),
        () => MockClient((_) async {
          calls++;
          return http.Response(secret, status);
        }),
      );
      expect(calls, attempts);
      expect(player.current, song);
      expect(player.playbackIssue, issue);
      expect(player.error, issue.message);
      expect(handler.playbackState.value.errorMessage, issue.message);
      expect(audio.plays, isEmpty);
    }
  });

  test('未知错误不推断断网，中文混合令牌也不传给系统', () async {
    for (final entry in <Object, PlaybackIssue>{
      const MusicError('认证失败 Bearer private'): PlaybackIssue.unknown,
      const MusicError(secret, issue: PlaybackIssue.missing):
          PlaybackIssue.missing,
      TimeoutException(secret): PlaybackIssue.timeout,
      const SocketException(secret): PlaybackIssue.connection,
    }.entries) {
      resolve = (_) async => throw entry.key;
      await player.start(songs, 1);
      expect(player.playbackIssue, entry.value);
      expect(handler.playbackState.value.errorMessage, entry.value.message);
      await player.stop();
      expect(player.playbackIssue, isNull);
    }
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

  test('断流后进度与系统一致，重试解析失败后再按播放仍从断点恢复', () async {
    const point = Duration(seconds: 23);
    final positions = <Duration>[];
    final subscription = player.positionStream.listen(positions.add);
    addTearDown(subscription.cancel);
    await player.start(songs, 1);
    audio.position = point;
    audio.emit(ProcessingState.idle, errorCode: 1);
    await flush();
    expect(player.position, point);
    expect(positions.last, point);
    expect(handler.playbackState.value.updatePosition, point);
    expect(player.playing, isFalse);
    resolve = (_) async => throw const MusicError('暂无音源');
    await player.toggle();
    expect(player.position, point);
    resolve = (track) async => source(track);
    await handler.play();
    expect(audio.initialPositions.last, point);
    expect(resolved, [remote, remote, remote]);
    expect(player.playing, isTrue);
    expect(player.error, isNull);
  });

  for (final beforeTimeout in [false, true]) {
    testWidgets('弱网重试与来电交错，结束后只恢复原位置一次，来电先于超时=$beforeTimeout', (tester) async {
      initPlayer();
      const point = Duration(seconds: 24);
      final pending = Completer<Playable>();
      resolve = (track) async =>
          resolved.length == 1 ? pending.future : source(track);
      final start = player.start([remote, remote], 1, initialPosition: point);
      await tester.pump();
      final begin = AudioInterruptionEvent(true, AudioInterruptionType.pause);
      final end = AudioInterruptionEvent(false, AudioInterruptionType.pause);
      if (beforeTimeout) await handler.onInterruption(begin);
      pending.completeError(TimeoutException(secret));
      await tester.pump();
      if (!beforeTimeout) await handler.onInterruption(begin);
      await handler.onInterruption(begin);
      await tester.pump(const Duration(seconds: 1));
      await start;
      expect(player.playing, isFalse);
      expect(audio.plays, isEmpty);
      expect(resolved, [remote]);
      await handler.onInterruption(end);
      await handler.onInterruption(end);
      expect(resolved, [remote, remote]);
      expect(player.index, 1);
      expect(player.position, point);
      expect(audio.initialPositions.single, point);
      expect(audio.plays, hasLength(1));
      expect(handler.playbackState.value.playing, isTrue);
      expect(player.error, isNull);
    });
  }

  testWidgets('中断结束只使用剩下的一次重试，再失败不会无限重连', (tester) async {
    initPlayer();
    resolve = (_) async => throw TimeoutException(secret);
    final start = player.start(songs, 1);
    await tester.pump();
    await handler.onInterruption(
      AudioInterruptionEvent(true, AudioInterruptionType.pause),
    );
    await tester.pump(const Duration(seconds: 1));
    await start;
    final end = AudioInterruptionEvent(false, AudioInterruptionType.pause);
    final resume = handler.onInterruption(end);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await resume;
    await handler.onInterruption(end);
    expect(resolved, [remote, remote]);
    expect(player.playbackIssue, PlaybackIssue.timeout);
    expect(audio.plays, isEmpty);
  });

  testWidgets('来电后主动暂停、耳机断开、停止或退出服务均取消待执行的弱网重试', (tester) async {
    initPlayer();
    final begin = AudioInterruptionEvent(true, AudioInterruptionType.pause);
    final end = AudioInterruptionEvent(false, AudioInterruptionType.pause);
    resolve = (_) async => throw TimeoutException(secret);
    for (final duringBackoff in [false, true]) {
      for (final cancel in [
        handler.pause,
        handler.onBecomingNoisy,
        handler.stop,
        handler.endSession,
      ]) {
        resolved.clear();
        final start = player.start(songs, 1);
        await tester.pump();
        await handler.onInterruption(begin);
        if (duringBackoff) await cancel();
        await tester.pump(const Duration(seconds: 1));
        await start;
        if (!duringBackoff) await cancel();
        await handler.onInterruption(end);
        expect(resolved, [remote]);
        expect(player.playing, isFalse);
        expect(audio.plays, isEmpty);
      }
    }
  });

  testWidgets('反复断流重试保留重复项断点，退避期间手动暂停不会抢播', (tester) async {
    initPlayer();
    const queue = [remote, local, remote];
    await player.start(queue, 2);
    for (var i = 0; i < 100; i++) {
      final point = Duration(seconds: 1 + i % 55);
      audio.tick(point);
      await tester.pump();
      audio.emit(ProcessingState.idle, errorCode: 1);
      await tester.pump();
      expect(player.position, point);
      expect(player.playing, isFalse);
      var attempts = 0;
      resolve = (track) async {
        if (++attempts == 1) throw TimeoutException('offline');
        return source(track);
      };
      final retry = handler.play();
      await tester.pump();
      final pause = i.isEven;
      if (pause) await handler.pause();
      await tester.pump(const Duration(seconds: 1));
      await retry;
      if (pause) {
        expect(player.playing, isFalse);
        expect(attempts, 1);
        await handler.play();
      }
      expect(attempts, 2);
      expect(player.index, 2);
      expect(audio.initialPositions.last, point);
      expect(player.playing, isTrue);
      expect(player.error, isNull);
    }
    expect(player.tracks, queue);
    await player.stop();
  });

  test('重试同曲保留播完暂停，不自动播放下一首', () async {
    await player.start(songs, 0);
    handler.setSleepTimer(afterTrack: true);
    audio.position = const Duration(seconds: 12);
    audio.emit(ProcessingState.idle, errorCode: 1);
    await flush();
    await player.toggle();
    expect(handler.sleepAfterTrack, isTrue);
    audio.emit(ProcessingState.completed);
    await flush();
    expect(player.playing, isFalse);
    expect(handler.sleepAfterTrack, isFalse);
    expect(resolved, [local, local]);
  });

  test('原生错误清零时使用最近进度，回拖后不沿用更晚的断点', () async {
    await player.start(songs, 1);
    audio.tick(const Duration(seconds: 35));
    await flush();
    await player.seek(const Duration(seconds: 8));
    audio.position = Duration.zero;
    audio.emit(ProcessingState.idle, errorCode: 1);
    await flush();
    await player.toggle();
    expect(audio.initialPositions.last, const Duration(seconds: 8));
  });

  test('错误断点不跨队列项，越界、停止与重新选曲均从零开始', () async {
    await player.start([remote, remote], 0);
    audio.position = const Duration(seconds: 15);
    audio.plays.single.completeError(StateError(secret));
    await flush();
    expect(player.position.inSeconds, 15);
    await player.skipToNext();
    expect(player.index, 1);
    expect(audio.initialPositions.last, Duration.zero);
    audio.position = minute;
    audio.emit(ProcessingState.idle, errorCode: 1);
    await flush();
    await player.toggle();
    expect(audio.initialPositions.last, Duration.zero);
    audio.position = const Duration(seconds: 12);
    audio.emit(ProcessingState.idle, errorCode: 1);
    await flush();
    await player.stop();
    expect(player.position, Duration.zero);
    await player.start(songs, 1);
    expect(audio.initialPositions.last, Duration.zero);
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
  test('队列按出现位置编辑，系统队列同步，删除暂停的当前歌曲不会偷播', () async {
    await player.start([local, local, remote], 1);
    audio.tick(const Duration(seconds: 9));
    handler.move(1, 2);
    expect(player.index, 2);
    handler.move(0, 2);
    expect(player.index, 1);
    await handler.enqueue(remote, next: true);
    await handler.enqueue(local);
    expect(player.tracks, [remote, local, remote, local, local]);
    await handler.removeAt(0);
    expect(player.index, 0);
    expect(handler.playbackState.value.queueIndex, 0);
    expect(
      handler.queue.value.map((i) => i.id),
      player.tracks.map((i) => i.key),
    );
    expect(player.position, const Duration(seconds: 9));
    expect(audio.plays, hasLength(1));
    await handler.pause();
    await handler.removeAt(0);
    expect(player.current, remote);
    expect(player.playing, isFalse);
    expect(audio.plays, hasLength(1));
    while (player.current != null) {
      await handler.removeAt(0);
    }
    expect(handler.queue.value, isEmpty);
  });

  test('移到下一首按出现位置重排，不重载、不抢播、不清除睡眠设置', () async {
    await player.start([remote, _third, local, remote], 2);
    audio.tick(const Duration(seconds: 19));
    await handler.pause();
    handler.setSleepTimer(afterTrack: true);
    final original = player.tracks;
    for (final slot in [-1, 4, 2, 3]) {
      handler.moveNext(slot);
    }
    expect(player.tracks, same(original));
    handler.moveNext(0);
    expect(player.tracks, [_third, local, remote, remote]);
    expect(player.index, 1);
    expect(handler.nextQueueIndex, 2);
    expect(handler.playbackState.value.queueIndex, 1);
    expect(
      handler.queue.value.map((t) => t.id),
      player.tracks.map((t) => t.key),
    );
    expect(handler.position.inSeconds, 19);
    expect(handler.playing, isFalse);
    expect(handler.sleepAfterTrack, isTrue);
    expect(resolved, [local]);
    expect(audio.plays, hasLength(1));
    await player.skipToNext();
    expect(player.current, remote);
    expect(player.index, 2);
  });

  test('移到下一首撤销旧原生预排，自动衔接选择的队列项', () async {
    handler = PlaybackHandler(
      audio,
      (t) async => source(t),
      offlineFile: (t) => t.path,
    );
    await handler.start([local, local, _third, remote], 0);
    expect(audio.run, hasLength(3));
    handler.moveNext(3);
    expect(audio.run, hasLength(1));
    expect(handler.tracks, [local, remote, local, _third]);
    expect(audio.plays, hasLength(1));
    audio.emit(ProcessingState.completed);
    await flush();
    expect(handler.current, remote);
    expect(handler.index, 1);
  });

  test('随机移到下一首只调整本轮，保留可回退的上一轮、重复项与续播', () async {
    await handler.restore((
      tracks: [local, remote, local, _third],
      index: 1,
      position: const Duration(seconds: 11),
      repeat: RepeatMode.shuffle,
      shuffle: (indices: [0, 2, 1, 3, 0, 1, 3, 2], cursor: 5),
    ));
    final tracks = handler.tracks;
    final before = handler.shuffleSnapshot!;
    handler.moveNext(2);
    expect(handler.tracks, same(tracks));
    expect(handler.nextQueueIndex, 2);
    expect(handler.index, 1);
    expect(handler.position.inSeconds, 11);
    expect(audio.plays, hasLength(1));
    expect(before.indices, [0, 2, 1, 3, 0, 1, 3, 2]);
    final saved = handler.shuffleSnapshot!;
    expect(saved.indices, [0, 2, 1, 3, 0, 1, 2, 3]);
    expect(saved.cursor, 5);
    await handler.stop();
    await handler.restore((
      tracks: tracks,
      index: 1,
      position: const Duration(seconds: 11),
      repeat: RepeatMode.shuffle,
      shuffle: saved,
    ));
    await handler.skipToNext();
    expect(handler.index, 2);
    await handler.skipToPrevious();
    expect(handler.index, 1);
    handler.moveNext(0);
    expect(handler.nextQueueIndex, 0);
    expect(handler.shuffleSnapshot!.indices, [0, 2, 1, 3, 1, 0, 2, 3]);
    expect(handler.shuffleSnapshot!.cursor, 4);
    await handler.skipToNext();
    expect(handler.index, 0);
  });

  test('随机移到下一首遇到跨轮相邻位置冲突，前进和回退都不连播同一项', () async {
    await handler.restore((
      tracks: [local, remote, local],
      index: 1,
      position: Duration.zero,
      repeat: RepeatMode.shuffle,
      shuffle: (indices: [2, 0, 1, 0, 1, 2], cursor: 4),
    ));
    // The previous round used to end on the new first item.
    handler.moveNext(0);
    expect(handler.nextQueueIndex, 0);
    await handler.skipToPrevious();
    expect(handler.index, isNot(1));
    await handler.skipToNext();
    expect(handler.index, 1);
    await handler.skipToNext();
    expect(handler.index, 0);

    await handler.restore((
      tracks: [local, remote, local],
      index: 0,
      position: Duration.zero,
      repeat: RepeatMode.shuffle,
      shuffle: (indices: [0, 1, 2, 1, 0, 2], cursor: 0),
    ));
    // The following round used to start on the new last item.
    handler.moveNext(2);
    await handler.skipToNext();
    expect(handler.index, 2);
    await handler.skipToNext();
    expect(handler.index, 1);
    await handler.skipToNext();
    expect(handler.index, isNot(1));
  });

  test('分页未返回时移到下一首，不额外翻页，既有单曲循环仍优先', () async {
    final client = _Catalog();
    final pages = SongPages(client);
    await pages.load();
    await handler.startPaged(pages, 0);
    expect(handler.nextQueueIndex, isNull);
    await handler.enqueue(remote);
    await handler.enqueue(local);
    handler.moveNext(2);
    await handler.setRepeatMode(AudioServiceRepeatMode.one);
    client.more.complete([_third]);
    await flush();
    expect(client.calls, [('', 0), ('', 2)]);
    expect(handler.tracks, [local, local, remote, _third]);
    audio.emit(ProcessingState.completed);
    await flush();
    expect(handler.index, 0);
    await handler.skipToNext();
    expect(handler.index, 1);
    expect(handler.current, local);
  });

  test('随机队列改序、下一首插播和断点恢复保留当前轮的实际顺序', () async {
    await player.start(
      [local, local, local],
      2,
      initialRepeat: RepeatMode.shuffle,
    );
    await handler.enqueue(remote, next: true);
    handler.move(3, 0);
    await handler.removeAt(1);
    await player.skipToNext();
    expect(player.current, remote);
    final snapshot = handler.shuffleSnapshot!;
    final saved = (
      tracks: player.tracks,
      index: player.index,
      position: const Duration(seconds: 9),
      repeat: player.repeat,
      shuffle: snapshot,
    );
    await player.stop();
    await handler.restore(saved);
    expect(player.position, saved.position);
    await player.skipToPrevious();
    expect(player.index, snapshot.indices.first);
    await player.skipToNext();
    expect(player.current, remote);
    await player.skipToNext();
    expect(player.index, snapshot.indices.last);
  });

  testWidgets('播完本首优先于循环，定时到期暂停保留进度，停止清除定时', (tester) async {
    // Subscribe to synchronous native events in the widget's fake clock zone.
    initPlayer();
    await player.start(songs, 0, initialRepeat: RepeatMode.one);
    handler.setSleepTimer(afterTrack: true);
    audio.emit(ProcessingState.completed);
    await tester.pump();
    expect(player.playing, isFalse);
    expect(handler.sleepAfterTrack, isFalse);
    expect(audio.plays, hasLength(1));
    await handler.play();
    audio.tick(const Duration(seconds: 6));
    handler.setSleepTimer(duration: minute);
    await tester.pump(minute);
    expect(player.playing, isFalse);
    expect(player.position, const Duration(seconds: 6));
    expect(handler.sleepDeadline, isNull);
    handler.setSleepTimer(duration: minute);
    await handler.stop();
    expect(handler.sleepDeadline, isNull);
  });

  test('分页预取只拉一次，跨页去重并沿用搜索，等待时暂停不偷播', () async {
    final client = _Catalog();
    final pages = SongPages(client, query: '春');
    await pages.load();
    await handler.startPaged(pages, 0);
    expect(handler.hasQueueTail, isTrue);
    audio.emit(ProcessingState.completed);
    await flush();
    expect(handler.busy, isTrue);
    await handler.pause();
    client.more.complete([local, _third]);
    await flush();
    expect(client.calls, [('春', 0), ('春', 2)]);
    expect(pages.songs, [local]);
    expect(player.tracks, [local, _third]);
    expect(player.current, _third);
    expect(player.playing, isFalse);
    expect(handler.hasQueueTail, isFalse);
    expect(audio.plays, hasLength(1));
  });

  test('暂停后锁屏跨页切歌遇到来电，翻页和中断结束均不抢播', () async {
    final begin = AudioInterruptionEvent(true, AudioInterruptionType.pause);
    final end = AudioInterruptionEvent(false, AudioInterruptionType.pause);
    for (final endFirst in [false, true]) {
      final client = _Catalog();
      final pages = SongPages(client);
      await pages.load();
      await handler.startPaged(pages, 0);
      await handler.pause();
      final count = audio.plays.length;
      final next = handler.skipToNext();
      await handler.onInterruption(begin);
      if (endFirst) await handler.onInterruption(end);
      client.more.complete([_third]);
      await next;
      expect(handler.current, _third);
      expect(audio.plays, hasLength(count));
      if (!endFirst) await handler.onInterruption(end);
      expect(handler.playing, isFalse);
      expect(handler.playbackState.value.playing, isFalse);
      expect(audio.plays, hasLength(count));
    }
  });

  test('来电中主动跨页换曲，旧中断结束不能重播上一首或取消换曲', () async {
    final client = _Catalog();
    final pages = SongPages(client);
    await pages.load();
    await handler.startPaged(pages, 0);
    await handler.onInterruption(
      AudioInterruptionEvent(true, AudioInterruptionType.pause),
    );
    final next = handler.skipToNext();
    await handler.onInterruption(
      AudioInterruptionEvent(false, AudioInterruptionType.pause),
    );
    expect(audio.plays, hasLength(1));
    client.more.complete([_third]);
    await next;
    expect(player.current, _third);
    expect(player.playing, isTrue);
    expect(audio.plays, hasLength(2));
  });

  test('手动切到下一页后拔耳机，即便首曲还在解析也不得发声', () async {
    final client = _Catalog();
    final pages = SongPages(client);
    await pages.load();
    final first = Completer<Playable>();
    resolve = (song) async => song == local ? first.future : source(song);
    final starting = handler.startPaged(pages, 0);
    await flush();
    final next = handler.skipToNext();
    await handler.onBecomingNoisy();
    client.more.complete([_third]);
    await next;
    first.complete(source(local));
    await starting;
    expect(player.current, _third);
    expect(player.playing, isFalse);
    expect(audio.plays, isEmpty);
  });

  test('移除随机模式当前项前进至原下一项，保留已播放顺序', () async {
    await handler.restore((
      tracks: [local, remote, _third],
      index: 0,
      position: Duration.zero,
      repeat: RepeatMode.shuffle,
      shuffle: (indices: [1, 0, 2], cursor: 1),
    ));
    await handler.removeAt(0);
    expect(handler.current, _third);
    await handler.skipToPrevious();
    expect(handler.current, remote);
  });

  test('自然播完等待空白末页时来电，结束后不重播末曲', () async {
    final client = _Catalog();
    final pages = SongPages(client);
    await pages.load();
    await handler.startPaged(pages, 0);
    audio.emit(ProcessingState.completed);
    await flush();
    await handler.onInterruption(
      AudioInterruptionEvent(true, AudioInterruptionType.pause),
    );
    client.more.complete([]);
    await flush();
    await handler.onInterruption(
      AudioInterruptionEvent(false, AudioInterruptionType.pause),
    );
    expect(player.playing, isFalse);
    expect(
      handler.playbackState.value.processingState,
      AudioProcessingState.completed,
    );
    expect(audio.plays, hasLength(1));
  });

  test('请求的最后一页为空时原生层也进入暂停', () async {
    final client = _Catalog();
    final pages = SongPages(client);
    await pages.load();
    await handler.startPaged(pages, 0);
    audio.emit(ProcessingState.completed);
    await flush();
    client.more.complete([]);
    await flush();
    expect(handler.playing, isFalse);
    expect(audio.playerEvent.playing, isFalse);
    expect(handler.busy, isFalse);
    expect(handler.error, isNull);
  });

  test('翻页中的用户换队列、停止优先于旧请求', () async {
    for (final stop in [false, true]) {
      final client = _Catalog();
      final pages = SongPages(client);
      await pages.load();
      await handler.startPaged(pages, 0);
      audio.emit(ProcessingState.completed);
      await flush();
      if (stop) {
        await handler.stop();
      } else {
        await handler.start([remote], 0);
      }
      client.more.complete([_third]);
      await flush();
      expect(player.tracks, stop ? isEmpty : equals([remote]));
      expect(handler.hasQueueTail, isFalse);
    }
  });

  test('翻页失败可在当前边界重试，不重复播放上一首', () async {
    final client = _Catalog();
    final pages = SongPages(client);
    await pages.load();
    await handler.startPaged(pages, 0);
    client.more.completeError(const MusicError('连接超时'));
    await flush();
    client.more = Completer<List<Track>>();
    audio.emit(ProcessingState.completed);
    await flush();
    client.more.completeError(const MusicError('连接超时'));
    await flush();
    expect(player.error, '连接超时');
    client.more = Completer<List<Track>>()..complete([_third]);
    await handler.play();
    expect(player.current, _third);
    expect(player.error, isNull);
    expect(resolved, [local, _third]);
  });

  testWidgets('自然切歌只重试瞬态错误一次，跳过失败项；手选和拒绝访问不连跳', (tester) async {
    // Subscribe to synchronous native events in the widget's fake clock zone.
    initPlayer();
    resolve = (song) async {
      if (song == remote) throw TimeoutException('timeout');
      return source(song);
    };
    await player.start([local, remote, _third], 0);
    audio.emit(ProcessingState.completed);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(resolved, [local, remote, remote, _third]);
    expect(player.current, _third);
    expect(player.error, isNull);
    resolve = (song) async {
      if (song == remote) throw const MusicError('身份验证失败');
      return source(song);
    };
    await player.start([local, remote, _third], 0);
    audio.emit(ProcessingState.completed);
    await tester.pump();
    expect(player.error, '身份验证失败');
    expect(player.current, remote);
    expect(resolved, [local, remote, remote, _third, local, remote]);
  });

  testWidgets('连续网络故障最多跳过两项，到达上限后停在失败歌曲供手动重试', (tester) async {
    initPlayer();
    resolve = (song) async {
      if (song == remote) throw const MusicError('连接超时', retryable: true);
      return source(song);
    };
    await player.start([local, remote, remote, remote, _third], 0);
    audio.emit(ProcessingState.completed);
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(player.index, 3);
    expect(player.error, '连接超时');
    expect(player.playing, isFalse);
    expect(resolved.where((track) => track == remote), hasLength(6));
    resolve = (song) async => source(song);
    await handler.play();
    expect(player.index, 3);
    expect(player.error, isNull);
  });

  testWidgets('网络退避过程中切歌使旧重试失效', (tester) async {
    resolve = (song) async {
      if (song == remote) throw const MusicError('连接超时', retryable: true);
      return source(song);
    };
    unawaited(player.start(songs, 1));
    await tester.pump();
    await player.skipToQueueItem(0);
    await tester.pump(const Duration(seconds: 1));
    expect(resolved, [remote, local]);
    expect(player.current, local);
    expect(player.error, isNull);
  });

  testWidgets('只预解析下一首，暂停取消计划，正常切歌复用结果', (tester) async {
    final prefetcher = PlaybackHandler(audio, (song) async {
      resolved.add(song);
      return source(song);
    }, prepareAhead: const Duration(seconds: 12));
    await prefetcher.start(songs, 0);
    await tester.pump(const Duration(seconds: 37));
    expect(resolved, [local]);
    await prefetcher.pause();
    await tester.pump(const Duration(seconds: 2));
    expect(resolved, [local]);
    await prefetcher.play();
    await prefetcher.seek(const Duration(seconds: 40));
    await tester.pump(const Duration(seconds: 1));
    expect(resolved, songs);
    expect(audio.sources, hasLength(1));
    audio.emit(ProcessingState.completed);
    await tester.pump();
    expect(resolved, songs);
    expect(audio.sources, hasLength(2));
    await prefetcher.stop();
  });
}

class _Audio extends Fake implements AudioPlayer {
  @override
  double volume = 1;
  @override
  Future<void> setVolume(double value) async {
    volume = value;
  }

  final sources = <Uri>[];
  bool disposed = false;
  final initialPositions = <Duration?>[];
  final plays = <Completer<void>>[];
  // just_audio publishes synchronously, including inside stop() and pause().
  // An asynchronous fake masks reentrant commands on the completion event.
  final _events = StreamController<PlayerEvent>.broadcast(sync: true);
  final _positions = StreamController<Duration>.broadcast();
  Future<Duration?>? nextLoad;
  bool reportStreamError = false;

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
    int? currentIndex,
  }) {
    playerEvent = PlayerEvent(
      playing: playing ?? playerEvent.playing,
      playbackEvent: PlaybackEvent(
        processingState: state,
        duration: duration,
        updatePosition: position,
        currentIndex: currentIndex,
        errorCode: errorCode,
        errorMessage: errorCode == null ? null : secret,
      ),
    );
    _events.add(playerEvent);
  }

  // The native index can advance before the Apple backend refreshes its
  // clock. just_audio then extrapolates position from the previous item.
  void advanceWithOldClock(int index, Duration duration) {
    final old = playerEvent.playbackEvent;
    position = old.duration!;
    playerEvent = playerEvent.copyWith(
      playbackEvent: old.copyWith(currentIndex: index, duration: duration),
    );
    _events.add(playerEvent);
  }

  void tick(Duration value) {
    position = value;
    _positions.add(value);
    emit(ProcessingState.ready);
  }

  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> items, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) async {
    run = items.toList();
    position = initialPosition ?? Duration.zero;
    emit(ProcessingState.ready, currentIndex: initialIndex);
    return null;
  }

  List<AudioSource> run = [];
  @override
  List<AudioSource> get audioSources => run;
  @override
  Future<void> removeAudioSourceRange(int start, int end) async {
    run.removeRange(start, end);
  }

  @override
  Future<Duration?> setAudioSource(
    AudioSource audioSource, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    run = [audioSource];
    if (audioSource is StreamAudioSource) {
      try {
        await (await audioSource.request()).stream.drain<void>();
      } on MusicError {
        // The native decoder only sees a loopback URL and a generic failure.
        if (reportStreamError) emit(ProcessingState.idle, errorCode: 1);
        if (nextLoad case final delayed?) {
          nextLoad = null;
          return delayed;
        }
        throw PlayerException(1, secret, 0);
      }
      position = initialPosition ?? Duration.zero;
      emit(ProcessingState.ready);
      return null;
    }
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
    // Promotion may already have closed the old player in the widget clock.
    if (disposed) return;
    disposed = true;
    await _events.close();
    await _positions.close();
  }
}

const _third = Track(id: '3', title: '晚春', artist: '丙', path: '/music/c.mp3');

class _Catalog extends Fake implements LibraryServer {
  final calls = <(String, int)>[];
  var more = Completer<List<Track>>();

  @override
  Future<({List<Track> songs, int nextOffset, bool hasMore})> songPage({
    int offset = 0,
    int limit = 100,
    String query = '',
  }) async {
    calls.add((query, offset));
    if (offset == 0) return (songs: [local], nextOffset: 2, hasMore: true);
    return (songs: await more.future, nextOffset: 4, hasMore: false);
  }
}
