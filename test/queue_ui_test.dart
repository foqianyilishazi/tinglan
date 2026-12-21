import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/track.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/ui/now_playing.dart';
import 'package:openm/ui/style.dart';
import 'package:openm/ui/tracks.dart';

const _song = Track(id: 'x', title: '潮汐', artist: '听澜');

class _Player extends Fake
    with ChangeNotifier
    implements QueuePlayer, PagedPlayer {
  @override
  List<Track> tracks = [_song];
  @override
  int index = 0;
  @override
  Track? get current => tracks.isEmpty ? null : tracks[index];
  @override
  bool playing = true;
  @override
  bool busy = false;
  @override
  Duration position = Duration.zero;
  @override
  Duration? duration;
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  RepeatMode repeat = RepeatMode.off;
  @override
  String? error;
  @override
  bool hasQueueTail = false;
  @override
  DateTime? sleepDeadline;
  @override
  bool sleepAfterTrack = false;

  final added = <(Track, bool)>[];
  final removed = <int>[];
  final moves = <(int, int)>[];
  int next = 0;
  int? selected;
  @override
  Future<void> skipToQueueItem(int index) async {
    selected = index;
  }

  @override
  Future<void> enqueue(Track song, {bool next = false}) async {
    added.add((song, next));
  }

  @override
  Future<void> removeAt(int index) async {
    removed.add(index);
    tracks.removeAt(index);
    notifyListeners();
  }

  @override
  void move(int from, int to) {
    moves.add((from, to));
    tracks.insert(to, tracks.removeAt(from));
    notifyListeners();
  }

  @override
  Future<void> skipToNext() async {
    next++;
  }

  @override
  void setSleepTimer({Duration? duration, bool afterTrack = false}) {
    sleepDeadline = duration == null
        ? null
        : DateTime(2026, 1, 1, 20).add(duration);
    sleepAfterTrack = afterTrack;
    notifyListeners();
  }
}

void main() {
  late _Player player;
  late Library library;
  late Directory temp;
  late Gateway gateway;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tinglan-queue-');
    library = Library.open(temp);
    gateway = Gateway(() => '');
    player = _Player();
  });
  tearDown(() {
    player.dispose();
    gateway.close();
    library.dispose();
    temp.deleteSync(recursive: true);
  });

  Future<void> launch(
    WidgetTester tester, {
    bool small = false,
    ValueChanged<int>? onPlay,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = small
        ? const Size(320, 568)
        : const Size(720, 820);
    addTearDown(tester.view.reset);
    if (small) {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(small ? Brightness.dark : Brightness.light),
        home: Scaffold(
          body: onPlay == null
              ? null
              : CustomScrollView(
                  slivers: [
                    Songs(
                      [_song],
                      player,
                      library: library,
                      gateway: gateway,
                      onPlay: onPlay,
                    ),
                  ],
                ),
          bottomNavigationBar: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListenableBuilder(
                listenable: player,
                builder: (_, _) =>
                    MiniPlayer(player, library, gateway: gateway),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('完整页源文件信息只显示已知音频格式，未知格式不冒充可用音质', (tester) async {
    player.tracks = [
      const Track(id: '1', title: '晨曦', artist: '听澜', path: '/import/1.flac'),
    ];
    await launch(tester, small: true);
    await tap(tester, find.text('晨曦'));
    expect(find.text('源文件 · FLAC'), findsOneWidget);
    expect(
      const Track(
        id: '2',
        title: '歌',
        artist: '听澜',
        fileFormat: 'untrusted',
        bitrateKbps: -1,
      ).audioDetails,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('分页点歌优先走回调，末首启用下一首，歌曲菜单区分插播与追加', (tester) async {
    int? selected;
    player.hasQueueTail = true;
    await launch(tester, onPlay: (i) => selected = i);
    await tap(tester, find.byType(SongRow));
    expect(selected, 0);
    await tap(tester, find.byTooltip('下一首'));
    expect(player.next, 1);
    await tap(tester, find.byTooltip('播放队列'));
    expect(find.text('播放队列 · 1+'), findsOneWidget);
    await tap(tester, find.byTooltip('关闭队列'));
    for (final action in ['下一首播放', '添加到队列']) {
      await tap(tester, find.byTooltip('歌曲选项'));
      await tap(tester, find.text(action));
    }
    expect(player.added, [(_song, true), (_song, false)]);
  });

  testWidgets('重复项队列按下标拖动、移除；清空最后一首收起播放页', (tester) async {
    player.tracks = [_song, _song, _song];
    await launch(tester);
    await tap(tester, find.text('潮汐'));
    await tap(tester, find.byTooltip('播放队列'));
    final handles = find.byTooltip('拖动排序');
    expect(handles, findsNWidgets(3));
    await tester.timedDragFrom(
      tester.getCenter(handles.first),
      Offset(0, tester.getSize(find.byType(SongRow).first).height * 3),
      const Duration(milliseconds: 450),
    );
    await tester.pumpAndSettle();
    expect(player.moves, [(0, 2)]);
    for (final i in [1, 1, 0]) {
      await tap(tester, find.byTooltip('从队列移除').at(i));
    }
    expect(player.removed, [1, 1, 0]);
    expect(find.byType(ReorderableListView), findsNothing);
    expect(find.byTooltip('收起播放器'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  const cached = Track(
    id: 'one',
    title: '离线曲目',
    artist: '甲',
    source: MusicSource.subsonic,
  );
  File makeCache() {
    final file = File(library.cachePath(cached))..writeAsBytesSync([1]);
    library.cacheTrack(cached, file.path);
    return file;
  }

  testWidgets('小屏离线筛选保持暂停、原队列和重复项位置', (tester) async {
    makeCache();
    player.tracks = [_song, cached, _song, cached];
    player.playing = false;
    player.hasQueueTail = true;
    await launch(tester, small: true);
    await tap(tester, find.byTooltip('播放队列'));
    await tap(tester, find.text('仅看离线歌曲'));
    expect(find.text('离线曲目'), findsNWidgets(2));
    expect(find.byTooltip('拖动排序'), findsNothing);
    expect(player.playing, isFalse);
    expect(player.selected, isNull);
    await tap(tester, find.text('离线曲目').last);
    expect(player.selected, 3);
    expect(player.tracks, [_song, cached, _song, cached]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('筛选中缓存完成不抢播，文件被移除后不发起播放', (tester) async {
    player.tracks = [_song, cached];
    await launch(tester);
    await tap(tester, find.byTooltip('播放队列'));
    await tap(tester, find.text('仅看离线歌曲'));
    expect(find.text('当前队列没有可离线播放的歌曲'), findsOneWidget);
    final file = makeCache();
    await tester.pumpAndSettle();
    expect(player.selected, isNull);
    file.deleteSync();
    await tap(tester, find.text('离线曲目'));
    expect(player.selected, isNull);
    expect(find.text('文件已移除，请重新下载或导入'), findsOneWidget);
    await tap(tester, find.byTooltip('定位当前歌曲'));
    expect(find.byType(ReorderableListView), findsOneWidget);
  });

  testWidgets('队列小屏大字自动定位当前歌曲，离开当前位置后可再次定位', (tester) async {
    player.tracks = List.generate(
      1000,
      (n) => Track(id: '$n', title: '歌曲$n', artist: '听澜'),
    );
    player.index = 800;
    await launch(tester, small: true);
    await tap(tester, find.byTooltip('播放队列'));
    final list = find.byType(ReorderableListView);
    final selected = find
        .descendant(of: list, matching: find.text('歌曲800'))
        .hitTestable();
    expect(selected, findsOneWidget);
    await tester.drag(list, const Offset(0, -420));
    await tester.pumpAndSettle();
    expect(selected, findsNothing);
    await tap(tester, find.byTooltip('定位当前歌曲'));
    expect(selected, findsOneWidget);
    await tap(tester, find.byTooltip('关闭队列'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('睡眠定时小屏大字可设置、切换到播完暂停和取消', (tester) async {
    await launch(tester, small: true);
    await tap(tester, find.text('潮汐'));
    final timer = find.byTooltip('睡眠定时');
    await tap(tester, timer);
    await tap(tester, find.text('30 分钟'));
    expect(find.text('20:30 暂停'), findsOneWidget);
    await tap(tester, timer);
    await tap(tester, find.text('播完当前歌曲'));
    expect(player.sleepDeadline, isNull);
    expect(find.text('播完本首暂停'), findsOneWidget);
    await tap(tester, timer);
    await tap(tester, find.text('取消定时'));
    expect(player.sleepAfterTrack, isFalse);
    expect(find.text('播完本首暂停'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
