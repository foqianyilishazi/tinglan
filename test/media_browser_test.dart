import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/lyrics.dart';
import 'package:openm/core/media_browser.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/track.dart';

const _item = {
  'Id': '553',
  'Type': 'Audio',
  'Name': '迷雾',
  'Album': '云海',
  'Artists': ['小明', '小溪'],
  'RunTimeTicks': 1234560000,
  'AlbumId': '567',
};
const _session = {
  'User': {'Id': 'u1'},
  'AccessToken': 'fixture-only',
};
http.Response _json(Object data) => http.Response.bytes(
  utf8.encode(jsonEncode(data)),
  200,
  headers: {'content-type': 'application/json'},
);

MediaBrowserClient _client(
  ServiceKind kind,
  MockClientHandler handler, {
  String base = 'https://test.example/music/',
  String password = '密码&1',
}) => MediaBrowserClient(
  kind: kind,
  base: Uri.parse(base),
  username: '  听众  ',
  password: password,
  client: () => MockClient(handler),
);

void main() {
  for (final kind in [ServiceKind.jellyfin, ServiceKind.emby]) {
    test(
      '${kind.label}: page the whole library and searches by raw server offsets',
      () async {
        final offsets = <String>[];
        final client = _client(kind, (request) async {
          if (request.method == 'POST') return _json(_session);
          final query = request.url.queryParameters;
          expect(query['IncludeItemTypes'], 'Audio');
          expect(query['Limit'], '4');
          offsets.add(query['StartIndex']!);
          if (query['SearchTerm'] != null) {
            expect(query['SearchTerm'], '风 & 雨');
            return _json({
              'Items': [_item],
              'TotalRecordCount': 10,
            });
          }
          expect(query['SortBy'], 'SortName');
          return _json({
            'TotalRecordCount': 4,
            'Items': query['StartIndex'] == '0'
                ? [
                    _item,
                    _item,
                    {..._item, 'Type': 'Video'},
                  ]
                : [
                    {..._item, 'Id': '554'},
                  ],
          });
        });
        await client.ping();
        final first = await client.songPage(limit: 4);
        expect(first.songs.single.id, endsWith(':553'));
        expect(first.nextOffset, 3);
        expect(first.hasMore, isTrue);
        final last = await client.songPage(offset: first.nextOffset, limit: 4);
        expect(last.songs.single.id, endsWith(':554'));
        expect(last.hasMore, isFalse);
        final result = await client.songPage(
          offset: 9,
          limit: 4,
          query: ' 风 & 雨 ',
        );
        expect(result.nextOffset, 10);
        expect(result.hasMore, isFalse);
        await expectLater(
          client.songPage(offset: -1),
          throwsA(isA<MusicError>()),
        );
        expect(offsets, ['0', '3', '9']);
      },
    );

    test(
      '${kind.label}: list visible audio playlists and preserve ordered duplicate tracks',
      () async {
        final emby = kind == ServiceKind.emby;
        final root = emby ? '/music/emby' : '/music';
        final client = _client(kind, (request) async {
          if (request.method == 'POST') return _json(_session);
          final path = request.url.path;
          final query = request.url.queryParameters;
          expect(request.url.toString(), isNot(contains('fixture-only')));
          expect(
            request.headers[emby ? 'X-Emby-Token' : 'Authorization'],
            contains('fixture-only'),
          );
          expect(query['Limit'], '100');
          if (path == (emby ? '$root/Users/u1/Items' : '$root/Items')) {
            expect(query['IncludeItemTypes'], 'Playlist');
            expect(query['Fields'], contains('ChildCount'));
            return _json({
              'TotalRecordCount': 2,
              'Items': [
                if (query['StartIndex'] == '0')
                  {'Id': '18', 'Name': '跳过视频', 'MediaType': 'Video'}
                else
                  {
                    'Id': '19',
                    'Type': 'Playlist',
                    'Name': '夜游',
                    'MediaType': 'Audio',
                    'ChildCount': 3,
                  },
              ],
            });
          }
          expect(query['UserId'], 'u1');
          expect(query.containsKey('SortBy'), isFalse);
          if (path == '$root/Playlists/20/Items') return http.Response('', 403);
          expect(path, '$root/Playlists/19/Items');
          return _json({
            'TotalRecordCount': 3,
            'Items': query['StartIndex'] == '0'
                ? [
                    {..._item, 'PlaylistItemId': 'a'},
                    {
                      ..._item,
                      'Id': '554',
                      'Name': '潮汐',
                      'PlaylistItemId': 'b',
                      'IndexNumber': 12,
                      'ParentIndexNumber': 2,
                      'DateCreated': '2024-09-10T10:20:00Z',
                    },
                  ]
                : [
                    {..._item, 'PlaylistItemId': 'c'},
                  ],
          });
        });
        await client.ping();
        final list = (await client.playlists()).single;
        expect((list.id, list.name, list.songCount), ('19', '夜游', 3));
        final songs = await client.playlistSongs(list.id);
        expect(songs.map((song) => song.title), ['迷雾', '潮汐', '迷雾']);
        expect(songs.map((song) => song.trackNumber), [null, 12, null]);
        expect(songs[1].discNumber, 2);
        expect(songs[1].playlistAddedAt, isNull);
        expect(songs.first.key, songs.last.key);
        expect(
          (await client.resolve(songs.last)).uri.path,
          '$root/Audio/553/stream',
        );
        await expectLater(
          client.playlistSongs('../bad'),
          throwsA(isA<MusicError>()),
        );
        await expectLater(
          client.playlistSongs('20'),
          throwsA(isA<MusicError>()),
        );
      },
    );

    test(
      '${kind.label}: detect ignored playlist pagination without discarding valid repeats',
      () async {
        final client = _client(kind, (request) async {
          if (request.method == 'POST') return _json(_session);
          return _json({'Items': List.filled(100, _item)});
        });
        await client.ping();
        await expectLater(
          client.playlistSongs('3'),
          throwsA(isA<MusicError>()),
        );
      },
    );

    test(
      '${kind.label}: login, random, search, cover and direct audio with scoped headers',
      () async {
        final emby = kind == ServiceKind.emby;
        final path = emby ? '/music/emby' : '/music';
        var calls = 0;
        final client = _client(kind, (request) async {
          calls++;
          expect(request.followRedirects, isFalse);
          expect(request.url.origin, 'https://test.example');
          expect(request.url.toString(), isNot(contains('fixture-only')));
          final auth =
              request.headers[emby ? 'X-Emby-Authorization' : 'Authorization']!;
          expect(auth, startsWith(emby ? 'Emby ' : 'MediaBrowser '));
          expect(auth, contains('DeviceId="'));
          final url = request.url;
          if (calls == 1) {
            expect(request.method, 'POST');
            expect(url.path, '$path/Users/AuthenticateByName');
            expect(url.hasQuery, isFalse);
            expect(auth, isNot(contains('Token=')));
            expect(jsonDecode(utf8.decode(request.bodyBytes)), {
              'Username': '听众',
              'Pw': '密码&1',
            });
            return _json(_session);
          }
          expect(request.method, 'GET');
          if (emby) {
            expect(request.headers['X-Emby-Token'], _session['AccessToken']);
          } else {
            expect(auth, contains('Token="fixture-only"'));
          }
          if (url.path == '$path/Items/567/Images/Primary') {
            return http.Response.bytes(
              [1, 2, 3],
              200,
              headers: {'content-type': 'image/jpeg'},
            );
          }
          expect(url.path, emby ? '$path/Users/u1/Items' : '$path/Items');
          final query = url.queryParameters;
          if (!emby) expect(query['UserId'], 'u1');
          expect(query['Recursive'], 'true');
          expect(query['IncludeItemTypes'], 'Audio');
          if (calls == 2) {
            expect(query['SortBy'], 'Random');
            expect(query.containsKey('SearchTerm'), isFalse);
          } else {
            expect(query['SearchTerm'], '风&雨');
            expect(query.containsKey('SortBy'), isFalse);
          }
          return _json({
            'Items': [
              _item,
              _item,
              {..._item, 'Id': '../x'},
              {..._item, 'Id': 'https://invalid.example/foo'},
              {..._item, 'Id': 'movie', 'Type': 'Movie'},
            ],
          });
        });
        await client.ping();
        await client.ping();
        expect(calls, 1);
        expect(await client.search('    '), isEmpty);
        final song = (await client.randomSongs()).single;
        expect((await client.search(' 风&雨 ')).single.key, song.key);
        expect(song.artist, '小明 / 小溪');
        expect(song.title, '迷雾');
        expect(song.album, '云海');
        expect(song.duration, const Duration(milliseconds: 123456));
        expect(song.source, kind.serverSource);
        expect(song.path, isNull);
        expect(song.id, endsWith(':553'));
        expect(song.id, isNot(contains('u1')));
        expect(song.id, isNot(contains('fixture-only')));
        expect(await client.artwork(song), [1, 2, 3]);
        final playable = await client.resolve(song);
        expect(playable.uri.path, '$path/Audio/553/stream');
        expect(playable.uri.queryParameters, {'Static': 'true'});
        expect(playable.duration, song.duration);
        expect(
          client
              .streamHeaders(song)
              .values
              .any((v) => v.contains('fixture-only')),
          isTrue,
        );
        expect(calls, 4);
      },
    );
  }

  test(
    'Jellyfin plain and timed lyrics retain tick precision; missing lyrics are optional',
    () async {
      final lyrics = [
        {'Text': '第一句', 'Start': 0},
        {'Text': '第二句', 'Start': 627890000},
      ];
      final responses = [
        _json({'Lyrics': lyrics}),
        _json({
          'Tracks': [
            {'Type': 'Main', 'Lines': lyrics},
          ],
        }),
        _json({
          'Lyrics': [
            {'Text': '未同步歌词'},
          ],
        }),
        http.Response('', 404),
      ];
      final client = _client(ServiceKind.jellyfin, (request) async {
        if (request.method == 'POST') return _json(_session);
        if (request.url.path == '/Items') {
          return _json({
            'Items': [_item],
          });
        }
        expect(request.url.path, '/Audio/553/Lyrics');
        return responses.removeAt(0);
      }, base: 'https://test.example');
      await client.ping();
      final track = (await client.randomSongs()).single;
      for (var i = 0; i < 2; i++) {
        final lyric = Lyrics.parse((await client.lyrics(track))!);
        expect(lyric.lines.last.at, const Duration(milliseconds: 62789));
      }
      expect(await client.lyrics(track), '未同步歌词');
      expect(await client.lyrics(track), isNull);
    },
  );

  test(
    'Emby accepts empty password and existing /emby suffix; tracks cannot move between users or hosts',
    () async {
      Future<MediaBrowserClient> connect(String base, String userId) async {
        final other = _client(
          ServiceKind.emby,
          (request) async {
            if (request.method == 'POST') {
              expect(request.url.path, '/emby/Users/AuthenticateByName');
              expect(jsonDecode(utf8.decode(request.bodyBytes))['Pw'], '');
              return _json({
                ..._session,
                'User': {'Id': userId},
              });
            }
            return _json({
              'Items': [_item],
            });
          },
          base: base,
          password: '',
        );
        await other.ping();
        return other;
      }

      final first = await connect('https://a.example/emby/', 'one');
      final track = (await first.randomSongs()).single;
      expect((await connect('https://a.example', 'one')).owns(track), isTrue);
      for (final other in [
        await connect('https://a.example', 'two'),
        await connect('https://b.example', 'one'),
      ]) {
        expect(other.owns(track), isFalse);
        expect(() => other.streamHeaders(track), throwsA(isA<MusicError>()));
        await expectLater(other.resolve(track), throwsA(isA<MusicError>()));
        expect(await other.artwork(track), isNull);
      }
    },
  );

  test(
    'Login rejects redirects, invalid sessions and credential-bearing errors',
    () async {
      for (final response in [
        http.Response('private', 401),
        http.Response(
          'private',
          302,
          headers: {'location': 'https://invalid.example'},
        ),
        http.Response('<html>private</html>', 200),
        _json({'AccessToken': 'private'}),
        _json({..._session, 'AccessToken': 'private\r\nX-Injected: hi'}),
        _json({
          ..._session,
          'User': {'Id': '../other'},
        }),
      ]) {
        var count = 0;
        final client = _client(ServiceKind.jellyfin, (request) async {
          count++;
          expect(request.followRedirects, isFalse);
          return response;
        });
        await expectLater(
          client.ping(),
          throwsA(
            isA<MusicError>().having(
              (e) => e.message,
              'error',
              isNot(contains('private')),
            ),
          ),
        );
        expect(count, 1);
      }
      for (final endpoint in [
        'http://test.example',
        'https://user@test.example',
        'https://test.example/web/index.html',
        'https://test.example/?x=y',
      ]) {
        expect(
          () => _client(
            ServiceKind.emby,
            (_) async => fail('Unexpected network'),
            base: endpoint,
          ),
          throwsA(isA<MusicError>()),
        );
      }
    },
  );
}
