import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' show AudioPlayer, PlayerEvent;
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/track.dart';
import 'package:openm/playback/src/handler.dart';
import 'package:openm/ui/desktop_controls.dart';
import 'package:openm/ui/now_playing.dart';
import 'package:openm/ui/style.dart';

class _Audio extends Fake implements AudioPlayer {
  @override
  double volume = .6;
  final events = StreamController<double>.broadcast();
  @override
  Stream<double> get volumeStream => events.stream;
  @override
  Stream<PlayerEvent> get playerEventStream => const Stream.empty();
  @override
  Future<void> setVolume(double value) async {
    volume = value;
    events.add(value);
  }
}

class _Player extends Fake with ChangeNotifier implements VolumePlayer {
  _Player(this.engine);
  final PlaybackHandler engine;
  @override
  double get volume => engine.volume;
  @override
  Stream<double> get volumeStream => engine.volumeStream;
  @override
  Future<void> setVolume(double value) => engine.setVolume(value);
  @override
  Future<void> toggleMute() => engine.toggleMute();

  @override
  List<Track> tracks = const [
    Track(id: 'a', title: '海上月', artist: '听澜'),
    Track(id: 'b', title: '去看海', artist: '听澜'),
  ];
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
  Duration? duration = const Duration(minutes: 4);
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  RepeatMode repeat = RepeatMode.off;
  @override
  Future<void> toggle() async {
    playing = !playing;
    notifyListeners();
  }

  @override
  Future<void> skipToNext() async {
    index++;
    notifyListeners();
  }

  @override
  Future<void> skipToPrevious() async {
    index--;
    notifyListeners();
  }
}

Future<void> _key(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  LogicalKeyboardKey modifier = LogicalKeyboardKey.metaLeft,
  bool shift = false,
}) async {
  await tester.sendKeyDownEvent(modifier);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(modifier);
  await tester.pumpAndSettle();
}

void main() {
  late _Player player;
  late _Audio audio;
  setUp(() {
    audio = _Audio();
    player = _Player(
      PlaybackHandler(audio, (_) => throw StateError('unexpected resolve')),
    );
  });
  tearDown(() async {
    player.engine.dispose();
    player.dispose();
    await audio.events.close();
  });

  Future<void> launch(
    WidgetTester tester, {
    TargetPlatform platform = TargetPlatform.macOS,
    Widget? body,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light).copyWith(platform: platform),
        home: DesktopPlaybackShortcuts(
          player: player,
          child: Scaffold(body: body ?? const TextField()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  test('应用音量限制在 0–1，静音后恢复原音量，不改变队列', () async {
    await player.setVolume(1.1);
    expect(audio.volume, 1);
    await player.setVolume(.42);
    await player.setVolume(double.nan);
    expect(audio.volume, .42);
    await player.setVolume(-.5);
    expect(audio.volume, 0);
    await player.toggleMute();
    expect(audio.volume, .42);
    expect(player.index, 0);
  });

  testWidgets('Mac 播放键与队列边界一致，音量可按步调整并恢复', (tester) async {
    await launch(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.playing, isFalse);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(player.index, 0);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(player.index, 1);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(player.index, 0);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(audio.volume, .65);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _key(tester, LogicalKeyboardKey.keyM, shift: true);
    expect(audio.volume, 0);
    await _key(tester, LogicalKeyboardKey.keyM, shift: true);
    expect(audio.volume, .6);
    player.tracks = [];
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.playing, isFalse);
  });

  testWidgets('编辑文字和弹窗时快捷键不截获，退出后恢复', (tester) async {
    await launch(tester);
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(player.playing, isTrue);
    expect(player.index, 0);
    expect(audio.volume, .6);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(TextField));
    showDialog<void>(
      context: context,
      builder: (_) => const Dialog(child: Text('确认')),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(player.playing, isTrue);
    expect(player.index, 0);
    Navigator.pop(context);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.playing, isFalse);
  });

  testWidgets('Windows 仅使用 Ctrl 组合键，移动端不接管桌面按键', (tester) async {
    await launch(tester, platform: TargetPlatform.windows);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(player.index, 0);
    await _key(
      tester,
      LogicalKeyboardKey.arrowRight,
      modifier: LogicalKeyboardKey.controlLeft,
    );
    expect(player.index, 1);
    await launch(tester, platform: TargetPlatform.iOS);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.index, 1);
    expect(player.playing, isTrue);
  });

  testWidgets('底栏音量、完整播放器和沉浸歌词控制同一引擎', (tester) async {
    final temp = Directory.systemTemp.createTempSync('tinglan-controls-');
    final library = Library.open(temp);
    final gateway = Gateway(() => '');
    addTearDown(() {
      gateway.close();
      library.dispose();
      temp.deleteSync(recursive: true);
    });
    await launch(
      tester,
      body: ListenableBuilder(
        listenable: player,
        builder: (_, _) => MiniPlayer(player, library, gateway: gateway),
      ),
    );
    await tester.tap(find.byTooltip('音量'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('静音'));
    await tester.pumpAndSettle();
    expect(audio.volume, 0);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    await tester.tap(find.text('海上月'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('取消静音'));
    await tester.pumpAndSettle();
    expect(audio.volume, .6);
    final slider = find.descendant(
      of: find.byType(DesktopVolumeSlider),
      matching: find.byType(Slider),
    );
    for (final control in find.byType(Slider).evaluate()) {
      expect(control.size!.height, greaterThanOrEqualTo(40));
    }
    await tester.tap(slider);
    await tester.pumpAndSettle();
    expect(audio.volume, closeTo(.5, .02));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(find.byTooltip('暂停').hitTestable(), findsOneWidget);
    expect(slider.hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('沉浸歌词'));
    await tester.pumpAndSettle();
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(player.index, 1);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(audio.volume, closeTo(.45, .02));
    expect(tester.takeException(), isNull);
  });
}
