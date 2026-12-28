import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/track.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/ui/shell.dart';
import 'package:openm/ui/style.dart';

const _first = Track(id: 'a', title: '夜航', artist: '听澜');
const _second = Track(id: 'b', title: '晨歌', artist: '听澜');

class _Player extends Fake with ChangeNotifier implements QueuePlayer {
  @override
  List<Track> tracks = [_first, _second];
  @override
  int index = 0;
  @override
  int? get nextQueueIndex => index + 1 < tracks.length ? index + 1 : null;
  @override
  Track? get current => tracks.isEmpty ? null : tracks[index];
  @override
  bool playing = true;
  @override
  bool busy = false;
  @override
  Duration position = Duration.zero;
  @override
  Duration? duration = const Duration(minutes: 3);
  final positions = StreamController<Duration>.broadcast();
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  RepeatMode repeat = RepeatMode.off;
  @override
  String? error;
  @override
  DateTime? sleepDeadline;
  @override
  bool sleepAfterTrack = false;

  @override
  Future<void> toggle() async {
    playing = !playing;
    notifyListeners();
  }

  @override
  Future<void> skipToNext() async {
    index++;
    position = Duration.zero;
    notifyListeners();
  }

  @override
  Future<void> skipToPrevious() async {
    index--;
    position = Duration.zero;
    notifyListeners();
  }

  @override
  Future<void> seek(Duration position) async {
    this.position = position;
    positions.add(position);
  }

  @override
  Future<void> stop() async {
    tracks = [];
    playing = false;
    notifyListeners();
  }
}

class _Gateway extends Gateway {
  _Gateway() : super(() => 'https://mock.example');
  late final pending = Completer<String?>();
  int requests = 0;

  @override
  Future<Uint8List?> artwork(Track track) async => null;
  @override
  Future<String?> lyrics(Track track) {
    requests++;
    return pending.future;
  }
}

void main() {
  late _Player player;
  late Library library;
  late Directory temp;
  late _Gateway gateway;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tinglan-immersive-');
    library = Library.open(temp);
    gateway = _Gateway();
    player = _Player();
  });
  tearDown(() async {
    await player.positions.close();
    player.dispose();
    gateway.close();
    library.dispose();
    temp.deleteSync(recursive: true);
  });

  Future<void> launch(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    TargetPlatform platform = TargetPlatform.android,
    bool large = false,
  }) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    if (large) {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.dark).copyWith(platform: platform),
        home: Shell(library: library, player: player, gateway: gateway),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> enter(WidgetTester tester) async {
    await tap(tester, find.text(_first.title));
    await tap(tester, find.byTooltip('沉浸歌词'));
    expect(find.byTooltip('退出沉浸歌词'), findsOneWidget);
  }

  testWidgets('小屏大字的沉浸歌词可点句定位、切歌、暂停，系统返回先退出歌词', (tester) async {
    library.saveLyric(_first, '[00:00]起航\n[00:04]晚星\n[00:10]潮声');
    await launch(tester, size: const Size(320, 568), large: true);
    await enter(tester);
    await tap(tester, find.text('晚星'));
    expect(player.position, const Duration(seconds: 4));
    expect(
      tester.widget<Text>(find.text('晚星')).style?.fontWeight,
      FontWeight.w800,
    );
    await tap(tester, find.byTooltip('暂停'));
    expect(player.playing, isFalse);
    await tap(tester, find.byTooltip('下一首'));
    expect(player.current, _second);
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(find.text('导入歌词'), findsOneWidget);
    await tap(tester, find.byTooltip('上一首'));
    expect(find.text('起航'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byTooltip('沉浸歌词'), findsOneWidget);
    await tap(tester, find.byTooltip('收起播放器'));
    expect(player.positions.hasListener, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手动滚动暂时脱离跟随，回到当前句重新跟随，后台与队列暂停进度订阅', (tester) async {
    library.saveLyric(
      _first,
      List.generate(
        50,
        (i) => '[00:${i.toString().padLeft(2, "0")}]第$i句',
      ).join('\n'),
    );
    await launch(tester);
    await enter(tester);
    await player.seek(const Duration(seconds: 18));
    await tester.pumpAndSettle();
    final current = tester.getCenter(find.text('第18句'));
    await tester.drag(find.text('第18句'), const Offset(0, -230));
    await tester.pumpAndSettle();
    await player.seek(const Duration(seconds: 41));
    await tester.pumpAndSettle();
    expect(find.text('第41句').hitTestable(), findsNothing);
    await tap(tester, find.byTooltip('回到当前句'));
    expect(tester.getCenter(find.text('第41句')).dy, closeTo(current.dy, 1));
    await player.seek(const Duration(seconds: 49));
    await tester.pumpAndSettle();
    expect(find.text('第49句').hitTestable(), findsOneWidget);
    await tap(tester, find.byTooltip('播放队列'));
    expect(player.positions.hasListener, isFalse);
    await tap(tester, find.byTooltip('关闭队列'));
    expect(player.positions.hasListener, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(player.positions.hasListener, isFalse);
    await player.seek(const Duration(seconds: 8));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('第8句').hitTestable(), findsOneWidget);
    expect(player.positions.hasListener, isTrue);
    await tap(tester, find.byTooltip('退出沉浸歌词'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('在线歌词一次请求跨多次切换，保留纯文本且不触发定位', (tester) async {
    player.tracks[0] = const Track(
      id: 'c',
      title: '夜航',
      artist: '听澜',
      source: MusicSource.netease,
    );
    await launch(tester);
    await enter(tester);
    expect(find.text('正在加载歌词…'), findsOneWidget);
    await tap(tester, find.byTooltip('退出沉浸歌词'));
    await tap(tester, find.byTooltip('沉浸歌词'));
    expect(gateway.requests, 1);
    gateway.pending.complete('第一行\n第二行');
    await tester.pumpAndSettle();
    expect(library.lyric(player.current!.key), '第一行\n第二行');
    await player.seek(const Duration(seconds: 9));
    await tap(tester, find.text('第二行'));
    expect(player.position, const Duration(seconds: 9));
    expect(find.byTooltip('回到当前句'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面底栏可拖动进度，队列或后台遮挡时释放订阅，恢复后同步位置', (tester) async {
    await launch(
      tester,
      size: const Size(1152, 720),
      platform: TargetPlatform.macOS,
    );
    final slider = find.byType(Slider);
    expect(player.positions.hasListener, isTrue);
    final bounds = tester.getRect(slider);
    final finger = await tester.startGesture(bounds.center);
    await finger.moveBy(Offset(bounds.width * .25, 0));
    await tester.pump();
    expect(player.position, Duration.zero);
    await finger.up();
    await tester.pumpAndSettle();
    expect(player.position.inSeconds, closeTo(135, 6));

    await tap(tester, find.byTooltip('播放队列'));
    expect(player.positions.hasListener, isFalse);
    await player.seek(const Duration(seconds: 18));
    await tap(tester, find.byTooltip('关闭队列'));
    expect(player.positions.hasListener, isTrue);
    expect(tester.widget<Slider>(slider).value, 18000);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(player.positions.hasListener, isFalse);
    await player.seek(const Duration(seconds: 23));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(player.positions.hasListener, isTrue);
    expect(tester.widget<Slider>(slider).value, 23000);
    await player.stop();
    await tester.pumpAndSettle();
    expect(player.positions.hasListener, isFalse);
    expect(slider, findsNothing);
  });

  testWidgets('窗口临界宽度和大字下，未知时长与窄屏底栏不显示进度或订阅', (tester) async {
    player.duration = null;
    await launch(
      tester,
      size: const Size(816, 600),
      platform: TargetPlatform.windows,
      large: true,
    );
    expect(player.positions.hasListener, isFalse);
    expect(find.byType(Slider), findsNothing);
    expect(tester.takeException(), isNull);

    player.duration = const Duration(minutes: 3);
    tester.view.physicalSize = const Size(760, 600);
    await tester.pumpAndSettle();
    expect(find.byType(Slider).hitTestable(), findsOneWidget);
    expect(player.positions.hasListener, isTrue);
    tester.view.physicalSize = const Size(759, 600);
    await tester.pumpAndSettle();
    expect(find.byType(Slider), findsNothing);
    expect(player.positions.hasListener, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面迷你播放器在应用内拖动、控制同一队列、展开和重新停靠', (tester) async {
    await launch(
      tester,
      size: const Size(1152, 720),
      platform: TargetPlatform.macOS,
    );
    final detach = find.byTooltip('悬浮迷你播放器');
    final grip = find.byTooltip('拖动迷你播放器');
    expect(player.positions.hasListener, isTrue);
    await tap(tester, detach);
    expect(player.positions.hasListener, isFalse);
    final before = tester.getCenter(grip);
    await tester.drag(grip, const Offset(-240, -170));
    await tester.pumpAndSettle();
    expect(tester.getCenter(grip).dx, lessThan(before.dx - 100));
    expect(tester.getCenter(grip).dy, lessThan(before.dy - 80));
    await tap(tester, find.byTooltip('暂停'));
    expect(player.playing, isFalse);
    await tap(tester, find.byTooltip('下一首'));
    expect(player.current, _second);
    expect(player.positions.hasListener, isFalse);
    await tap(tester, find.text(_second.title));
    expect(find.byTooltip('沉浸歌词'), findsOneWidget);
    await tap(tester, find.byTooltip('收起播放器'));
    await tap(tester, find.byTooltip('停靠到底栏'));
    expect(player.positions.hasListener, isTrue);
    expect(detach, findsOneWidget);
    expect(grip, findsNothing);
    await tap(tester, detach);
    await player.stop();
    await tester.pumpAndSettle();
    expect(grip, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面窗口缩小时自动回到底栏，平板不显示桌面专用按钮', (tester) async {
    const wide = Size(800, 600);
    await launch(tester, size: wide, platform: TargetPlatform.windows);
    final detach = find.byTooltip('悬浮迷你播放器');
    await tap(tester, detach);
    tester.view.physicalSize = const Size(375, 667);
    await tester.pumpAndSettle();
    expect(find.byTooltip('停靠到底栏'), findsNothing);
    expect(find.byTooltip('播放队列'), findsOneWidget);
    await launch(tester, size: wide);
    expect(detach, findsNothing);
    expect(tester.takeException(), isNull);
  });
}
