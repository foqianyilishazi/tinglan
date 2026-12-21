import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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
  TestWidgetsFlutterBinding.ensureInitialized();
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
    addTearDown(() {
      car.setMethodCallHandler(null);
      messenger.setMockMethodCallHandler(car, null);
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
    await enter('bob');
    final after = requests;
    expect(catalog.children(catalog.children('root').last.id), isEmpty);
    expect(await catalog.select(issued.id, handler.start), false);
    expect(await catalog.quick('offline', handler.start), false);
    await expectLater(
      catalog.resolve(handler.selected!),
      throwsA(isA<MusicError>()),
    );
    expect(requests, after);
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
