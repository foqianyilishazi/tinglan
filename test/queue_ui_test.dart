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
  final promoted = <int>[];
  int? scheduled;
  @override
  int? get nextQueueIndex =>
      scheduled ?? (index + 1 < tracks.length ? index + 1 : null);
  int next = 0;
  int? selected;
  int stops = 0;

  void replaceQueue(List<Track> songs) {
    tracks = songs;
    index = 0;
    scheduled = null;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    stops++;
    playing = false;
    replaceQueue([]);
  }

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
    tracks = tracks.toList()..removeAt(index);
    if (this.index > index || this.index == tracks.length) this.index--;
    notifyListeners();
  }

  @override
  void moveNext(int slot) {
    promoted.add(slot);
    scheduled = slot;
    notifyListeners();
  }

  @override
  void move(int from, int to) {
    moves.add((from, to));
    tracks = tracks.toList();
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

  testWidgets('清空队列需要确认，取消及过期的确认都不影响播放', (tester) async {
    player.tracks = [_song, _song];
    player.position = const Duration(seconds: 27);
    await launch(tester, small: true);
    await tap(tester, find.byTooltip('播放队列'));
    await tap(tester, find.byTooltip('停止并清空'));
    expect(player.stops, 0);
    await tap(tester, find.text('取消'));
    expect(player.position.inSeconds, 27);
    expect(player.playing, isTrue);
    expect(player.tracks, [_song, _song]);
    await tap(tester, find.byTooltip('停止并清空'));
    player.replaceQueue([_song, _song]);
    await tester.pumpAndSettle();
    await tap(tester, find.text('停止并清空'));
    expect(player.stops, 0);
    expect(player.tracks, hasLength(2));
    await tap(tester, find.byTooltip('停止并清空'));
    await tap(tester, find.text('停止并清空'));
    expect(player.stops, 1);
    expect(player.tracks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  Future<void> removeRow(WidgetTester tester, int row) async {
    await tap(tester, find.byTooltip('队列操作').at(row));
    await tap(tester, find.text('从队列移除'));
  }

  testWidgets('移除最后一首可取消，原队列被替换后确认不生效', (tester) async {
    await launch(tester, small: true);
    await tap(tester, find.byTooltip('播放队列'));
    await removeRow(tester, 0);
    expect(find.text('清空播放队列？'), findsOneWidget);
    await tap(tester, find.text('取消'));
    expect(player.removed, isEmpty);
    await removeRow(tester, 0);
    player.replaceQueue([_song]);
    await tester.pumpAndSettle();
    await tap(tester, find.text('停止并清空'));
    expect(player.removed, isEmpty);
    expect(player.stops, 0);
    expect(player.playing, isTrue);
    expect(player.tracks, [_song]);
    expect(tester.takeException(), isNull);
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
      await removeRow(tester, i);
    }
    expect(player.removed, [1, 1]);
    expect(player.tracks, [_song]);
    await tap(tester, find.text('停止并清空'));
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

  const moon = Track(id: 'moon', title: '夜航', artist: 'Echo', album: 'Tides');

  Finder queueTitle(String title) =>
      find.descendant(of: find.byType(SongRow), matching: find.text(title));

  Future<void> search(WidgetTester tester, String query) async {
    await tester.enterText(find.byType(TextField), query);
    await tester.pumpAndSettle();
  }

  testWidgets('搜索结果按原位置移到随机下一首，保留查询、重复项和暂停状态', (tester) async {
    player.tracks = [_song, moon, cached, moon];
    player.repeat = RepeatMode.shuffle;
    player.playing = false;
    await launch(tester);
    await tap(tester, find.byTooltip('播放队列'));
    await tap(tester, find.byTooltip('队列内搜索'));
    await search(tester, 'echo');
    final actions = find.byTooltip('队列操作');
    await tap(tester, actions.last);
    await tap(tester, find.text('移到下一首'));
    expect(player.promoted, [3]);
    expect(player.tracks, [_song, moon, cached, moon]);
    expect(player.added, isEmpty);
    expect(player.selected, isNull);
    expect(player.playing, isFalse);
    expect(find.text('2 / 4'), findsOneWidget);
    expect(find.byTooltip('已排为下一首'), findsOneWidget);
    await tap(tester, actions.last);
    expect(find.text('已排为下一首'), findsOneWidget);
    expect(find.text('移到下一首'), findsNothing);
    await tap(tester, find.text('从队列移除'));
    expect(player.removed, [3]);
    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.text('夜航'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('相同内容的新队列不接受旧菜单的下一首或移除操作', (tester) async {
    player.tracks = [_song, moon, moon];
    await launch(tester);
    await tap(tester, find.byTooltip('播放队列'));
    for (final action in ['移到下一首', '从队列移除']) {
      await tap(tester, find.byTooltip('队列操作').last);
      player.replaceQueue([...player.tracks]);
      await tester.pumpAndSettle();
      await tap(tester, find.text(action));
      expect(player.promoted, isEmpty);
      expect(player.removed, isEmpty);
    }
    expect(player.tracks, [_song, moon, moon]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('队列内搜索只筛已加载项，追加后更新，按原位置选中重复歌曲', (tester) async {
    player.tracks = [_song, moon, cached, moon];
    player.hasQueueTail = true;
    player.playing = false;
    await launch(tester);
    await tap(tester, find.byTooltip('播放队列'));
    await tap(tester, find.byTooltip('队列内搜索'));
    for (final query in ['夜航', ' ECHO ', 'tiDes']) {
      await search(tester, query);
      expect(queueTitle('夜航'), findsNWidgets(2));
      expect(find.text('2 / 4+'), findsOneWidget);
      expect(find.text('4'), findsOneWidget);
      expect(find.byTooltip('拖动排序'), findsNothing);
    }
    await search(tester, '没有这首歌');
    expect(find.text('队列里没有匹配的歌曲'), findsOneWidget);
    await tap(tester, find.byTooltip('清空队列搜索'));
    expect(find.byType(SongRow), findsNWidgets(4));
    await search(tester, '夜航');
    player.replaceQueue([...player.tracks, moon]);
    await tester.pumpAndSettle();
    expect(find.text('3 / 5+'), findsOneWidget);
    expect(player.playing, isFalse);
    expect(player.selected, isNull);
    expect(player.added, isEmpty);
    await tap(tester, queueTitle('夜航').last);
    expect(player.selected, 4);
    expect(player.tracks, [_song, moon, cached, moon, moon]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('队列内搜索与离线取交集，键盘弹出仍能操作，定位退出筛选', (tester) async {
    player.tracks = [_song, cached, moon, cached];
    player.playing = false;
    player.hasQueueTail = true;
    await launch(tester, small: true);
    await tap(tester, find.byTooltip('播放队列'));
    await tap(tester, find.byTooltip('队列内搜索'));
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    tester.view.padding = const FakeViewPadding(top: 24);
    await search(tester, '夜航');
    expect(find.byType(FilterChip).hitTestable(), findsOneWidget);
    await tap(tester, find.byType(FilterChip));
    expect(queueTitle('夜航'), findsNothing);
    expect(find.text('0 / 4+'), findsOneWidget);
    await search(tester, '离线');
    final file = makeCache();
    await tester.pumpAndSettle();
    expect(find.text('2 / 4+').hitTestable(), findsOneWidget);
    expect(
      tester.getSize(find.byType(FilterChip)).height,
      greaterThanOrEqualTo(48),
    );
    final visible = queueTitle('离线曲目').hitTestable();
    expect(visible, findsOneWidget);
    final keyboardTop =
        (tester.view.physicalSize.height - tester.view.viewInsets.bottom) /
        tester.view.devicePixelRatio;
    expect(
      tester.getBottomLeft(find.byType(SongRow).first).dy,
      lessThanOrEqualTo(keyboardTop),
      reason: '键盘上方应能完整看到第一首歌的歌名和歌手',
    );
    await tester.drag(visible, const Offset(0, -140));
    await tester.pumpAndSettle();
    expect(find.text('4').hitTestable(), findsOneWidget);
    file.deleteSync();
    await tap(tester, visible);
    expect(player.selected, isNull);
    expect(find.text('文件已移除，请重新下载或导入'), findsOneWidget);
    tester.view.resetViewInsets();
    await tap(tester, find.byTooltip('定位当前歌曲'));
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(ReorderableListView), findsOneWidget);
    expect(player.playing, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('离线失效提示只属于当前命中的歌曲，换词、换队列及重新下载后及时更新', (tester) async {
    player.tracks = [_song, cached, cached];
    final file = makeCache();
    await launch(tester);
    await tap(tester, find.byTooltip('播放队列'));
    await tap(tester, find.byType(FilterChip));
    await tap(tester, find.byTooltip('队列内搜索'));
    await search(tester, '离线');
    file.deleteSync();
    await tap(tester, queueTitle('离线曲目').last);
    final missing = find.text('文件已移除，请重新下载或导入');
    final noMatch = find.text('队列里没有匹配的歌曲');
    expect(missing, findsOneWidget);
    expect(find.byType(SongRow), findsNothing);
    await search(tester, '夜航');
    expect(noMatch, findsOneWidget);
    expect(missing, findsNothing);
    library.markPlayed(cached);
    await tester.pumpAndSettle();
    await search(tester, '甲');
    await tap(tester, find.byType(FilterChip));
    expect(queueTitle('离线曲目'), findsNWidgets(2));
    await tap(tester, find.byType(FilterChip));
    expect(find.byType(SongRow), findsNothing);
    expect(missing, findsOneWidget);
    player.replaceQueue([moon]);
    await tester.pumpAndSettle();
    expect(noMatch, findsOneWidget);
    expect(missing, findsNothing);
    player.replaceQueue([moon, cached]);
    makeCache();
    await tester.pumpAndSettle();
    expect(queueTitle('离线曲目').hitTestable(), findsOneWidget);
    expect(player.selected, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('小屏大字可查看万首命中数并切换离线筛选', (tester) async {
    player.tracks = List.filled(10000, _song);
    player.hasQueueTail = true;
    await launch(tester, small: true);
    await tap(tester, find.byTooltip('播放队列'));
    await tap(tester, find.byTooltip('队列内搜索'));
    await search(tester, '潮汐');
    expect(find.text('10000 / 10000+').hitTestable(), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pumpAndSettle();
    expect(find.text('10000 / 10000+').hitTestable(), findsOneWidget);
    expect(find.byType(FilterChip).hitTestable(), findsOneWidget);
    await tap(tester, find.byType(FilterChip));
    expect(find.text('0 / 10000+'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('万首队列搜索只构建可见行，关闭后回到原位置', (tester) async {
    player.tracks = List.filled(10000, _song)..[30] = moon;
    player.index = 9000;
    await launch(tester);
    await tap(tester, find.byTooltip('播放队列'));
    await tap(tester, find.byTooltip('队列内搜索'));
    await search(tester, '听澜');
    expect(find.byType(SongRow).evaluate().length, lessThan(25));
    await search(tester, 'echo');
    expect(find.text('31'), findsOneWidget);
    await tap(tester, find.byTooltip('关闭队列搜索'));
    final current = find.descendant(
      of: find.byType(ReorderableListView),
      matching: find.byWidgetPredicate((w) => w is SongRow && w.selected),
    );
    expect(current.hitTestable(), findsOneWidget);
    expect(player.selected, isNull);
    expect(tester.takeException(), isNull);
  });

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
