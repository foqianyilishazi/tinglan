import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/app_preferences.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/l10n.dart';
import 'package:openm/core/track.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/ui/audio_quality.dart';
import 'package:openm/ui/now_playing.dart';
import 'package:openm/ui/style.dart';
import 'package:openm/ui/tracks.dart';

const _song = Track(
  id: '1',
  title: '漫长的夏日午后 · A very long summer afternoon',
  artist: '听澜',
  fileFormat: 'flac',
);

class _Player extends Fake with ChangeNotifier implements QueuePlayer {
  @override
  List<Track> get tracks => const [
    _song,
    Track(id: '2', title: 'Moon', artist: 'Sky'),
  ];
  @override
  int index = 0;
  @override
  int? get nextQueueIndex => index + 1 < tracks.length ? index + 1 : null;
  @override
  Track get current => tracks[index];
  @override
  bool playing = true;
  @override
  bool get busy => false;
  @override
  String? get error => null;
  @override
  Duration get duration => const Duration(minutes: 4);
  @override
  Duration get position => const Duration(seconds: 65);
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  RepeatMode get repeat => RepeatMode.off;
  @override
  bool sleepAfterTrack = false;
  @override
  DateTime? get sleepDeadline => null;
  @override
  void setSleepTimer({Duration? duration, bool afterTrack = false}) {
    sleepAfterTrack = afterTrack;
    notifyListeners();
  }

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
}

void main() {
  for (final (language, more, pause, like, after) in [
    (AppLanguage.zhHans, '更多操作', '暂停', '喜欢', '播完当前歌曲'),
    (AppLanguage.zhHant, '更多操作', '暫停', '喜歡', '播完目前歌曲'),
    (AppLanguage.en, 'More actions', 'Pause', 'Like', 'After this track'),
    (AppLanguage.ja, 'その他の操作', '一時停止', 'お気に入りに追加', 'この曲の終了時'),
  ]) {
    testWidgets('320×568 深色双倍字号 $language 首屏主控、队列与更多操作', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final prefs = AppPreferences(language: language);
      final temp = Directory.systemTemp.createTempSync('openm-modern-');
      final library = Library.open(temp);
      final gateway = Gateway(() => '');
      final player = _Player();
      addTearDown(() {
        prefs.dispose();
        player.dispose();
        gateway.close();
        library.dispose();
        temp.deleteSync(recursive: true);
      });
      await tester.pumpWidget(
        AppPreferencesScope(
          preferences: prefs,
          child: MaterialApp(
            theme: playerTheme(
              Brightness.dark,
            ).copyWith(platform: TargetPlatform.android),
            home: Scaffold(
              bottomNavigationBar: Column(
                mainAxisSize: MainAxisSize.min,
                children: [MiniPlayer(player, library, gateway: gateway)],
              ),
            ),
          ),
        ),
      );
      Future<void> tap(Finder target) async {
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tester.pumpAndSettle();
      await tap(find.text(_song.title));
      expect(find.byType(SongMenu), findsNothing);
      expect(find.byType(Slider).hitTestable(), findsOneWidget);
      expect(
        find.byIcon(Icons.queue_music_rounded).hitTestable(),
        findsOneWidget,
      );
      await tap(find.byTooltip(pause));
      expect(player.playing, isFalse);
      final labels = tester.element(find.byType(Slider)).l10n;
      await tap(find.byTooltip(labels.queueTitle));
      await tap(find.byTooltip(labels.queueSearch));
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await tester.enterText(find.byType(TextField), 'SKY');
      await tester.pumpAndSettle();
      expect(find.byType(FilterChip).hitTestable(), findsOneWidget);
      expect(find.text('1 / 2').hitTestable(), findsOneWidget);
      expect(
        tester.getBottomLeft(find.byType(SongRow)).dy,
        lessThanOrEqualTo(308),
      );
      expect(find.text('Moon').hitTestable(), findsOneWidget);
      expect(find.byTooltip(labels.queueIsNext), findsOneWidget);
      tester.view.resetViewInsets();
      await tap(find.byTooltip(labels.queueSearchClose));
      await tap(find.byTooltip(labels.queueStop));
      expect(find.text(labels.queueStopWarning), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap(find.byTooltip(labels.queueClose));
      expect(player.playing, isFalse);
      expect(player.current, _song);
      await tap(find.byTooltip(more));
      expect(find.byType(SongMenu), findsOneWidget);
      await tap(find.text(like));
      expect(library.favorite(_song), isTrue);
      await tap(find.byTooltip(more));
      final quality = find.byKey(const ValueKey('player-audio-quality'));
      await tester.ensureVisible(quality);
      await tap(quality);
      final panel = find.byType(AudioQualityPanel);
      expect(
        find.descendant(of: panel, matching: find.textContaining('FLAC')),
        findsOneWidget,
      );
      Navigator.of(tester.element(panel)).pop();
      await tester.pumpAndSettle();
      await player.skipToNext();
      await tester.pumpAndSettle();
      expect(tester.widget<SongMenu>(find.byType(SongMenu)).song.id, '2');
      await tester.ensureVisible(find.text(after));
      await tap(find.text(after));
      expect(player.sleepAfterTrack, isTrue);
      expect(player.playing, isFalse);
      expect(tester.takeException(), isNull);
    });
  }
}
