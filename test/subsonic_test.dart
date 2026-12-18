import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/song_pages.dart';
import 'package:openm/core/subsonic.dart';
import 'package:openm/core/track.dart';

const _root = 'https://music.example';
const _user = '听众 & friends';
const _password = 'fixture-only';
const _row = {
  'id': 'abc/123&456',
  'title': '晨光',
  'artist': '小明',
  'album': '冬日',
  'duration': 123.5,
  'suffix': 'flac',
  'bitRate': 1080,
  'coverArt': 'album-5',
};

http.Response _reply([Map<String, Object?> fields = const {}]) =>
    http.Response.bytes(
      utf8.encode(
        jsonEncode({
          'subsonic-response': {'status': 'ok', 'version': '1.16.1', ...fields},
        }),
      ),
      200,
      headers: {'content-type': 'application/json'},
    );

SubsonicClient _client(
  MockClientHandler handler, {
  String root = _root,
  String user = _user,
  String password = _password,
}) => SubsonicClient(
  base: Uri.parse(root),
  username: user,
  password: password,
  client: () => MockClient(handler),
);

void main() {
  test(
    'coalesces requests and refuses repeating full pages without losing existing songs',
    () async {
      final offsets = <int>[];
      var refreshFails = false;
      final pages = SongPages(
        _client((request) async {
          final offset = int.parse(request.url.queryParameters['songOffset']!);
          offsets.add(offset);
          if (refreshFails) return http.Response('', 503);
          return _reply({
            'searchResult3': {
              'song': List.generate(100, (i) => {..._row, 'id': i}),
            },
          });
        }),
      );
      await Future.wait([pages.load(), pages.load()]);
      expect(offsets, [0]);
      expect(pages.songs, hasLength(100));
      await pages.load();
      expect(pages.error, contains('重复'));
      expect(pages.songs, hasLength(100));
      refreshFails = true;
      await pages.load(refresh: true);
      expect(pages.error, isNotNull);
      expect(pages.refreshFailed, isTrue);
      expect(pages.songs, hasLength(100));
      refreshFails = false;
      await pages.load(refresh: true);
      expect(pages.refreshFailed, isFalse);
      expect(pages.error, isNull);
      expect(offsets, [0, 100, 0, 0]);
    },
  );

  test(
    'temporary page failure retries at the same offset and exact multiples stop on an empty page',
    () async {
      final offsets = <int>[];
      final pages = SongPages(
        _client((request) async {
          final offset = int.parse(request.url.queryParameters['songOffset']!);
          offsets.add(offset);
          if (offsets.length == 2) return http.Response('', 503);
          return _reply({
            'searchResult3': {
              if (offset == 0)
                'song': List.generate(100, (i) => {..._row, 'id': i}),
            },
          });
        }),
      );
      await pages.load();
      await pages.load();
      expect(pages.error, isNotNull);
      expect(pages.hasMore, isTrue);
      await pages.load();
      expect(pages.error, isNull);
      expect(pages.hasMore, isFalse);
      await pages.load();
      expect(offsets, [0, 100, 100]);
      expect(pages.songs, hasLength(100));
    },
  );

  test(
    'all songs page using the raw row offset even after filtering',
    () async {
      final offsets = <String>[];
      final server = _client((request) async {
        expect(request.url.path, '/rest/search3.view');
        final params = request.url.queryParameters;
        expect(params['query'], '""');
        expect(params['artistCount'], '0');
        expect(params['albumCount'], '0');
        expect(params['songCount'], '4');
        expect(params.containsKey('musicFolderId'), isFalse);
        offsets.add(params['songOffset']!);
        return _reply({
          'searchResult3': {
            'song': offsets.length == 1
                ? [
                    _row,
                    _row,
                    {'isVideo': true},
                    {'isDir': true},
                  ]
                : [
                    {..._row, 'id': 'next'},
                  ],
          },
        });
      });
      final first = await server.songPage(limit: 4);
      expect(first.songs.single.title, '晨光');
      expect(first.hasMore, isTrue);
      expect(first.nextOffset, 4);
      final last = await server.songPage(limit: 4, offset: first.nextOffset);
      expect(last.songs.single.id, endsWith(':next'));
      expect(last.hasMore, isFalse);
      expect(last.nextOffset, 5);
      expect(offsets, ['0', '4']);
    },
  );

  test(
    'search pages support keyword, nonzero offset and no local 100-song cap',
    () async {
      final server = _client((request) async {
        final params = request.url.queryParameters;
        expect(params['query'], '晨光 & 太阳');
        expect(params['songCount'], '150');
        expect(params['songOffset'], '150');
        return _reply({
          'searchResult3': {
            'song': List.generate(132, (i) => {..._row, 'id': i + 150}),
          },
        });
      });
      final page = await server.songPage(
        query: ' 晨光 & 太阳 ',
        limit: 150,
        offset: 150,
      );
      expect(page.songs, hasLength(132));
      expect(page.songs.last.id, endsWith(':281'));
      expect(page.nextOffset, 282);
      expect(page.hasMore, isFalse);
    },
  );

  test(
    'server playlists use the authenticated account, preserve order and repeated entries',
    () async {
      const id = '风景 & 12/+';
      final calls = <String>[];
      final server = _client((request) async {
        final uri = request.url;
        calls.add(uri.path);
        expect(request.method, 'GET');
        expect(request.followRedirects, isFalse);
        expect(uri.queryParameters['u'], _user);
        expect(uri.queryParameters.containsKey('username'), isFalse);
        expect(uri.queryParameters.containsKey('p'), isFalse);
        if (uri.path.endsWith('/getPlaylists.view')) {
          return _reply({
            'playlists': {
              'playlist': [
                {'id': id, 'name': '晨间', 'owner': '听众', 'songCount': '3'},
                {'id': id, 'name': '重复'},
                {'id': 2, 'name': '共享歌单'},
                {'id': 'https://example.com/', 'name': '非法'},
              ],
            },
          });
        }
        expect(uri.queryParameters['id'], id);
        return _reply({
          'playlist': {
            'id': id,
            'entry': [
              _row,
              {
                ..._row,
                'id': '2',
                'title': '夜晚',
                'track': '07',
                'discNumber': 2,
                'created': '2024-09-10T10:20:00Z',
              },
              _row,
            ],
          },
        });
      }, root: '$_root/library/rest/');
      final lists = await server.playlists();
      expect(lists.map((p) => p.name), ['晨间', '共享歌单']);
      expect(lists.first.owner, '听众');
      expect(lists.first.songCount, 3);
      expect(lists.last.id, '2');
      expect(lists.last.songCount, isNull);
      final entries = await server.playlistSongs(lists.first.id);
      expect(entries.map((t) => t.title), ['晨光', '夜晚', '晨光']);
      expect(entries.map((t) => t.trackNumber), [null, 7, null]);
      expect(entries[1].discNumber, 2);
      expect(entries[1].playlistAddedAt, isNull);
      expect(entries.first.key, entries.last.key);
      expect(entries.every(server.owns), isTrue);
      expect(calls, [
        '/library/rest/getPlaylists.view',
        '/library/rest/getPlaylist.view',
      ]);
      expect(
        (await server.resolve(entries.last)).uri.queryParameters['id'],
        _row['id'],
      );
    },
  );

  test('playlist timestamps belong to individual entries, not songs', () async {
    const first = {..._row, 'playlistAddedAt': '2024-02-29T20:30:00+08:00'};
    final server = _client(
      (_) async => _reply({
        'playlist': {
          'entry': [
            first,
            {..._row, 'playlistAddedAt': '2024-03-01T12:00:00Z'},
            {..._row, 'playlistAddedAt': '2024-02-30T12:00:00Z'},
            {..._row, 'playlistAddedAt': '2024-02-28T25:00:00Z'},
            {..._row, 'playlistAddedAt': 123},
          ],
        },
        'searchResult3': {
          'song': [first],
        },
      }),
    );
    final songs = await server.playlistSongs('123');
    expect(songs.map((song) => song.playlistAddedAt), [
      DateTime.utc(2024, 2, 29, 12, 30),
      DateTime.utc(2024, 3, 1, 12),
      null,
      null,
      null,
    ]);
    expect((await server.songPage()).songs.single.playlistAddedAt, isNull);
  });

  test(
    'unpaged playlist over 1 MiB remains complete after background parsing',
    () async {
      final server = _client((request) async {
        final row = {..._row, 'comment': 'a' * 1024};
        final response = _reply({
          'playlist': {
            'entry': List.generate(1024, (i) => {...row, 'id': i}),
          },
        });
        expect(response.bodyBytes.length, greaterThan(1024 * 1024));
        return response;
      });
      final tracks = await server.playlistSongs('123');
      expect(tracks, hasLength(1024));
      expect(tracks.last.id, endsWith(':1023'));
      expect(tracks.last.artworkId, 'album-5');
    },
  );

  test(
    'omitted nested arrays are empty, malformed or denied replies are not',
    () async {
      var fields = <String, Object?>{
        'searchResult3': {},
        'playlists': {},
        'playlist': {'songCount': 0},
      };
      final server = _client((request) async => _reply(fields));
      final page = await server.songPage(offset: 100);
      expect(page.songs, isEmpty);
      expect(page.hasMore, isFalse);
      expect(page.nextOffset, 100);
      expect(await server.playlists(), isEmpty);
      expect(await server.playlistSongs('123'), isEmpty);
      final rejected = throwsA(
        isA<MusicError>().having(
          (e) => e.message,
          'redacted',
          isNot(contains('private')),
        ),
      );
      for (final invalid in <Map<String, Object?>>[
        {},
        {
          'searchResult3': {'song': 'bad'},
          'playlists': {'playlist': {}},
          'playlist': {'entry': {}},
        },
        {
          'status': 'failed',
          'error': {'code': 50, 'message': 'private'},
        },
      ]) {
        fields = invalid;
        await expectLater(server.songPage(), rejected);
        await expectLater(server.playlists(), rejected);
        await expectLater(server.playlistSongs('123'), rejected);
      }
      fields = {
        'playlist': {
          'id': 'other',
          'entry': [_row],
        },
      };
      await expectLater(server.playlistSongs('123'), rejected);
      fields = {
        'playlist': {'songCount': 1},
      };
      await expectLater(server.playlistSongs('123'), rejected);
    },
  );

  test(
    'invalid paging parameters and playlist IDs do not contact the server',
    () async {
      final server = _client((_) async => fail('unexpected request'));
      await expectLater(
        server.songPage(offset: -1),
        throwsA(isA<MusicError>()),
      );
      await expectLater(server.songPage(limit: 0), throwsA(isA<MusicError>()));
      for (final id in ['', 'https://untrusted.example/', 'bad\nid']) {
        await expectLater(server.playlistSongs(id), throwsA(isA<MusicError>()));
      }
    },
  );

  test(
    'closing a session invalidates old tracks, pending and later reads',
    () async {
      final started = Completer<void>();
      final pending = Completer<http.Response>();
      var count = 0;
      final server = _client((request) async {
        if (++count == 1) {
          return _reply({
            'searchResult3': {
              'song': [_row],
            },
          });
        }
        started.complete();
        return pending.future;
      });
      final track = (await server.songPage()).songs.single;
      final next = server.playlists();
      await started.future;
      server.close();
      server.close();
      pending.complete(_reply({'playlists': {}}));
      await expectLater(next, throwsA(isA<MusicError>()));
      await expectLater(server.songPage(), throwsA(isA<MusicError>()));
      await expectLater(
        server.playlistSongs('123'),
        throwsA(isA<MusicError>()),
      );
      expect(server.owns(track), isFalse);
      await expectLater(server.resolve(track), throwsA(isA<MusicError>()));
      expect(count, 2);
    },
  );

  test(
    'Navidrome subpath, token authentication, browsing, playback, lyrics and art',
    () async {
      final salts = <String>{};
      void checkAuth(Uri uri) {
        expect(uri.origin, _root);
        expect(uri.path, startsWith('/music/rest/'));
        expect(uri.path, endsWith('.view'));
        expect(uri.toString(), isNot(contains(_password)));
        final params = uri.queryParameters;
        expect(params.containsKey('p'), isFalse);
        expect(params['u'], _user);
        expect(params['f'], 'json');
        expect(params['v'], '1.13.0');
        final salt = params['s']!;
        expect(salt, isNotEmpty);
        expect(salts.add(salt), isTrue);
        expect(
          params['t'],
          md5.convert(utf8.encode('$_password$salt')).toString(),
        );
      }

      final server = _client((request) async {
        checkAuth(request.url);
        expect(request.followRedirects, isFalse);
        final params = request.url.queryParameters;
        switch (request.url.pathSegments.last) {
          case 'ping.view':
            return _reply();
          case 'getRandomSongs.view':
            expect(params['size'], '30');
            return _reply({
              'randomSongs': {
                'song': [_row],
              },
            });
          case 'search3.view':
            expect(params['query'], '晨光 & 太阳');
            expect(params['songCount'], '100');
            return _reply({
              'searchResult3': {
                'song': [
                  _row,
                  _row,
                  {'title': '视频', 'id': 12, 'isVideo': true},
                  {'title': '目录', 'id': 13, 'isDir': true},
                  {'title': '无效', 'id': 'https://cdn.example/signed'},
                ],
              },
            });
          case 'getCoverArt.view':
            expect(params['id'], 'album-5');
            return http.Response.bytes(
              [1, 2],
              200,
              headers: {'content-type': 'image/jpeg'},
            );
          case 'getLyrics.view':
            expect(params['artist'], '小明');
            expect(params['title'], '晨光');
            return _reply({
              'lyrics': {'value': '[00:01]小明'},
            });
          default:
            fail('unexpected method');
        }
      }, root: '$_root/music/rest/');
      final gateway = Gateway(() => server.base.toString(), server: server);
      await server.ping();
      final song = (await server.randomSongs()).single;
      final match = (await gateway.search(
        MusicSource.subsonic,
        ' 晨光 & 太阳 ',
      )).single;
      expect(match.key, song.key);
      expect(song.id, endsWith(':abc/123&456'));
      expect(song.id, isNot(contains(_user)));
      expect(song.artist, '小明');
      expect(song.audioDetails, 'FLAC  ·  1080 kbps');
      expect(song.album, '冬日');
      expect(song.duration?.inMilliseconds, 123500);
      expect(await gateway.artwork(song), [1, 2]);
      expect(await gateway.lyrics(song), '[00:01]小明');
      for (var i = 0; i < 2; i++) {
        final playable = await gateway.resolve(song);
        checkAuth(playable.uri);
        expect(playable.uri.path, '/music/rest/stream.view');
        expect(playable.uri.queryParameters['id'], _row['id']);
        expect(playable.duration, song.duration);
      }
      expect(salts, hasLength(7));
    },
  );

  test(
    'scoped track IDs survive password changes but not a different user or server',
    () async {
      final owner = _client((request) async {
        expect(request.url.path, '/rest/search3.view');
        return _reply({
          'searchResult3': {
            'song': [_row],
          },
        });
      });
      final song = (await owner.search('晨光')).single;
      Future<http.Response> unexpected(http.Request request) =>
          fail('unexpected API call');
      final reconnected = _client(
        unexpected,
        root: '$_root/rest/',
        password: 'updated',
      );
      expect(reconnected.owns(song), isTrue);
      for (final other in [
        _client(unexpected, user: 'other'),
        _client(unexpected, root: 'https://other.example/'),
        _client(unexpected, root: '$_root/other/'),
      ]) {
        expect(other.owns(song), isFalse);
        await expectLater(other.resolve(song), throwsA(isA<MusicError>()));
        expect(await other.artwork(song), isNull);
        expect(await other.lyrics(song), isNull);
      }
    },
  );

  test(
    'ping requires an actual Subsonic success, never exposing server details',
    () async {
      for (final response in [
        _reply({
          'status': 'failed',
          'error': {'code': 40, 'message': 'private'},
        }),
        _reply({
          'status': 'failed',
          'error': {'code': 41, 'message': 'private'},
        }),
        http.Response('private', 401),
        http.Response('private', 403),
        http.Response(
          'private',
          302,
          headers: {'location': 'https://other.example/'},
        ),
        http.Response('<html>private</html>', 200),
        http.Response('{"status":"ok"}', 200),
        http.Response(' ' * (1024 * 1024 + 1), 200),
        null,
      ]) {
        var calls = 0;
        final server = _client((request) async {
          calls++;
          if (response == null) {
            throw http.ClientException('private', request.url);
          }
          return response;
        });
        await expectLater(
          server.ping(),
          throwsA(
            isA<MusicError>().having(
              (error) => error.message,
              'message',
              allOf(isNot(contains('private')), isNot(contains('t='))),
            ),
          ),
        );
        expect(calls, 1);
      }
    },
  );

  test(
    'invalid addresses and missing credentials are rejected before network access',
    () {
      Future<http.Response> unexpected(http.Request request) =>
          fail('unexpected API call');
      for (final root in [
        'http://music.example',
        'https://user@music.example',
        '$_root?key=private',
        '$_root#fragment',
        '$_root:0',
      ]) {
        expect(
          () => _client(unexpected, root: root),
          throwsA(isA<MusicError>()),
        );
      }
      expect(() => _client(unexpected, user: ' '), throwsA(isA<MusicError>()));
      expect(
        () => _client(unexpected, password: ''),
        throwsA(isA<MusicError>()),
      );
    },
  );
}
