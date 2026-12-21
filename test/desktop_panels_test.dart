import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/desktop_panels.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/track.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/ui/now_playing.dart';
import 'package:openm/ui/settings.dart';
import 'package:openm/ui/style.dart';

const _track1 = Track(
  id: 'p1',
  title: '夜航',
  artist: '林海',
  source: MusicSource.netease,
  artworkId: 'art-1',
  lyricId: 'lrc-1',
);
const _track2 = Track(
  id: 'p2',
  title: '白昼',
  artist: '周川',
  source: MusicSource.netease,
  artworkId: 'art-2',
  lyricId: 'lrc-2',
);

class _FakePlayer extends Fake with ChangeNotifier implements Player {
  @override
  List<Track> tracks = [_track1, _track2];
  @override
  int index = 0;
  @override
  Track? get current => tracks.isEmpty ? null : tracks[index];
  @override
  bool playing = true;
  @override
  bool busy = false;
  @override
  String? error;
  @override
  Duration position = Duration.zero;
  @override
  Duration? duration = const Duration(minutes: 3);
  @override
  RepeatMode repeat = RepeatMode.off;

  int toggleCalls = 0;
  int nextCalls = 0;
  int previousCalls = 0;
  int streamListeners = 0;

  late final StreamController<Duration> _positions =
      StreamController<Duration>.broadcast(
        onListen: () => streamListeners++,
        onCancel: () => streamListeners--,
      );

  @override
  Stream<Duration> get positionStream => _positions.stream;

  void emitPosition(Duration value) {
    position = value;
    _positions.add(value);
  }

  @override
  Future<void> toggle() async {
    toggleCalls++;
    playing = !playing;
    notifyListeners();
  }

  @override
  Future<void> skipToNext() async {
    nextCalls++;
    if (index + 1 < tracks.length) {
      index++;
      position = Duration.zero;
      notifyListeners();
    }
  }

  @override
  Future<void> skipToPrevious() async {
    previousCalls++;
    if (index > 0) {
      index--;
      position = Duration.zero;
      notifyListeners();
    }
  }

  Future<void> close() => _positions.close();
}

class _FakeGateway extends Gateway {
  _FakeGateway() : super(() => 'https://mock.example');

  int artworkRequests = 0;
  int lyricRequests = 0;
  Map<String, Uint8List?> artworks = {
    _track1.key: Uint8List.fromList([1, 2, 3, 4]),
    _track2.key: Uint8List.fromList([9, 8, 7]),
  };
  Map<String, String?> lyricMap = {
    _track1.key: '[00:01.00]第一句\n[00:05.00]第二句\n[00:10.00]第三句',
    _track2.key: '无时间轴纯文本第一行\n无时间轴纯文本第二行',
  };

  @override
  Future<Uint8List?> artwork(Track track) async {
    artworkRequests++;
    return artworks[track.key];
  }

  @override
  Future<String?> lyrics(Track track) async {
    lyricRequests++;
    return lyricMap[track.key];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory dir;
  late Library library;
  late _FakePlayer player;
  late _FakeGateway gateway;
  late MethodChannel channel;
  final calls = <(String, Map<Object?, Object?>)>[];

  setUp(() {
    dir = Directory.systemTemp.createTempSync('openm-panels-');
    library = Library.open(dir);
    player = _FakePlayer();
    gateway = _FakeGateway();
    calls.clear();
    channel = const MethodChannel('app.openm/desktop-panels-test');
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add((
        call.method,
        Map<Object?, Object?>.from(call.arguments as Map),
      ));
      return null;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await player.close();
    player.dispose();
    gateway.close();
    library.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<void> sendNativeCommand(String action) async {
    final data = const StandardMethodCodec().encodeMethodCall(
      MethodCall('command', {'action': action}),
    );
    await messenger.handlePlatformMessage(channel.name, data, (_) {});
  }

  test('未开启桌面面板时零监听且不订阅进度流，开启后按需同步播放器、封面与双行歌词', () async {
    final panels = DesktopPanels(
      player: player,
      library: library,
      currentGateway: () => gateway,
      channel: channel,
      supported: true,
    );
    addTearDown(panels.dispose);

    // 未开启面板时不发送任何原生消息也不订阅进度流。
    player.notifyListeners();
    expect(calls, isEmpty);
    expect(player.streamListeners, 0);

    // 开启系统悬浮播放器。
    await panels.setFloatingPlayer(true);
    await Future<void>.delayed(Duration.zero);

    expect(
      calls.any(
        (c) =>
            c.$1 == 'setPanels' &&
            c.$2['floating'] == true &&
            c.$2['lyrics'] == false,
      ),
      isTrue,
    );
    expect(
      calls.any(
        (c) =>
            c.$1 == 'updatePlayer' &&
            c.$2['title'] == '夜航' &&
            c.$2['playing'] == true &&
            c.$2['canPrevious'] == false &&
            c.$2['canNext'] == true,
      ),
      isTrue,
    );
    expect(
      calls.any(
        (c) =>
            c.$1 == 'updateArtwork' &&
            c.$2['bytes'] is Uint8List &&
            (c.$2['bytes'] as Uint8List).length == 4,
      ),
      isTrue,
    );
    expect(player.streamListeners, 0);

    // 开启桌面歌词：获取带时间轴歌词并订阅 positionStream。
    calls.clear();
    await panels.setDesktopLyrics(true);
    await Future<void>.delayed(Duration.zero);

    expect(gateway.lyricRequests, 1);
    expect(player.streamListeners, 1);
    expect(
      calls.any(
        (c) =>
            c.$1 == 'updateLyrics' &&
            c.$2['current'] == '夜航' &&
            c.$2['next'] == '第一句',
      ),
      isTrue,
    );

    // 播放进度推进时更新当前句与下一句。
    calls.clear();
    player.emitPosition(const Duration(seconds: 6));
    await Future<void>.delayed(Duration.zero);
    expect(
      calls.any(
        (c) =>
            c.$1 == 'updateLyrics' &&
            c.$2['current'] == '第二句' &&
            c.$2['next'] == '第三句',
      ),
      isTrue,
    );

    // 切到纯文本无时间轴歌曲后应释放 positionStream 并展示前两行。
    calls.clear();
    await player.skipToNext();
    await Future<void>.delayed(Duration.zero);
    expect(player.streamListeners, 0);
    expect(
      calls.any(
        (c) =>
            c.$1 == 'updateLyrics' &&
            c.$2['current'] == '无时间轴纯文本第一行' &&
            c.$2['next'] == '无时间轴纯文本第二行',
      ),
      isTrue,
    );

    // 全部关闭后释放监听。
    await panels.setFloatingPlayer(false);
    await panels.setDesktopLyrics(false);
    expect(player.streamListeners, 0);
  });

  test('原生面板回传控制指令能驱动播放、切歌、锁词与关闭面板', () async {
    final panels = DesktopPanels(
      player: player,
      library: library,
      currentGateway: () => gateway,
      channel: channel,
      supported: true,
    );
    addTearDown(panels.dispose);

    await panels.setFloatingPlayer(true);
    await sendNativeCommand('toggle');
    expect(player.toggleCalls, 1);
    expect(player.playing, isFalse);

    await sendNativeCommand('next');
    expect(player.nextCalls, 1);
    expect(player.index, 1);

    await sendNativeCommand('previous');
    expect(player.previousCalls, 1);
    expect(player.index, 0);

    await sendNativeCommand('toggleLyrics');
    expect(panels.desktopLyrics, isTrue);

    await sendNativeCommand('toggleLyricsLock');
    expect(panels.lyricsLocked, isTrue);

    await sendNativeCommand('closeFloating');
    expect(panels.floatingPlayer, isFalse);

    await sendNativeCommand('closeLyrics');
    expect(panels.desktopLyrics, isFalse);
  });

  testWidgets('SettingsPage 与 MiniPlayer 在支持桌面面板时提供开关与锁定控制', (tester) async {
    final panels = DesktopPanels(
      player: player,
      library: library,
      currentGateway: () => gateway,
      channel: channel,
      supported: true,
    );
    addTearDown(panels.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        home: Scaffold(body: SettingsPage(library, desktopPanels: panels)),
      ),
    );

    expect(find.text('系统悬浮播放器'), findsOneWidget);
    expect(find.text('桌面歌词'), findsOneWidget);
    expect(find.text('锁定桌面歌词'), findsNothing);

    await tester.tap(find.text('桌面歌词'));
    await tester.pumpAndSettle();
    expect(panels.desktopLyrics, isTrue);
    expect(find.text('锁定桌面歌词'), findsOneWidget);

    await tester.tap(find.text('锁定桌面歌词'));
    await tester.pumpAndSettle();
    expect(panels.lyricsLocked, isTrue);

    // 验证宽屏 MiniPlayer 显示桌面悬浮与歌词菜单。
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 720);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: MiniPlayer(
              player,
              library,
              gateway: gateway,
              desktopPanels: panels,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('桌面悬浮与歌词'), findsOneWidget);
  });
}
