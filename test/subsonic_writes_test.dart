import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/subsonic.dart';
import 'package:openm/core/track.dart';

const _id = '9/3&5';
const _a = {'id': 'a&1', 'title': '海浪'};
const _b = {'id': 'b', 'title': '春风'};
const _mine = {'id': _id, 'name': '晚风', 'owner': '听众'};

http.Response _ok([Map data = const {}]) => http.Response.bytes(
  utf8.encode(
    jsonEncode({
      'subsonic-response': {'status': 'ok', ...data},
    }),
  ),
  200,
);

http.Response _playlists(List<Map> rows) => _ok({
  'playlists': {'playlist': rows},
});

http.Response _detail(List entries, {bool readonly = false}) => _ok({
  'playlist': {..._mine, 'entry': entries, 'readonly': readonly},
});

String _method(http.Request request) =>
    request.url.pathSegments.last.split('.').first;

SubsonicClient _server(
  MockClientHandler handler, {
  Duration? timeout,
  String user = '听众',
}) {
  final server = SubsonicClient(
    base: Uri.parse('https://navidrome.example/music'),
    username: user,
    password: 'fixture-only',
    client: () => MockClient(handler),
    timeout: timeout ?? const Duration(seconds: 12),
  );
  addTearDown(server.close);
  return server;
}

Track _track(SubsonicClient server) => Track(
  id: '${server.scope}:a&1',
  source: MusicSource.subsonic,
  title: '海浪',
  artist: '汀',
);

void main() {
  final rejected = throwsA(isA<MusicError>());

  test('收藏投影覆盖旧曲目，读取不触发写入通知，使用单首原始 id', () async {
    final calls = <String>[];
    final salts = <String>{};
    var starred = true;
    final server = _server((request) async {
      final method = _method(request);
      final params = request.url.queryParameters;
      calls.add(method);
      expect(request.followRedirects, isFalse);
      expect(request.url.scheme, 'https');
      expect(params.containsKey('p'), isFalse);
      expect(params['t']?.length, 32);
      expect(salts.add(params['s']!), isTrue);
      if (method == 'search3') {
        return _ok({
          'searchResult3': {
            'song': [
              {..._a, 'starred': '2025-02-02T15:00:05.123Z'},
              _b,
            ],
          },
        });
      }
      if (method == 'getStarred2') {
        return _ok({
          'starred2': {
            'album': [_b],
            if (starred) 'song': [_a, _a],
          },
        });
      }
      expect(params['id'], _a['id']);
      expect(params.containsKey('albumId'), isFalse);
      return _ok();
    });
    final tracks = await server.search('海');
    expect(tracks.first.starred, isTrue);
    expect(server.isStarred(tracks.first), isTrue);
    expect(server.isStarred(tracks.last), isFalse);
    final favorites = await server.starredSongs();
    expect(favorites.single.starred, isTrue);
    expect(server.starsRevision.value, 0);
    await server.setStarred(favorites.single, false);
    expect(server.isStarred(tracks.first), isFalse);
    await server.setStarred(tracks.first, true);
    expect(server.isStarred(favorites.single), isTrue);
    starred = false;
    expect(await server.starredSongs(), isEmpty);
    expect(server.isStarred(tracks.first), isFalse);
    expect(server.starsRevision.value, 2);
    expect(server.playlistsRevision.value, 0);
    expect(calls, ['search3', 'getStarred2', 'unstar', 'star', 'getStarred2']);
  });

  test('创建、改名、追加、删除只写一次且按协议区分 id 与 playlistId', () async {
    final calls = <String>[];
    final server = _server((request) async {
      final params = request.url.queryParameters;
      final method = _method(request);
      if (method == 'getPlaylists') return _playlists([_mine]);
      calls.add(method);
      switch (method) {
        case 'createPlaylist':
          expect(params['name'], '早晨 & 海');
          expect(params['songId'], calls.length == 1 ? null : _a['id']);
          expect(params.containsKey('playlistId'), isFalse);
        case 'updatePlaylist':
          expect(params['playlistId'], _id);
          expect(params['name'], calls.length == 3 ? '夜' : null);
          expect(params['songIdToAdd'], calls.length == 4 ? _a['id'] : null);
          expect(params.containsKey('songIndexToRemove'), isFalse);
        case 'deletePlaylist':
          expect(params['id'], _id);
          expect(params.containsKey('playlistId'), isFalse);
        default:
          fail('unexpected request');
      }
      return _ok();
    });
    final list = (await server.playlists()).single;
    await server.createPlaylist(' 早晨 & 海 ');
    await server.createPlaylist('早晨 & 海', song: _track(server));
    await server.renamePlaylist(list, '夜');
    await server.playlists();
    expect(server.canEdit(list), isTrue);
    await server.addToPlaylist(list, _track(server));
    await server.deletePlaylist(list);
    expect(server.canEdit(list), isFalse);
    await expectLater(server.deletePlaylist(list), rejected);
    expect(calls, [
      'createPlaylist',
      'createPlaylist',
      'updatePlaylist',
      'updatePlaylist',
      'deletePlaylist',
    ]);
    expect(server.playlistsRevision.value, 5);
    expect(server.starsRevision.value, 0);
  });

  test('他人或缺少所有者、只读、过期及跨会话对象拒绝写入', () async {
    var locked = false;
    var requests = 0;
    final client = _server((request) async {
      requests++;
      return _playlists([
        {..._mine, 'readonly': locked},
        {..._mine, 'id': '2', 'owner': '他人'},
        {'id': '3', 'name': '旧歌单'},
        {..._mine, 'id': '4', 'readonly': true},
      ]);
    });
    final other = _server((request) async => _playlists([_mine]));
    final lists = await client.playlists();
    expect(lists.map(client.canEdit), [true, false, false, false]);
    final another = (await other.playlists()).single;
    for (final list in [...lists.skip(1), another]) {
      await expectLater(client.deletePlaylist(list), rejected);
      await expectLater(client.renamePlaylist(list, '悦'), rejected);
      await expectLater(client.addToPlaylist(list, _track(client)), rejected);
    }
    final otherUser = _server((request) async => _ok(), user: '旁人');
    final outside = _track(otherUser);
    await expectLater(client.addToPlaylist(lists.first, outside), rejected);
    await expectLater(client.createPlaylist('测试', song: outside), rejected);
    await expectLater(client.setStarred(outside, true), rejected);
    await expectLater(client.createPlaylist(' '), rejected);
    await expectLater(client.renamePlaylist(lists.first, 'X\nY'), rejected);
    await expectLater(client.createPlaylist('歌' * 129), rejected);
    expect(requests, 1);
    locked = true;
    await client.playlists();
    expect(client.canEdit(lists.first), isFalse);
    expect(client.playlistsRevision.value, 0);
    client.close();
    await expectLater(client.createPlaylist('晚风'), rejected);
    expect(requests, 2);
  });

  test('重复项按过滤前原始行号移除，写入前校验完整快照', () async {
    final calls = <String>[];
    const rows = [
      _a,
      null,
      {'isVideo': true, ..._b},
      _b,
      _a,
    ];
    var entries = <Object?>[...rows];
    var readonly = false;
    final server = _server((request) async {
      final method = _method(request);
      calls.add(method);
      if (method == 'getPlaylists') return _playlists([_mine]);
      if (method == 'getPlaylist') return _detail(entries, readonly: readonly);
      expect(method, 'updatePlaylist');
      final params = request.url.queryParameters;
      expect(params['playlistId'], _id);
      expect(params['songIndexToRemove'], '4');
      return _ok();
    });
    final list = (await server.playlists()).single;
    final original = await server.playlistSongs(list.id);
    expect(original.map((song) => song.playlistIndex), [0, 3, 4]);
    await server.removeFromPlaylist(list, original, 2);
    expect(calls, [
      'getPlaylists',
      'getPlaylist',
      'getPlaylist',
      'updatePlaylist',
    ]);
    await expectLater(server.removeFromPlaylist(list, original, 3), rejected);
    await expectLater(
      server.removeFromPlaylist(list, original.reversed.toList(), 0),
      rejected,
    );
    entries = [_a, _b, _a];
    await expectLater(server.removeFromPlaylist(list, original, 2), rejected);
    entries = [_b, null, null, _a, _a];
    await expectLater(server.removeFromPlaylist(list, original, 2), rejected);
    entries = [...rows];
    readonly = true;
    await expectLater(server.removeFromPlaylist(list, original, 2), rejected);
    expect(server.playlistsRevision.value, 1);
    expect(calls.where((method) => method == 'updatePlaylist'), hasLength(1));
  });

  test('失败不修改投影、不透传响应内容、不重放写入', () async {
    var calls = 0;
    final client = _server((request) async {
      calls++;
      return switch (calls) {
        1 => _ok({
          'status': 'failed',
          'error': {'code': 50, 'message': 'private'},
        }),
        2 => http.Response('private', 403),
        3 => http.Response('private', 307),
        _ => http.Response('private', 503),
      };
    });
    final song = _track(client);
    for (var n = 1; n <= 4; n++) {
      await expectLater(
        client.setStarred(song, true),
        throwsA(
          isA<MusicError>().having(
            (e) => e.message,
            '提示',
            isNot(contains('private')),
          ),
        ),
      );
      expect(calls, n);
      expect(client.starsRevision.value, 0);
      expect(client.isStarred(song), isFalse);
    }
  });

  test('拒绝并发重复写入；收藏旧响应不得覆盖新操作', () async {
    final pendingStars = Completer<http.Response>();
    final pendingWrite = Completer<http.Response>();
    final calls = <String>[];
    final server = _server((request) async {
      final method = _method(request);
      calls.add(method);
      return method == 'getStarred2'
          ? pendingStars.future
          : pendingWrite.future;
    });
    final track = _track(server);
    final old = server.starredSongs();
    final writing = server.setStarred(track, true);
    await expectLater(server.setStarred(track, true), rejected);
    pendingWrite.complete(_ok());
    await writing;
    pendingStars.complete(_ok({'starred2': {}}));
    await old;
    expect(server.isStarred(track), isTrue);
    expect(calls, ['getStarred2', 'star']);
    expect(server.starsRevision.value, 1);
  });

  test('写入超时不自动重试，提示刷新确认；迟到成功不能通知或覆盖新状态', () async {
    final pending = Completer<http.Response>();
    final calls = <String>[];
    final client = _server((request) async {
      final method = _method(request);
      calls.add(method);
      if (method == 'getPlaylists') return _playlists([_mine]);
      if (method == 'updatePlaylist') return pending.future;
      return _ok();
    }, timeout: const Duration(milliseconds: 60));
    final list = (await client.playlists()).single;
    await expectLater(
      client.addToPlaylist(list, _track(client)),
      throwsA(
        isA<MusicError>()
            .having((e) => e.message, '说明', contains('刷新确认'))
            .having((e) => e.retryable, '重试', isFalse),
      ),
    );
    expect(client.playlistsRevision.value, 0);
    pending.complete(_ok());
    await Future<void>.delayed(Duration.zero);
    expect(client.playlistsRevision.value, 0);
    expect(calls, ['getPlaylists', 'updatePlaylist']);
  });

  test('删除期间或删除前发出的旧列表响应不能恢复写入权限', () async {
    final pending = Completer<http.Response>();
    var loads = 0;
    final calls = <String>[];
    final client = _server((request) async {
      final method = _method(request);
      calls.add(method);
      if (method == 'getPlaylists') {
        if (++loads == 1) return _playlists([_mine]);
        return pending.future;
      }
      return _ok();
    });
    final list = (await client.playlists()).single;
    final old = client.playlists();
    await Future<void>.delayed(Duration.zero);
    await client.deletePlaylist(list);
    pending.complete(_playlists([_mine]));
    final stale = (await old).single;
    expect(client.canEdit(stale), isFalse);
    await expectLater(client.deletePlaylist(stale), rejected);
    expect(calls, ['getPlaylists', 'getPlaylists', 'deletePlaylist']);
  });

  test('移除复查期间断开，晚到结果不能触发下一次写入', () async {
    final pending = Completer<http.Response>();
    final entered = Completer<void>();
    final calls = <String>[];
    final server = _server((request) async {
      final method = _method(request);
      calls.add(method);
      if (method == 'getPlaylists') return _playlists([_mine]);
      if (calls.length == 2) return _detail([_a]);
      entered.complete();
      return pending.future;
    });
    final list = (await server.playlists()).single;
    final songs = await server.playlistSongs(_id);
    final pendingRemove = server.removeFromPlaylist(list, songs, 0);
    await entered.future;
    await expectLater(server.addToPlaylist(list, songs.first), rejected);
    server.close();
    pending.complete(_detail([_a]));
    await expectLater(pendingRemove, rejected);
    expect(calls, ['getPlaylists', 'getPlaylist', 'getPlaylist']);
  });
}
