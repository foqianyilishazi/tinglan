import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/connections.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/track.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory home;
  late Library db;
  late ClientConnections services;
  final profile = ServiceProfile(ServiceKind.navidrome, 'https://demo.example');
  const source = MusicSource.subsonic;
  const progress = Duration(seconds: 28);
  var covers = 0;
  var serverUserId = 'first';
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );

  void open() {
    db = Library.open(home);
    services = ClientConnections(
      db,
      client: () => MockClient((request) async {
        final method = request.url.pathSegments.last;
        if (method == 'getCoverArt.view') {
          covers++;
          return http.Response.bytes(
            png,
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        if (method == 'AuthenticateByName') {
          return http.Response(
            jsonEncode({
              'User': {'Id': serverUserId},
              'AccessToken': 'fixture',
            }),
            200,
          );
        }
        if (method == 'api') return http.Response('[]', 200);
        final data = switch (method) {
          'ping.view' => {},
          'getRandomSongs.view' => {
            'randomSongs': {
              'song': [
                for (final id in ['1', '2'])
                  {
                    'id': id,
                    'title': 'Song $id',
                    'duration': 120,
                    'coverArt': 'art-$id',
                  },
              ],
            },
          },
          _ => throw StateError('unexpected request'),
        };
        return http.Response(
          jsonEncode({
            'subsonic-response': {'status': 'ok', ...data},
          }),
          200,
        );
      }),
    );
  }

  Future<MusicConnection> enter(
    String username, {
    String secret = 'test-password',
    ServiceProfile? target,
  }) async {
    final c = await services.probe(
      target ?? profile,
      username: username,
      secret: secret,
    );
    services.enter(c);
    return c;
  }

  setUp(() {
    covers = 0;
    home = Directory.systemTemp.createTempSync('tinglan-listening-');
    open();
  });
  tearDown(() {
    services.leave();
    db.dispose();
    home.deleteSync(recursive: true);
  });

  for (final kind in [ServiceKind.jellyfin, ServiceKind.emby]) {
    test('${kind.label} 同名新账号不继承历史，同一账号改名后保留', () async {
      final target = ServiceProfile(kind, 'https://media.example');
      serverUserId = 'original';
      final a = (await enter('fixture', target: target)).gateway;
      final scope = a.historyScope!;
      db.rememberSearch(scope, target.source, 'first');
      serverUserId = 'reassigned';
      final b = (await enter('fixture', target: target)).gateway;
      expect(db.searchHistory(b.historyScope!, target.source), isEmpty);
      serverUserId = 'original';
      final c = (await enter('renamed', target: target)).gateway;
      expect(c.historyScope, scope);
      expect(db.searchHistory(c.historyScope!, target.source), ['first']);
    });
  }

  test('试连不记，账号隔离，重启续播保留重复项和随机顺序，用当前登录重新解析', () async {
    final probe = await services.probe(
      profile,
      username: 'probe',
      secret: 'test',
    );
    expect(probe.gateway.history, isNull);
    expect(db.savedProfiles, isEmpty);
    probe.gateway.close();
    final a = (await enter('fixture-account')).gateway;
    final songs = await a.server!.randomSongs();
    final history = a.history!;
    final scope = a.historyScope!;
    history.markPlayed(songs.first);
    history.markPlayed(songs.last);
    history.markPlayed(songs.first);
    final first = await a.resolve(songs.first);
    const local = Track(id: 'local', title: 'not in queue', artist: 'local');
    final queue = [songs.first, local, songs.last, songs.first];
    history.resume.save(
      queue,
      3,
      progress,
      RepeatMode.shuffle,
      shuffle: (indices: [2, 1, 0, 3], cursor: 3),
    );
    db.rememberSearch(scope, source, '清晨');
    expect(await a.artwork(songs.first), png);
    final b = (await enter('other')).gateway;
    expect(b.history!.recent, isEmpty);
    expect(b.history!.resume.read(), isNull);
    expect(db.searchHistory(b.historyScope!, source), isEmpty);
    expect(await b.artwork(songs.first), isNull);
    b.history!.markPlayed(songs.first);
    expect(b.history!.recent, isEmpty);
    expect(a.historyScope, isNull);
    services.leave();
    db.dispose();
    open();
    final changed = (await enter('fixture-account', secret: 'changed')).gateway;
    expect(changed.historyScope, scope);
    expect(db.searchHistory(scope, source), ['清晨']);
    expect(changed.history!.recent.map((s) => s.key), songs.map((s) => s.key));
    final saved = changed.history!.resume.read()!;
    expect(saved.tracks.map((s) => s.key), [
      songs.first.key,
      songs.last.key,
      songs.first.key,
    ]);
    expect(saved.index, 2);
    expect(saved.position, progress);
    expect(saved.shuffle!.indices, [1, 0, 2]);
    expect(saved.shuffle!.cursor, 2);
    expect(saved.repeat, RepeatMode.shuffle);
    final selected = saved.tracks[saved.index];
    expect(await changed.artwork(selected), png);
    expect(covers, 1);
    final fresh = await changed.resolve(selected);
    expect(fresh.uri.path, first.uri.path);
    expect(fresh.uri.queryParameters['id'], '1');
    expect(fresh.uri != first.uri, isTrue);
    final stored = latin1.decode(
      File('${home.path}/library.sqlite').readAsBytesSync(),
    );
    for (final word in [
      'fixture-account',
      'test-password',
      'stream.view',
      'not in queue',
    ]) {
      expect(stored.contains(word), isFalse);
    }
  });

  test('忘记同址多个账号时清除搜索、队列、历史和封面，保留另一服务', () async {
    for (final user in ['a', 'b']) {
      final g = (await enter(user)).gateway;
      final songs = await g.server!.randomSongs();
      g.history!.markPlayed(songs.first);
      g.history!.resume.save(songs, 0, progress, RepeatMode.one);
      db.rememberSearch(g.historyScope!, source, '私有搜索');
      expect(await g.artwork(songs.first), png);
    }
    final other = ServiceProfile(
      ServiceKind.navidrome,
      'https://other.example',
    );
    final g = (await enter('a', target: other)).gateway;
    db.rememberSearch(g.historyScope!, source, '其他服务');
    await services.forget(profile);
    expect(db.searchHistory(g.historyScope!, source), ['其他服务']);
    for (final user in ['a', 'b']) {
      final fresh = (await enter(user)).gateway;
      expect(db.searchHistory(fresh.historyScope!, source), isEmpty);
      expect(fresh.history!.resume.read(), isNull);
      expect(fresh.history!.recent, isEmpty);
      expect(
        await fresh.artwork((await fresh.server!.randomSongs()).first),
        png,
      );
    }
    expect(covers, 4);
  });

  test('Meting 按令牌摘要隔离，不保存路径或临时媒体地址，最近列表限制 50 首', () async {
    final meting = ServiceProfile(ServiceKind.meting, 'https://meting.example');
    final a = (await enter(
      '',
      target: meting,
      secret: 'bEaReR test-only-one',
    )).gateway;
    final history = a.history!;
    const url = 'https://private.example/audio?query=private';
    const song = Track(
      id: 'safe',
      title: 'track',
      artist: 'a',
      source: MusicSource.kugou,
      path: '/private/path',
      artworkId: url,
      lyricId: url,
    );
    const unsafe = Track(
      id: url,
      title: 'bad',
      artist: 'b',
      source: MusicSource.kugou,
    );
    for (var i = 0; i < 55; i++) {
      history.markPlayed(
        Track(
          id: '$i',
          title: 'test',
          artist: 'test',
          source: MusicSource.kugou,
        ),
      );
    }
    history.markPlayed(song);
    history.markPlayed(unsafe);
    history.resume.save([song, unsafe], 0, progress, RepeatMode.one);
    final b = (await enter(
      '',
      target: meting,
      secret: 'test-only-two',
    )).gateway;
    expect(b.history!.recent, isEmpty);
    expect(b.history!.resume.read(), isNull);
    final h = (await enter(
      '',
      target: meting,
      secret: 'test-only-one',
    )).gateway.history!;
    expect(h.recent.length, 50);
    final entry = h.resume.read()!.tracks.single;
    expect(entry.key, song.key);
    expect(entry.path, isNull);
    expect(entry.artworkId, isNull);
    expect(entry.lyricId, isNull);
    final stored = latin1.decode(
      File('${home.path}/library.sqlite').readAsBytesSync(),
    );
    for (final word in [
      'test-only-one',
      'test-only-two',
      'private.example',
      '/private/path',
    ]) {
      expect(stored.contains(word), isFalse);
    }
    h.clearRecent();
    expect(h.recent, isEmpty);
    expect(h.resume.read()!.position, progress);
    await services.forget(meting);
    expect(
      (await enter(
        '',
        target: meting,
        secret: 'test-only-one',
      )).gateway.history!.resume.read(),
      isNull,
    );
  });

  test('首页歌单只保留当前账号最近三项，重开去重、改名、删除及清空', () {
    final h = db.openHistory('one', (_) => true);
    for (final id in ['a', 'b', 'c', 'd', 'b']) {
      h.markList(id, '通勤$id');
    }
    h.markList('https://example.com/?token=x', '错误地址');
    h.markList('x', 'https://private.example');
    final fresh = db.openHistory('one', (_) => true);
    expect(fresh.recentLists.map((e) => e.id), ['b', 'd', 'c']);
    expect(db.openHistory('two', (_) => true).recentLists, isEmpty);
    fresh.updateList('d', name: '回家');
    fresh.updateList('b');
    expect(fresh.recentLists.first.name, '回家');
    fresh.clearRecent();
    expect(db.openHistory('one', (_) => true).recentLists, isEmpty);
  });

  test('损坏的可选历史或路径不会让首页崩溃或恢复外部文件', () {
    final raw = sqlite3.open('${home.path}/library.sqlite');
    addTearDown(raw.dispose);
    for (final row in {
      'recent': '{',
      'search.kugou': 'broken',
      'queue': '[{"id":"1","source":"kugou","path":"/tmp/external.mp3"}]',
      'cursor': '{"key":"kugou:1","ms":0,"repeat":"all"}',
    }.entries) {
      raw.execute('INSERT INTO settings VALUES(?,?)', [
        'history.test.${row.key}',
        row.value,
      ]);
    }
    final h = db.openHistory('test', (_) => true);
    expect(h.recent, isEmpty);
    expect(h.resume.read(), isNull);
    expect(db.searchHistory('test', MusicSource.kugou), isEmpty);
  });
}
