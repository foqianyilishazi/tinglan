import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/resume.dart';
import 'package:openm/core/track.dart';
import 'package:openm/main.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/ui/shell.dart';
import 'package:sqlite3/sqlite3.dart';

class _Player extends Fake with ChangeNotifier implements RestorablePlayer {
  @override
  List<Track> tracks = [];
  @override
  int index = -1;
  @override
  Track? get current => index < 0 ? null : tracks[index];
  @override
  Duration? get duration => current?.duration;
  @override
  bool get playing => current != null;
  @override
  bool get busy => false;
  @override
  String? get error => null;
  @override
  RepeatMode get repeat => RepeatMode.off;

  PlaybackBookmark? restored;
  @override
  Future<void> restore(PlaybackBookmark saved) async {
    restored = saved;
  }

  @override
  Future<void> start(
    List<Track> tracks,
    int index, {
    Duration initialPosition = Duration.zero,
    RepeatMode? initialRepeat,
  }) async {
    this.tracks = tracks;
    this.index = index;
    notifyListeners();
  }
}

void main() {
  late Directory home;
  late Library db;
  late _Player player;

  setUp(() {
    home = Directory.systemTemp.createTempSync('tinglan-collection-');
    db = Library.open(home);
    player = _Player();
  });
  tearDown(() {
    db.dispose();
    player.dispose();
    home.deleteSync(recursive: true);
  });

  void reopen() {
    db.dispose();
    db = Library.open(home);
  }

  Track cache(
    String id, {
    String artist = 'A',
    String album = '日落',
    int? number,
    int? disc,
    MusicSource source = MusicSource.netease,
  }) {
    final song = Track(
      id: id,
      title: '歌曲 $id',
      artist: artist,
      album: album,
      source: source,
      trackNumber: number,
      discNumber: disc,
    );
    final file = File(db.cachePath(song))..writeAsBytesSync([1]);
    db.cacheTrack(song, file.path);
    return song;
  }

  test('原有本地历史按时间迁移；缓存同 ID 按来源区分，忽略未缓存歌曲，移除和清空不会回填', () async {
    db.dispose();
    final raw = sqlite3.open('${home.path}/library.sqlite');
    // Simulate a library created before recent_plays existed.
    raw.execute('DROP TABLE recent_plays');
    for (final item in [('a', 20), ('b', 10)]) {
      final id = '${item.$1 * 64}.mp3';
      File('${home.path}/music/$id').writeAsBytesSync([1]);
      raw.execute('INSERT INTO tracks VALUES(?,?,?,NULL,NULL,0,?)', [
        id,
        item.$1,
        '歌手',
        item.$2,
      ]);
    }
    raw.dispose();
    db = Library.open(home);
    expect(db.recentTracks.map((s) => s.title), ['a', 'b']);
    final original = db.recent!;
    db.toggleFavorite(original);
    db.savePlayback(db.tracks, 0, const Duration(seconds: 20), RepeatMode.all);
    final one = cache('same');
    final other = cache('same', source: MusicSource.kugou);
    db.markPlayed(one);
    db.markPlayed(other);
    final queue = db.recentTracks;
    db.markPlayed(one);
    db.markPlayed(one);
    db.markPlayed(
      const Track(
        id: 'remote',
        title: '网络',
        artist: 'A',
        source: MusicSource.kugou,
      ),
    );
    expect(queue.first.key, other.key);
    expect(db.recent?.key, one.key);
    expect(db.recent?.offlineAvailable, isTrue);
    reopen();
    expect(db.recentTracks.map((t) => t.key).take(2), [one.key, other.key]);
    expect(db.recentTracks, hasLength(4));
    await db.removeCache(one);
    cache('same');
    expect(db.recent?.key, other.key);
    db.remove(db.tracks.singleWhere((song) => song.title == 'b'));
    expect(db.recentTracks.map((s) => s.key), [other.key, original.key]);
    db.clearRecentTracks();
    reopen();
    expect(db.recentTracks, isEmpty);
    expect(db.favorite(original), isTrue);
    expect(db.tracks, hasLength(3));
  });

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> launch(WidgetTester tester, {bool small = false}) async {
    if (small) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
    await tester.pumpWidget(
      OpenM(
        home: Shell(
          library: db,
          player: player,
          gateway: Gateway(() => '', cachedPath: db.cachedPath),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('本机专辑同名分离，艺术家忽略大小写，唱片按碟号及音轨号播放', (tester) async {
    cache('last', artist: ' a ', number: 1, disc: 2);
    cache('first', number: 1);
    cache('second', number: 2);
    cache('other', artist: 'B');
    cache('untagged', artist: '', album: '');
    await launch(tester);
    await tap(tester, find.text('音乐库'));
    await tap(tester, find.text('专辑'));
    expect(find.text('日落'), findsNWidgets(2));
    expect(find.text('未知专辑'), findsOneWidget);
    await tap(tester, find.text('日落').first);
    await tap(tester, find.text('播放全部 · 3 首'));
    expect(player.tracks.map((s) => s.id), ['first', 'second', 'last']);
    await tap(tester, find.byType(BackButton));
    await tap(tester, find.byType(BackButton));
    await tap(tester, find.text('艺术家'));
    expect(find.text('未知歌手'), findsOneWidget);
    await tap(tester, find.text('3 首'));
    await tap(tester, find.text('歌曲 second'));
    expect(player.index, 1);
    expect(player.tracks.map((s) => s.id), ['first', 'second', 'last']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('最近播放只显示本机歌曲，双倍字号下支持取消或清空，保留续播进度', (tester) async {
    final song = cache('01');
    db.markPlayed(song);
    db.savePlayback(
      db.tracks,
      0,
      const Duration(seconds: 12),
      RepeatMode.shuffle,
    );
    reopen();
    await launch(tester, small: true);
    await tap(tester, find.text('继续播放'));
    expect(player.restored?.repeat, RepeatMode.shuffle);
    await tap(tester, find.text('音乐库'));
    await tap(tester, find.text('最近播放'));
    expect(find.textContaining('仅显示本机'), findsOneWidget);
    await tap(tester, find.text('歌曲 01'));
    expect(player.current?.key, song.key);
    await tap(tester, find.byTooltip('清空最近播放'));
    await tap(tester, find.text('取消'));
    expect(db.recentTracks, hasLength(1));
    await tap(tester, find.byTooltip('清空最近播放'));
    await tap(tester, find.text('清空'));
    expect(find.text('还没有播放记录。'), findsOneWidget);
    expect(db.bookmark?.position, const Duration(seconds: 12));
    expect(db.tracks.single.key, song.key);
    expect(player.current?.key, song.key);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320 双倍字号：空状态、长标题、页面打开时新增和删除缓存', (tester) async {
    await launch(tester, small: true);
    await tap(tester, find.text('音乐库'));
    await tap(tester, find.text('专辑'));
    expect(find.textContaining('导入本地音乐或缓存歌曲'), findsOneWidget);
    const name = '非常漫长的专辑名称测试';
    final song = cache('01', artist: '艺术家的名字也很长', album: name);
    await tester.pumpAndSettle();
    await tap(tester, find.text(name));
    await tap(tester, find.text('播放全部 · 1 首'));
    expect(player.current?.key, song.key);
    await tester.runAsync(() => db.removeCache(song));
    await tester.pumpAndSettle();
    expect(find.text('本机已没有这些歌曲。'), findsOneWidget);
    await tap(tester, find.byType(BackButton));
    await tap(tester, find.byType(BackButton));
    await tap(tester, find.text('艺术家'));
    const artist = '艺术家的第二个长名字';
    final second = cache('02', artist: artist, album: name);
    await tester.pumpAndSettle();
    await tap(tester, find.text(artist));
    await tap(tester, find.text('播放全部 · 1 首'));
    expect(player.current?.key, second.key);
    expect(tester.takeException(), isNull);
  });
}
