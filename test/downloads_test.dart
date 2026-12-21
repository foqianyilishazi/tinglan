import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/downloads.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/track.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/ui/downloads.dart';
import 'package:openm/ui/style.dart';

const _songA = Track(
  id: 'dl-1',
  title: '潮声',
  artist: '林屿',
  source: MusicSource.netease,
);
const _songB = Track(
  id: 'dl-2',
  title: '晚风',
  artist: '周川',
  source: MusicSource.netease,
);

class _FakePlayer extends Fake with ChangeNotifier implements Player {
  Track? _current;
  bool stopped = false;

  @override
  Track? get current => _current;

  set current(Track? value) {
    _current = value;
    notifyListeners();
  }

  @override
  bool get playing => _current != null;

  @override
  Future<void> start(
    List<Track> queue,
    int index, {
    Duration initialPosition = Duration.zero,
    RepeatMode? initialRepeat,
  }) async {
    _current = queue[index];
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    stopped = true;
    _current = null;
    notifyListeners();
  }
}

class _FakeGateway extends Gateway {
  _FakeGateway() : super(() => 'https://mock.example');

  Future<void> Function(
    Track track,
    String path,
    void Function(int received, int? total)? onProgress,
    DownloadToken? token,
  )?
  onDownload;

  @override
  Future<void> download(
    Track track,
    String destination, {
    void Function(int received, int? total)? onProgress,
    DownloadToken? token,
  }) async {
    if (onDownload != null) {
      return onDownload!(track, destination, onProgress, token);
    }
    onProgress?.call(128, 256);
    File(destination).writeAsBytesSync(List<int>.filled(256, 7));
    onProgress?.call(256, 256);
  }
}

DownloadTask? _taskFor(Library library, Track track) =>
    library.downloadTasks.where((t) => t.track.key == track.key).singleOrNull;

void main() {
  late Directory dir;
  late Library library;
  late _FakeGateway gateway;
  late _FakePlayer player;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('openm-downloads-');
    library = Library.open(dir);
    gateway = _FakeGateway();
    player = _FakePlayer();
  });

  tearDown(() {
    gateway.close();
    library.dispose();
    dir.deleteSync(recursive: true);
  });

  test('下载进度更新、手动取消不视为失败并清理临时文件', () async {
    final started = Completer<void>();
    final gate = Completer<void>();
    final progressEvents = <int>[];
    library.downloadProgress.addListener(() {
      final task = _taskFor(library, _songA);
      if (task != null) progressEvents.add(task.received);
    });

    final future = library.startDownload(_songA, (
      path,
      onProgress,
      token,
    ) async {
      onProgress(64, 256);
      File(path).writeAsBytesSync(List<int>.filled(64, 1));
      started.complete();
      await gate.future;
      if (token.cancelled) throw const MusicError('下载已取消');
    });

    await started.future;
    expect(library.activeDownloadCount, 1);
    expect(_taskFor(library, _songA)?.progress, closeTo(0.25, 0.01));

    library.cancelDownload(_songA);
    gate.complete();
    await expectLater(future, throwsA(isA<MusicError>()));

    expect(library.activeDownloadCount, 0);
    expect(library.downloadTasks, isEmpty);
    expect(library.cachedPath(_songA), isNull);
    expect(progressEvents, isNotEmpty);
  });

  test('下载失败保留错误任务，重试成功后落盘；清空缓存保留歌单与歌词', () async {
    var shouldFail = true;
    Future<void> run() =>
        library.startDownload(_songA, (path, onProgress, token) async {
          if (shouldFail) throw const MusicError('服务器暂不可用');
          onProgress(200, 200);
          File(path).writeAsBytesSync(List<int>.filled(200, 9));
        });

    await expectLater(run(), throwsA(isA<MusicError>()));
    expect(library.activeDownloadCount, 0);
    expect(_taskFor(library, _songA)?.failed, isTrue);
    expect(_taskFor(library, _songA)?.error, '服务器暂不可用');
    shouldFail = false;
    await run();
    expect(library.downloadTasks, isEmpty);
    expect(library.cachedTracks.map((t) => t.key), [_songA.key]);
    expect(library.cacheBytes, 200);

    // 歌单和已保存歌词在清空缓存后应保持完整。
    final playlistId = library.createPlaylist('夜间收藏');
    library.addToPlaylist(playlistId, _songA);
    library.saveLyric(_songA, '[00:01.00]潮声入夜');

    final removed = await library.clearCache();
    expect(removed, 1);
    expect(library.cachedTracks, isEmpty);
    expect(library.cacheBytes, 0);
    expect(library.playlistTracks(playlistId).map((t) => t.key), [_songA.key]);
    expect(library.lyric(_songA.key), '[00:01.00]潮声入夜');
  });

  testWidgets('DownloadsPage 展示进行中取消、失败重试/移除以及清空缓存确认', (tester) async {
    final gate = Completer<void>();
    var failB = true;
    gateway.onDownload = (track, path, onProgress, token) async {
      if (track.key == _songB.key && failB) {
        throw const MusicError('连接中断');
      }
      onProgress?.call(512, 1024);
      if (track.key == _songA.key) {
        await gate.future;
        if (token?.cancelled ?? false) throw const MusicError('下载已取消');
      }
      File(path).writeAsBytesSync(List<int>.filled(1024, 3));
      onProgress?.call(1024, 1024);
    };

    // 先触发一个进行中任务和一个失败任务。
    final activeFuture = library.startDownload(
      _songA,
      (path, onProgress, token) =>
          gateway.download(_songA, path, onProgress: onProgress, token: token),
    );
    await expectLater(
      library.startDownload(
        _songB,
        (path, onProgress, token) => gateway.download(
          _songB,
          path,
          onProgress: onProgress,
          token: token,
        ),
      ),
      throwsA(isA<MusicError>()),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        home: DownloadsPage(library: library, gateway: gateway, player: player),
      ),
    );
    await tester.pump();

    expect(find.text('潮声'), findsOneWidget);
    expect(find.text('晚风'), findsOneWidget);
    expect(find.textContaining('连接中断'), findsOneWidget);

    // 取消进行中的下载。
    await tester.tap(find.byTooltip('取消下载'));
    gate.complete();
    await expectLater(activeFuture, throwsA(isA<MusicError>()));
    await tester.pumpAndSettle();
    expect(find.text('潮声'), findsNothing);

    // 重试失败的下载并成功缓存。
    failB = false;
    await tester.tap(find.byTooltip('重试下载'));
    await tester.pumpAndSettle();
    expect(library.cachedTracks.map((t) => t.key), [_songB.key]);
    expect(find.text('清空缓存'), findsOneWidget);
    // 点击清空缓存并确认。
    player.current = _songB;
    await tester.tap(find.text('清空缓存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空'));
    for (var i = 0; i < 6 && library.cachedTracks.isNotEmpty; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    await tester.pumpAndSettle();
    expect(player.stopped, isTrue);
    expect(library.cachedTracks, isEmpty);
    expect(find.text('暂无下载任务和离线缓存'), findsOneWidget);
  });
}
