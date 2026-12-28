import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/app_preferences.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/track.dart';
import 'package:openm/playback/android_catalog.dart';

import 'data_test.dart' show makeWave;

class _Handler extends BaseAudioHandler with AndroidCatalogHandler {
  Track? selected;
  @override
  Future<void> start(List<Track> songs, int index) async {
    selected = songs[index];
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const car = MethodChannel('app.openm/car-catalog');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Future<dynamic> native(String method, Object id) async {
    final reply = await messenger.handlePlatformMessage(
      car.name,
      car.codec.encodeMethodCall(MethodCall(method, id)),
      null,
    );
    return reply == null ? null : car.codec.decodeEnvelope(reply);
  }

  late AndroidConnections services;
  late int requests;
  late Library db;
  late Track song;
  late AndroidCatalog catalog;
  late _Handler handler;
  setUp(() async {
    final dir = Directory.systemTemp.createTempSync('android-catalog-');
    addTearDown(() => dir.deleteSync(recursive: true));
    db = Library.open(dir);
    addTearDown(db.dispose);
    await db.importFiles([makeWave(dir).path]);
    song = db.tracks.single;
    requests = 0;
    services = AndroidConnections(
      db,
      client: () => MockClient((request) async {
        requests++;
        return http.Response(
          '{"subsonic-response":{"status":"ok","version":"1.16.1"}}',
          200,
        );
      }),
    );
    addTearDown(services.leave);
    catalog = services.catalog;
    addTearDown(catalog.unbindCarPlay);
    addTearDown(() => messenger.setMockMethodCallHandler(car, null));
    handler = _Handler()..androidCatalog = catalog;
    services.enter(await services.probe(ServiceProfile.local));
  });

  test('快捷续播保留重复位置、拒绝已删除的文件且不联网', () async {
    const time = Duration(milliseconds: 50);
    db.savePlayback([song, song], 1, time, RepeatMode.off);
    var calls = 0;
    Future<void> play(List<Track> songs, int index, Duration position) async {
      calls++;
      expect(index, 1);
      expect(position, time);
      expect((await catalog.resolve(songs[index])).uri, Uri.file(song.path!));
    }

    expect(await catalog.resumeOffline(play), isTrue);
    File(song.path!).deleteSync();
    expect(await catalog.resumeOffline(play), isFalse);
    expect(calls, 1);
    expect(requests, 0);
  });

  test('未注册 CarPlay 时正常启动，不暴露目录', () async {
    await catalog.bindCarPlay(handler.start);
    expect(await native('children', 'root'), isNull);
    expect(catalog.children('root'), hasLength(4));
    expect(requests, 0);
  });

  test('CarPlay 通道仅传脱敏字段，离线选播，切换后旧 ID 失效', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(car, (call) async {
      calls.add(call.method);
      return null;
    });
    await catalog.bindCarPlay(handler.start);
    expect(calls, ['reload']);
    final list = db.createPlaylist('token=secret');
    db.addToPlaylist(list, song);
    await Future<void>.delayed(Duration.zero);
    expect(calls.length, greaterThan(1));
    final root = await native('children', 'root') as List;
    expect(root.map((row) => row['title']), ['最近', '收藏', '歌单', '离线']);
    final folder = (await native('children', root[2]['id']) as List).single;
    expect(folder['title'], '歌单');
    expect(folder['playable'], false);
    final item = (await native('children', folder['id']) as List).single as Map;
    expect(item.keys, unorderedEquals(['id', 'title', 'artist', 'playable']));
    expect(item['playable'], true);
    final id = item['id'] as String;
    expect(id, matches(RegExp(r'^[a-f0-9]{32}$')));
    expect(await native('delete', id), false);
    expect(await native('play', folder['id']), false);
    expect(await native('play', song.path!), false);
    expect(await native('play', {'id': id}), false);
    expect(handler.selected, isNull);
    expect(await native('play', id), true);
    expect(
      (await catalog.resolve(handler.selected!)).uri,
      Uri.file(song.path!),
    );
    calls.clear();
    services.enter(await services.probe(ServiceProfile.local));
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['reload']);
    expect(await native('play', id), false);
    expect(await native('children', folder['id']), isEmpty);
    await expectLater(
      catalog.resolve(handler.selected!),
      throwsA(isA<MusicError>()),
    );
    expect(requests, 0);
  });

  test('车载冷启动只打开允许恢复的本地曲库，取消或改选立即生效', () async {
    services.leave();
    db.resumeLastService = false;
    await catalog.restoreLocalForVehicle();
    expect(services.current, isNull);
    db.resumeLastService = true;
    final pending = catalog.restoreLocalForVehicle();
    db.clearStartupTarget();
    await pending;
    await catalog.restoreLocalForVehicle();
    expect(services.current, isNull);

    db.rememberService(ServiceProfile.local);
    await catalog.restoreLocalForVehicle();
    final opened = services.current!.gateway;
    await catalog.restoreLocalForVehicle();
    expect(services.current!.gateway, same(opened));
    expect(catalog.children('root'), hasLength(4));
    expect(handler.selected, isNull);
    expect(requests, 0);
  });

  test('车载冷启动不自动探测在线曲库或读取已保存的登录', () async {
    services.leave();
    const vault = MethodChannel('app.openm/server-logins');
    var reads = 0;
    messenger.setMockMethodCallHandler(vault, (call) async {
      reads++;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(vault, null));
    final server = ServiceProfile(
      ServiceKind.webdav,
      'https://music.example',
      rememberLogin: true,
    );
    for (final access in [
      StartupAccess.direct,
      StartupAccess.saved,
      StartupAccess.prompt,
    ]) {
      db.rememberService(server, startup: access);
      expect(db.startupTarget?.access, access);
      await catalog.restoreLocalForVehicle();
      expect(services.current, isNull);
      expect(catalog.children('root'), isEmpty);
    }
    expect(reads, 0);
    expect(requests, 0);
  });

  test('CarPlay 四语言与系统语言同步，历史更新不弹回首页，解绑后可重连', () async {
    final preferences = AppPreferences();
    addTearDown(preferences.dispose);
    final dispatcher = binding.platformDispatcher;
    addTearDown(dispatcher.clearLocalesTestValue);
    final reloads = <Map>[];
    messenger.setMockMethodCallHandler(car, (call) async {
      expect(call.method, 'reload');
      reloads.add(call.arguments as Map);
      return null;
    });
    Future<void> bind() =>
        catalog.bindCarPlay(handler.start, preferences: preferences);
    await bind();
    await bind();
    expect(reloads.single['reset'], isTrue);
    for (final (language, name, titles) in [
      (AppLanguage.zhHans, '听澜', ['最近', '收藏', '歌单', '离线']),
      (AppLanguage.zhHant, '聽瀾', ['最近', '收藏', '歌單', '離線']),
      (
        AppLanguage.en,
        'Tinglan',
        ['Recent', 'Favorites', 'Playlists', 'Offline'],
      ),
      (AppLanguage.ja, '聴瀾', ['最近再生した曲', 'お気に入り', 'プレイリスト', 'オフライン']),
    ]) {
      preferences.setLanguage(language);
      await Future<void>.delayed(Duration.zero);
      final root = await native('children', 'root') as List;
      expect(root.map((row) => row['title']), titles);
      expect(reloads.last['reset'], isTrue);
      final labels = reloads.last['labels'] as Map;
      expect(labels['title'], name);
      expect(
        labels.keys,
        unorderedEquals([
          'title',
          'loading',
          'choose',
          'empty',
          'error',
          'done',
        ]),
      );
      expect(labels.values, everyElement(isNotEmpty));
    }
    expect(reloads, hasLength(4));
    dispatcher.localesTestValue = const [Locale('en', 'GB')];
    preferences.setLanguage(AppLanguage.system);
    await Future<void>.delayed(Duration.zero);
    expect(reloads.last['labels']['title'], 'Tinglan');
    dispatcher.localesTestValue = const [Locale('zh', 'TW')];
    await Future<void>.delayed(Duration.zero);
    expect(reloads.last['labels']['title'], '聽瀾');
    db.markPlayed(song);
    await Future<void>.delayed(Duration.zero);
    expect(reloads.last['reset'], isFalse);
    services.leave();
    await Future<void>.delayed(Duration.zero);
    expect(reloads.last['reset'], isTrue);
    expect(await native('children', 'root'), isEmpty);

    reloads.clear();
    preferences.setLanguage(AppLanguage.en);
    catalog.unbindCarPlay();
    await catalog.restoreLocalForVehicle();
    await Future<void>.delayed(Duration.zero);
    expect(reloads, isEmpty);
    expect(await native('children', 'root'), isNull);
    await bind();
    expect(reloads.single['reset'], isTrue);
    expect(await native('children', 'root'), hasLength(4));
  });

  test('CarPlay 只有实际启动且会话仍匹配才报告成功，不泄露异常', () async {
    messenger.setMockMethodCallHandler(car, (call) async => null);
    final started = Completer<void>();
    final release = Completer<void>();
    var attempt = 0;
    await catalog.bindCarPlay((songs, index) async {
      attempt++;
      if (attempt == 1) throw StateError(song.path!);
      if (attempt == 2) return; // Decoder reported a failure without throwing.
      await handler.start(songs, index);
      if (attempt == 4) {
        started.complete();
        await release.future;
      }
    }, started: (track) => identical(track, handler.selected));
    final folder = (await native('children', 'root') as List).last;
    final songId =
        (await native('children', folder['id']) as List).single['id'];
    expect(await native('play', songId), isFalse);
    expect(await native('play', songId), isFalse);
    expect(await native('play', songId), isTrue);
    final stale = native('play', songId);
    await started.future;
    services.leave();
    release.complete();
    expect(await stale, isFalse);
    expect(await native('play', songId), isFalse);
    expect(attempt, 4);
    expect(requests, 0);
  });

  test('同服务器不同账号隔离下载，浏览与选播不请求网络', () async {
    final profile = ServiceProfile(
      ServiceKind.subsonic,
      'https://music.example',
    );
    Future<void> enter(String user) async {
      services.enter(
        await services.probe(profile, username: user, secret: 'fixture'),
      );
    }

    await enter('alice');
    final track = Track(
      id: '${services.current!.gateway.server!.accountScope}:42',
      source: MusicSource.subsonic,
      title: 'Title',
      artist: 'Artist',
    );
    final path = db.cachePath(track);
    File(path).writeAsBytesSync([1]);
    db.cacheTrack(track, path);
    final before = requests;
    final issued = catalog.children(catalog.children('root').last.id).single;
    expect(issued.title, 'Title');
    expect((await handler.search(' ARTist ')).single.id, issued.id);
    expect(await handler.search('  '), isEmpty);
    await handler.playFromSearch('missing');
    expect(handler.selected, isNull);
    await handler.playFromSearch('title');
    expect(handler.selected?.key, track.key);
    await handler.playFromMediaId(issued.id);
    expect((await catalog.resolve(handler.selected!)).uri, Uri.file(path));
    expect(requests, before);
    final previous = handler.selected!;
    await enter('bob');
    final after = requests;
    expect(catalog.children(catalog.children('root').last.id), isEmpty);
    expect(await handler.search('title'), isEmpty);
    expect(await handler.getMediaItem(issued.id), isNull);
    handler.selected = null;
    await handler.playFromSearch('artist');
    expect(handler.selected, isNull);
    expect(await catalog.select(issued.id, handler.start), false);
    expect(await catalog.quick('offline', handler.start), false);
    await expectLater(catalog.resolve(previous), throwsA(isA<MusicError>()));
    expect(requests, after);
  });

  testWidgets('Android 目录跟随四语言和系统语言，合并刷新、解绑和重新连接', (tester) async {
    final preferences = AppPreferences();
    addTearDown(preferences.dispose);
    final dispatcher = binding.platformDispatcher;
    addTearDown(dispatcher.clearLocalesTestValue);
    final notified = <String>[];
    final labels = <String>[];
    void bind() =>
        catalog.bindAndroid(preferences, labels.add, notify: notified.add);
    addTearDown(catalog.unbindAndroid);
    bind();
    bind();
    expect(labels, ['歌曲']);
    final list = db.createPlaylist('token=hidden');
    db.addToPlaylist(list, song);
    final root = await handler.getChildren(AudioService.browsableRootId);
    final playlist = (await handler.getChildren(root[2].id)).single;
    final expected = [
      AudioService.browsableRootId,
      AudioService.recentRootId,
      ...root.map((item) => item.id),
      playlist.id,
    ];
    for (final (language, titles, fallback) in [
      (AppLanguage.zhHans, ['最近', '收藏', '歌单', '离线'], '歌曲'),
      (AppLanguage.zhHant, ['最近', '收藏', '歌單', '離線'], '歌曲'),
      (
        AppLanguage.en,
        ['Recent', 'Favorites', 'Playlists', 'Offline'],
        'Track',
      ),
      (AppLanguage.ja, ['最近再生した曲', 'お気に入り', 'プレイリスト', 'オフライン'], '曲'),
    ]) {
      preferences.setLanguage(language);
      final folders = await handler.getChildren(AudioService.browsableRootId);
      expect(folders.map((it) => it.title), titles);
      expect(folders.map((it) => it.id), root.map((it) => it.id));
      expect((await handler.getMediaItem(playlist.id))?.title, titles[2]);
      expect(labels.last, fallback);
    }
    dispatcher.localesTestValue = const [Locale('en', 'GB')];
    preferences.setLanguage(AppLanguage.system);
    expect(labels.last, 'Track');
    dispatcher.localesTestValue = const [Locale('zh', 'TW')];
    expect(labels.last, '歌曲');
    expect(catalog.children('root').last.title, '離線');
    db.markPlayed(song);
    await tester.pump(const Duration(milliseconds: 249));
    expect(notified, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(notified, unorderedEquals(expected));
    notified.clear();
    services.leave();
    await tester.pump(const Duration(milliseconds: 250));
    expect(notified, unorderedEquals(expected));
    expect(await handler.getChildren(playlist.id), isEmpty);
    notified.clear();
    preferences.setLanguage(AppLanguage.ja);
    catalog.unbindAndroid();
    preferences.setLanguage(AppLanguage.en);
    await tester.pump(const Duration(milliseconds: 250));
    expect(notified, isEmpty);
    expect(labels.last, '曲');
    bind();
    expect(labels.last, 'Track');
    await tester.pump(const Duration(milliseconds: 250));
    expect(notified, unorderedEquals(expected.take(2)));
    catalog.unbindAndroid();
    expect(requests, 0);
  });

  for (final fail in [false, true]) {
    test('Android 首次浏览、搜索和点播等待同一次初始化，失败=$fail', () async {
      final ready = Completer<AndroidCatalog?>();
      final early = _Handler()..androidCatalog = ready.future;
      var returned = false;
      final page = early.getChildren(AudioService.browsableRootId)
        ..whenComplete(() => returned = true);
      final results = early.search(song.title);
      final play = early.playFromSearch(song.title);
      await Future<void>.delayed(Duration.zero);
      expect(returned, isFalse);
      expect(early.selected, isNull);
      ready.complete(fail ? null : catalog);
      expect(await page, hasLength(fail ? 0 : 4));
      final matches = await results;
      expect(matches, hasLength(fail ? 0 : 1));
      await play;
      expect(early.selected?.key, fail ? isNull : song.key);
      expect(requests, 0);
    });
  }

  test('Android 媒体浏览器先访问最近播放也能回查和选播', () async {
    db.markPlayed(song);
    final recent = await handler.getChildren(AudioService.recentRootId);
    final id = recent.single.id;
    expect((await handler.getMediaItem(id))?.title, song.title);
    await handler.playFromMediaId(id);
    expect(handler.selected?.key, song.key);
    expect(requests, 0);
  });

  test('Android Auto 能按 ID 回查各层目录，切换后不复用旧目录', () async {
    final list = db.createPlaylist('本地歌单');
    db.addToPlaylist(list, song);
    final root = await handler.getChildren(AudioService.browsableRootId);
    final playlist = (await handler.getChildren(root[2].id)).single;
    for (final folder in [...root, playlist]) {
      final item = await handler.getMediaItem(folder.id);
      expect(item?.title, folder.title);
      expect(item?.playable, isFalse);
    }
    services.enter(await services.probe(ServiceProfile.local));
    for (final folder in [...root, playlist]) {
      expect(await handler.getMediaItem(folder.id), isNull);
    }
    expect(requests, 0);
  });

  test('Android Auto 搜索覆盖浏览前 100 首之外，选播复核文件和会话', () async {
    final dir = Directory.systemTemp.createTempSync('android-search-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final paths = <String>[];
    for (var i = 1; i <= 101; i++) {
      final file = makeWave(dir, name: 'Group - Song $i');
      file.writeAsBytesSync(file.readAsBytesSync()..last = i);
      paths.add(file.path);
    }
    expect((await db.importFiles(paths)).added, 101);
    final root = await handler.getChildren(AudioService.browsableRootId);
    final page = await handler.getChildren(root.last.id);
    expect(page, hasLength(100));
    expect(page.map((item) => item.title), isNot(contains(song.title)));
    expect(await handler.search('group'), hasLength(100));
    final match = (await handler.search(song.title)).single;
    expect(match.id, matches(RegExp(r'^[a-f0-9]{32}$')));
    expect((await handler.getMediaItem(match.id))?.title, song.title);
    await handler.playFromSearch(song.artist);
    expect(handler.selected?.key, song.key);
    handler.selected = null;
    await handler.playFromMediaId(match.id);
    expect(
      (await catalog.resolve(handler.selected!)).uri,
      Uri.file(song.path!),
    );
    handler.selected = null;
    services.enter(await services.probe(ServiceProfile.local));
    await handler.playFromMediaId(match.id);
    expect(handler.selected, isNull);
    final fresh = (await handler.search(song.title)).single;
    File(song.path!).deleteSync();
    expect(await handler.getMediaItem(fresh.id), isNull);
    await handler.playFromMediaId(fresh.id);
    expect(handler.selected, isNull);
    expect(requests, 0);
  });

  test('四个目录只返回当前文件，用系统媒体 ID 选播，不信任外部路径', () async {
    db.markPlayed(song);
    db.toggleFavorite(song);
    final list = db.createPlaylist('https://user:pass@host');
    db.addToPlaylist(list, song);
    final folders = await handler.getChildren(AudioService.browsableRootId);
    expect(folders.map((item) => item.title), ['最近', '收藏', '歌单', '离线']);
    for (final folder in folders) {
      expect(folder.playable, false);
      var items = await handler.getChildren(folder.id);
      if (folder.title == '歌单') {
        expect(items.single.title, '歌单');
        items = await handler.getChildren(items.single.id);
      }
      final item = items.single;
      expect(item.playable, true);
      expect(item.id, matches(RegExp(r'^[a-f0-9]{32}$')));
      expect(item.extras, isNull);
      expect(item.artUri, isNull);
      expect((await handler.getMediaItem(item.id))?.title, song.title);
      handler.selected = null;
      await handler.playFromMediaId(item.id, {
        'uri': 'https://example.invalid',
      });
      expect(
        (await catalog.resolve(handler.selected!)).uri,
        Uri.file(song.path!),
      );
    }
    expect(
      catalog.children(AudioService.recentRootId).single.title,
      song.title,
    );
  });

  test('拒绝伪造、过期收藏、目录以及未知快捷指令', () async {
    db.toggleFavorite(song);
    final folder = catalog.children('root')[1];
    final old = catalog.children(folder.id).single;
    db.toggleFavorite(song);
    for (final id in [
      song.path!,
      song.key,
      folder.id,
      old.id,
      'https://example.invalid',
    ]) {
      await handler.playFromMediaId(id);
    }
    expect(await catalog.quick('playFromUri', handler.start), false);
    expect(await catalog.quick('favorites', handler.start), false);
    expect(handler.selected, isNull);
    expect(await catalog.quick('offline', handler.start), true);
    File(song.path!).deleteSync();
    await expectLater(
      catalog.resolve(handler.selected!),
      throwsA(isA<MusicError>()),
    );
    expect(await catalog.quick('offline', handler.start), false);
  });

  test('切换连接后旧令牌与待解析队列立即失效，退出后不自动重连', () async {
    final folder = catalog.children('root').last;
    final old = catalog.children(folder.id).single;
    await handler.playFromMediaId(old.id);
    services.enter(await services.probe(ServiceProfile.local));
    await expectLater(
      catalog.resolve(handler.selected!),
      throwsA(isA<MusicError>()),
    );
    expect(catalog.children(folder.id), isEmpty);
    expect(await catalog.select(old.id, handler.start), false);
    expect(catalog.item(old.id), isNull);
    services.leave();
    expect(catalog.children('root'), isEmpty);
    expect(await catalog.quick('offline', handler.start), false);
  });

  test('队列屏蔽敏感标签与资源标识', () {
    final item = androidQueueItem(
      const Track(
        id: 'secret',
        title: '/data/foo',
        artist: 'Bearer secret',
        album: 'token=secret',
      ),
    );
    expect(item.title, '歌曲');
    expect(item.artist, isEmpty);
    expect(item.album, isEmpty);
    expect(item.id, isNot(contains('secret')));
  });
}
