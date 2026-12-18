import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/subsonic.dart';
import 'package:openm/core/track.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/ui/server_catalog.dart';
import 'package:openm/ui/style.dart';
import 'package:openm/ui/tracks.dart';

const _album = {'id': 'al&1', 'name': '归航', 'year': 2020, 'songCount': 3};
const _artist = {'id': 'ar/1', 'name': '听海的人', 'albumCount': 1};
const _songs = [
  {'id': 'c', 'title': '暮色', 'track': 1, 'discNumber': 2},
  {'id': 'a', 'title': '朝阳', 'track': 1, 'discNumber': 1},
  {'id': 'b', 'title': '午后', 'track': 2, 'discNumber': 1},
];
const _denied = {
  'status': 'failed',
  'error': {'code': 50, 'message': 'private'},
};

http.Response _ok(Map data) => http.Response.bytes(
  utf8.encode(
    jsonEncode({
      'subsonic-response': {'status': 'ok', ...data},
    }),
  ),
  200,
);

SubsonicClient _client(MockClientHandler handler) {
  final server = SubsonicClient(
    base: Uri.parse('https://demo.example/music'),
    username: 'listener',
    password: 'fixture-only',
    client: () => MockClient(handler),
  );
  addTearDown(server.close);
  return server;
}

class _Player extends Fake implements Player {
  @override
  List<Track> tracks = [];
  @override
  int index = -1;
  @override
  Track? get current => index < 0 ? null : tracks[index];

  @override
  Future<void> start(
    List<Track> tracks,
    int index, {
    Duration initialPosition = Duration.zero,
    RepeatMode? initialRepeat,
  }) async {
    this.tracks = tracks;
    this.index = index;
  }
}

Future<_Player> _launch(
  WidgetTester tester,
  SubsonicClient client, {
  bool artists = false,
}) async {
  final directory = Directory.systemTemp.createTempSync(
    'openm-server-catalog-',
  );
  final library = Library.open(directory);
  final gateway = Gateway(() => client.base.toString(), server: client);
  final player = _Player();
  addTearDown(() {
    gateway.close();
    library.dispose();
    directory.deleteSync(recursive: true);
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: playerTheme(Brightness.light),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: ServerCatalog(
            gateway: gateway,
            library: library,
            player: player,
            artists: artists,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return player;
}

void main() {
  final invalid = throwsA(isA<MusicError>());

  test('专辑按服务端行数分页，同页合并请求，忽略重复条目与格式错误的行', () async {
    final offsets = <String>[];
    var repeat = true;
    var denied = false;
    final client = _client((request) async {
      expect(request.url.path, '/music/rest/getAlbumList2.view');
      final params = request.url.queryParameters;
      expect(params['type'], 'alphabeticalByName');
      expect(params['size'], '100');
      offsets.add(params['offset']!);
      if (denied) return _ok(_denied);
      return _ok({
        'albumList2': {
          'album': repeat
              ? [
                  for (var i = 0; i < 98; i++) {'id': i, 'name': '专辑$i'},
                  {'id': 0, 'name': '重复'},
                  {'id': 99},
                ]
              : [
                  {'id': 97, 'name': '重复'},
                  _album,
                ],
        },
      });
    });
    await expectLater(client.albumPage(offset: -1), invalid);
    await expectLater(client.albumPage(limit: 501), invalid);
    final index = client.catalog;
    await Future.wait([index.loadAlbums(), index.loadAlbums()]);
    expect(index.albums.length, 98);
    expect(index.hasMore, isTrue);
    await expectLater(index.loadAlbums(next: true), invalid);
    expect(index.albums.length, 98);
    repeat = false;
    await index.loadAlbums(next: true);
    expect(index.hasMore, isFalse);
    expect(index.albums.length, 99);
    expect(index.albums.last.id, _album['id']);
    await index.loadAlbums(next: true);
    await index.loadAlbums();
    denied = true;
    await expectLater(index.loadAlbums(refresh: true), invalid);
    expect(index.albums.length, 99);
    expect(offsets, ['0', '100', '100', '0']);
  });

  test('艺术家索引去重，损坏的刷新响应不能把缓存当作空列表覆盖', () async {
    var count = 0;
    final client = _client((request) async {
      expect(request.url.path, '/music/rest/getArtists.view');
      count++;
      return _ok({
        'artists': {
          'index': count == 1
              ? [
                  {
                    'artist': [_artist],
                  },
                  {
                    'artist': [
                      _artist,
                      {'id': 2, 'name': '远方'},
                    ],
                  },
                ]
              : [
                  {
                    'artist': [
                      {'name': '无编号'},
                    ],
                  },
                ],
        },
      });
    });
    await client.catalog.loadArtists();
    await client.catalog.loadArtists();
    expect(client.catalog.artists.map((item) => item.name), ['听海的人', '远方']);
    await expectLater(client.catalog.loadArtists(refresh: true), invalid);
    expect(client.catalog.artists.length, 2);
    expect(count, 2);
  });

  test('详情必须与请求编号相符，正数计数缺少内容不视为空专辑', () async {
    var count = 0;
    final client = _client((request) async {
      count++;
      return _ok({
        'artist': {'id': 'ar/1', 'albumCount': 1},
        'album': _album,
      });
    });
    await expectLater(client.albumSongs('https://example.org/music'), invalid);
    await expectLater(client.artistAlbums(''), invalid);
    await expectLater(client.albumSongs('al&1'), invalid);
    await expectLater(client.albumSongs('other'), invalid);
    await expectLater(client.artistAlbums('ar/1'), invalid);
    expect(count, 3);
  });

  testWidgets('320×568 双倍字号从艺术家进入专辑，权限错误后重试，按碟号及音轨播放', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final methods = <String>[];
    var denied = true;
    final client = _client((request) async {
      final method = request.url.pathSegments.last;
      methods.add(method);
      switch (method) {
        case 'getArtists.view':
          return _ok({
            'artists': {
              'index': [
                {
                  'artist': [_artist],
                },
              ],
            },
          });
        case 'getArtist.view':
          expect(request.url.queryParameters['id'], 'ar/1');
          return _ok({
            'artist': {
              ..._artist,
              'album': [_album],
            },
          });
        case 'getAlbum.view':
          expect(request.url.queryParameters['id'], 'al&1');
          if (denied) return _ok(_denied);
          return _ok({
            'album': {..._album, 'song': _songs},
          });
        default:
          fail('意外的接口 $method');
      }
    });
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    final player = await _launch(tester, client, artists: true);
    await tap(find.text('听海的人'));
    await tap(find.text('归航'));
    expect(find.textContaining('权限'), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    expect(find.byType(SongRow), findsNothing);
    denied = false;
    await tap(find.text('重试'));
    await tap(find.text('播放全部 · 3 首'));
    expect(player.tracks.map((t) => t.title), ['朝阳', '午后', '暮色']);
    expect(player.tracks.every(client.owns), isTrue);
    expect(player.index, 0);
    await tap(find.text('午后'));
    expect(player.index, 1);
    await tap(find.byTooltip('返回专辑列表'));
    expect(find.text('归航'), findsOneWidget);
    await tap(find.byTooltip('返回艺术家列表'));
    expect(find.text('服务器艺术家'), findsOneWidget);
    expect(methods, [
      'getArtists.view',
      'getArtist.view',
      'getAlbum.view',
      'getAlbum.view',
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从专辑索引直接进入详情，返回后过期响应不能覆盖新详情', (tester) async {
    final lateResponse = Completer<http.Response>();
    final client = _client((request) async {
      if (request.url.path.endsWith('getAlbumList2.view')) {
        return _ok({
          'albumList2': {
            'album': [
              _album,
              {'id': 'other', 'name': '晨光'},
            ],
          },
        });
      }
      if (request.url.queryParameters['id'] == 'al&1') {
        return lateResponse.future;
      }
      return _ok({
        'album': {
          'id': 'other',
          'song': [_songs.last],
        },
      });
    });
    final player = await _launch(tester, client);
    await tester.tap(find.text('归航'));
    await tester.pump();
    await tester.tap(find.byTooltip('返回专辑列表'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('晨光'));
    await tester.pumpAndSettle();
    lateResponse.complete(
      _ok({
        'album': {..._album, 'song': _songs},
      }),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SongRow), findsOneWidget);
    await tester.tap(find.text('午后'));
    expect(player.tracks.single.title, '午后');
    expect(tester.takeException(), isNull);
  });
}
