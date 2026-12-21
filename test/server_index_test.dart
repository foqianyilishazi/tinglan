import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/server_index.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/subsonic.dart';
import 'package:openm/core/track.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory dir;
  late Library db;
  late SubsonicClient client;
  late List<Map<String, Object>> songs;
  late List<int> offsets;
  final profile = ServiceProfile(
    ServiceKind.navidrome,
    'https://music.example',
  );
  final key = profile.key;
  Future<void> Function(int offset)? onPage;

  SubsonicClient connect(String name) => SubsonicClient(
    base: Uri.parse(profile.address),
    username: name,
    password: 'fixture-only',
    client: () => MockClient((request) async {
      expect(request.url.path, '/rest/search3.view');
      final offset = int.parse(request.url.queryParameters['songOffset']!);
      offsets.add(offset);
      await onPage?.call(offset);
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'subsonic-response': {
              'status': 'ok',
              'searchResult3': {'song': songs.skip(offset).take(100).toList()},
            },
          }),
        ),
        200,
      );
    }),
  );

  setUp(() {
    onPage = null;
    offsets = [];
    dir = Directory.systemTemp.createTempSync('tinglan-sync-');
    db = Library.open(dir);
    db.rememberService(profile);
    client = connect('listener-A');
    songs = List.generate(
      105,
      (i) => {
        'id': 's$i',
        'title': '音乐 $i',
        'artist': '艺术家',
        'album': 'Summer',
        'suffix': 'flac',
        'bitRate': 987,
        'track': i + 1,
        'path': 'private-path',
        'url': 'https://private.example/',
      },
    );
  });

  tearDown(() {
    client.close();
    db.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<void> sync() async {
    await db.serverIndex.sync(
      key,
      client,
      cancelled: () => false,
      progress: (_) {},
    );
  }

  test('两万首稀疏索引按排序游标翻页，播放游标与页面刷新互不干扰', () async {
    songs = List.generate(
      20000,
      (i) => {
        'id': 's$i',
        'title': i % 37 == 0 ? 'needle $i' : 'other $i',
        'artist': 'A',
        'album': 'B',
      },
    );
    await sync();
    offsets.clear();
    final pages = db.serverIndex.browse(key, client, query: 'NEEDLE');
    await pages.load();
    final playback = pages.continuation();
    await pages.load();
    expect(pages.songs.length, 200);
    await pages.load(refresh: true);
    expect(pages.songs.length, 100);
    final result = [...pages.songs];
    while (playback.hasMore) {
      result.addAll(await playback.takeNext());
    }
    expect(result.map((s) => s.title), [
      for (var i = 0; i < 20000; i += 37) 'needle $i',
    ]);
    expect(offsets, isEmpty);
  });

  test('按账号及服务器隔离曲库索引，重启后按页读取、过滤，不写登录与服务器路径', () async {
    final progress = <int>[];
    final result = await db.serverIndex.sync(
      key,
      client,
      cancelled: () => false,
      progress: progress.add,
    );
    expect(result, (written: 105, removed: 0));
    expect(progress, [100, 105]);
    expect(offsets, [0, 100]);
    db.dispose();
    final sqlite = sqlite3.open('${dir.path}/library.sqlite');
    final metadata = sqlite.select('SELECT * FROM server_index').toString();
    sqlite.dispose();
    for (final value in [
      'listener-A',
      'fixture-only',
      'private-path',
      'private.example',
    ]) {
      expect(metadata, isNot(contains(value)));
    }
    db = Library.open(dir);
    final b = connect('listener-B');
    addTearDown(b.close);
    expect(db.serverIndex.status(key, b), isNull);
    expect(db.serverIndex.status('other', client), isNull);
    final pages = db.serverIndex.browse(key, client, query: 'sUmMeR');
    await pages.load();
    expect(pages.songs, hasLength(100));
    expect(pages.songs.first.audioDetails, 'FLAC  ·  987 kbps');
    expect(pages.songs.first.trackNumber, 1);
    final more = await pages.continuation().takeNext();
    expect(more, hasLength(5));
    final filter = db.serverIndex.browse(key, client, query: '音乐 101');
    await filter.load();
    expect(filter.songs.single.title, '音乐 101');
    expect(offsets, [0, 100]);
    expect(db.tracks, isEmpty);
    db.forgetProfile(profile);
    expect(db.serverIndex.status(key, client), isNull);
    await pages.load();
    expect(pages.error, isNotNull);
  });

  test('未变化的行不写入，只合并变动并清除缺失曲目', () async {
    await sync();
    expect(
      await db.serverIndex.sync(
        key,
        client,
        cancelled: () => false,
        progress: (_) {},
      ),
      (written: 0, removed: 0),
    );
    songs.first['title'] = '新标题';
    songs.removeLast();
    expect(
      await db.serverIndex.sync(
        key,
        client,
        cancelled: () => false,
        progress: (_) {},
      ),
      (written: 1, removed: 1),
    );
    final pages = db.serverIndex.browse(key, client);
    await pages.load();
    await pages.load();
    expect(pages.songs.first.title, '新标题');
    expect(pages.songs, hasLength(104));
  });

  test('重复同步仍能跨页接播，真正变化后不会拼接两个版本的曲库', () async {
    await sync();
    final pages = db.serverIndex.browse(key, client);
    await pages.load();
    final tail = pages.continuation();
    await sync();
    expect((await tail.takeNext()).first.title, '音乐 100');
    songs.last['title'] = '更新后的歌名';
    await sync();
    await expectLater(
      pages.continuation().takeNext(),
      throwsA(
        isA<MusicError>().having((e) => e.message, '提示', contains('重新选歌')),
      ),
    );
  });

  test('取消后在途请求断网，以及关闭曲库时有请求未结束，均安全退出', () async {
    await sync();
    final before = db.serverIndex.status(key, client);
    var cancel = false;
    Future<IndexChanges?> start() => db.serverIndex.sync(
      key,
      client,
      cancelled: () => cancel,
      progress: (_) {},
    );
    final first = Completer<void>();
    final started = Completer<void>();
    onPage = (_) {
      started.complete();
      return first.future;
    };
    final cancelled = start();
    await started.future;
    cancel = true;
    first.completeError(const SocketException('offline'));
    expect(await cancelled, isNull);
    expect(db.serverIndex.status(key, client), before);

    cancel = false;
    final last = Completer<void>();
    onPage = (_) => last.future;
    final closed = start();
    db.dispose();
    db = Library.open(dir);
    last.complete();
    expect(await closed, isNull);
    expect(db.serverIndex.status(key, client), before);
  });

  test('取消、断网、重复页、无效数据均不替换已同步数据', () async {
    await sync();
    final before = db.serverIndex.status(key, client);
    var cancel = false;
    final result = await db.serverIndex.sync(
      key,
      client,
      cancelled: () => cancel,
      progress: (_) => cancel = true,
    );
    expect(result, isNull);
    onPage = (offset) async {
      if (offset > 0) throw const SocketException('offline');
    };
    await expectLater(sync(), throwsA(isA<MusicError>()));
    onPage = null;
    songs.last['id'] = 's0';
    await expectLater(sync(), throwsA(isA<MusicError>()));
    songs.last.remove('title');
    await expectLater(sync(), throwsA(isA<MusicError>()));
    expect(db.serverIndex.status(key, client), before);
  });

  test('拒绝并发，忘记服务器后未完成的扫描不可恢复旧数据', () async {
    await sync();
    final pending = Completer<void>();
    onPage = (_) => pending.future;
    final request = sync();
    await expectLater(sync(), throwsA(isA<MusicError>()));
    db.forgetService(profile.kind);
    pending.complete();
    await request;
    expect(db.serverIndex.status(key, client), isNull);
  });
}
