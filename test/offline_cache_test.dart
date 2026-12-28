import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/downloads.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/offline_cache.dart';
import 'package:openm/core/track.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/ui/downloads.dart';
import 'package:openm/ui/tracks.dart';

class _Player extends Fake with ChangeNotifier implements Player {
  @override
  Track? get current => null;
}

Track song(int id, [MusicSource source = MusicSource.netease]) =>
    Track(id: '$id', title: '曲目$id', artist: '', source: source);

class _Gateway extends Gateway {
  _Gateway() : super(() => 'https://example.org');
  final calls = <String>[];
  final failures = <String>{};
  final started = Completer<void>();
  Completer<void>? hold;
  bool report = true;

  @override
  Future<void> download(
    Track track,
    String destination, {
    void Function(int, int?)? onProgress,
    DownloadToken? token,
  }) async {
    calls.add(track.id);
    if (!started.isCompleted) started.complete();
    if (hold case final gate?) {
      token!.onCancel(() {
        if (!gate.isCompleted) gate.complete();
      });
      await gate.future;
    }
    if (failures.contains(track.id)) throw const MusicError('失败');
    if (report) onProgress?.call(4, null);
    File(destination).writeAsBytesSync([1, 2, 3, 4]);
  }
}

void main() {
  late Directory home;
  late Library library;
  late OfflineCache cache;
  late _Gateway gateway;
  setUp(() {
    home = Directory.systemTemp.createTempSync('openm-batch-');
    library = Library.open(home);
    cache = OfflineCache.of(library);
    gateway = _Gateway();
  });
  tearDown(() {
    gateway.close();
    library.dispose();
    home.deleteSync(recursive: true);
  });

  test('只下载已提供的可访问歌曲，跳过本地、其他账号、已缓存、进行中与重复键', () async {
    await cache.download(gateway, song(1));
    final active = cache.download(gateway, song(2));
    await cache.run(gateway, [
      song(0, MusicSource.local),
      song(8, MusicSource.subsonic),
      song(1),
      song(2),
      song(3),
      song(3),
    ]);
    await active;
    expect(gateway.calls, ['1', '2', '3']);
    expect(cache.status, contains('已缓存 1 首'));
  });

  test('预算按已有文件与实际落盘大小限制，未知大小越界也清理，重启保留预算', () async {
    cache.setBudget(7);
    gateway.report = false;
    final result = await cache.run(gateway, [song(1), song(2), song(3)]);
    expect(result, contains('预算不足'));
    expect(gateway.calls, ['1', '2']);
    expect(File(library.cachePath(song(2))).existsSync(), isFalse);
    expect(library.downloadTasks.single.failed, isTrue);
    library.dispose();
    library = Library.open(home);
    cache = OfflineCache.of(library);
    expect(cache.budget, 7);
    cache.setBudget(3);
    expect(library.cacheBytes, 4);
    await expectLater(
      cache.download(gateway, song(2)),
      throwsA(isA<CacheBudgetExceeded>()),
    );
    expect(gateway.calls, ['1', '2']);
  });

  test('并发单曲不能重复占用预算，流式超限中止，恰好等于预算可保存', () async {
    cache.setBudget(7);
    final first = cache.download(gateway, song(1));
    await expectLater(
      cache.download(gateway, song(2)),
      throwsA(isA<CacheBudgetExceeded>()),
    );
    await first;
    expect(library.cacheBytes, 4);
    cache.setBudget(8);
    await cache.run(gateway, [song(2), song(3)]);
    expect(library.cacheBytes, 8);
    expect(gateway.calls, ['1', '2', '2']);
  });

  test('取消批次不登记失败，不启动后续歌曲；禁止重复提交', () async {
    gateway.hold = Completer<void>();
    final batch = cache.run(gateway, [song(1), song(2)]);
    await gateway.started.future;
    await expectLater(
      cache.run(gateway, [song(3)]),
      throwsA(isA<MusicError>()),
    );
    cache.cancel();
    expect(await batch, contains('已取消批量缓存'));
    expect(gateway.calls, ['1']);
    expect(library.cachedTracks, isEmpty);
    expect(library.downloadTasks, isEmpty);
    expect(File(library.cachePath(song(1))).existsSync(), isFalse);
  });

  test('连接关闭丢弃迟到的结果并终止队列', () async {
    gateway.hold = Completer<void>();
    final batch = cache.run(gateway, [song(1), song(2)]);
    await gateway.started.future;
    gateway.close();
    gateway.hold!.complete();
    expect(await batch, contains('已断开'));
    expect(gateway.calls, ['1']);
    expect(library.cacheBytes, 0);
  });

  test('孤立失败继续，连续三次失败停止且保留可重试任务', () async {
    gateway.failures.addAll(['0', '2', '3', '4']);
    final result = await cache.run(gateway, List.generate(6, song));
    expect(result, contains('连续失败'));
    expect(gateway.calls, ['0', '1', '2', '3', '4']);
    expect(library.downloadTasks, hasLength(4));
    expect(library.cacheBytes, 4);
  });

  testWidgets('批量预览去重，明确确认后才下载', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BatchCacheButton(library, gateway, [song(1), song(1)], '专辑'),
        ),
      ),
    );
    await tester.tap(find.byTooltip('缓存专辑'));
    await tester.pumpAndSettle();
    expect(find.textContaining('将下载 1 首'), findsOneWidget);
    expect(gateway.calls, isEmpty);
    await tester.tap(find.text('开始缓存'));
    await tester.pumpAndSettle();
    expect(gateway.calls, ['1']);
    expect(find.textContaining('批量缓存完成'), findsOneWidget);
  });

  testWidgets('下载管理调整预算并取消批次，显示取消结果', (tester) async {
    final player = _Player();
    addTearDown(player.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: DownloadsPage(library: library, gateway: gateway, player: player),
      ),
    );
    await tester.tap(find.byTooltip('调整缓存预算'));
    await tester.pumpAndSettle();
    final option = find.widgetWithText(CheckedPopupMenuItem<int>, '256.0 MB');
    expect(option.hitTestable(), findsOneWidget);
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(cache.budget, 256 << 20);
    gateway.hold = Completer<void>();
    final result = cache.run(gateway, [song(1), song(2)]);
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byTooltip('取消批量缓存'));
    await tester.pumpAndSettle();
    expect(await result, contains('已取消批量缓存'));
    expect(find.textContaining('已取消批量缓存'), findsOneWidget);
    expect(gateway.calls, ['1']);
  });
}
