import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/audio_station.dart';
import 'package:openm/core/track.dart';

const _base = 'https://music.example:5001/nas/';
final _discovery = {
  'SYNO.API.Auth': {'maxVersion': 7, 'minVersion': 3, 'path': 'entry.cgi'},
  for (final api in ['Song', 'Search', 'Cover', 'Stream', 'Lyrics'])
    'SYNO.AudioStation.$api': {
      'path': 'AudioStation/${api.toLowerCase()}.cgi',
      'minVersion': 1,
      'maxVersion': 9,
    },
};
const _song = {
  'id': 'music_345',
  'title': '海边',
  'path': '/private/home/song.mp3',
  'additional': {
    'song_tag': {'artist': '小明', 'album': '细雨', 'disc': 2},
    'song_audio': {'duration': 215.5},
  },
};

AudioStationClient _client(
  MockClientHandler handler, {
  String base = _base,
  String user = '用户',
}) => AudioStationClient(
  base: Uri.parse(base),
  username: user,
  password: 'sample+&',
  otp: '123456',
  client: () => MockClient(handler),
);

http.Response _json(Object? data, {int? code}) => http.Response.bytes(
  utf8.encode(
    jsonEncode(
      code == null
          ? {'success': true, 'data': data}
          : {
              'success': false,
              'error': {'code': code, 'message': 'private'},
            },
    ),
  ),
  200,
);

Future<AudioStationClient> _library(MockClientHandler respond) async {
  final client = _client((request) async {
    final query = request.url.queryParameters;
    if (query['api'] == 'SYNO.API.Info') {
      expect(query['query'], contains('SYNO.AudioStation.Playlist'));
      return _json({
        ..._discovery,
        'SYNO.AudioStation.Playlist': {
          'path': 'AudioStation/playlist.cgi',
          'maxVersion': 3,
        },
      });
    }
    if (query['api'] == 'SYNO.API.Auth') {
      return _json({'sid': 'session-value', 'synotoken': 'anti-csrf'});
    }
    expect(request.headers['cookie'], 'id=session-value');
    expect(request.headers['x-syno-token'], 'anti-csrf');
    expect(query['library'], 'all');
    if (query['sort_by'] == 'random') {
      return _json({
        'songs': [_song],
      });
    }
    return respond(request);
  });
  await client.ping();
  return client;
}

void main() {
  test('page offsets use raw DSM rows and search respects songTotal', () async {
    final client = await _library((request) async {
      final query = request.url.queryParameters;
      expect(query['method'], 'list');
      expect(query['sort_by'], 'title');
      expect(query['sort_direction'], 'ASC');
      expect(query['limit'], '100');
      if (query['api'] == 'SYNO.AudioStation.Search') {
        expect(query['keyword'], '海 & 雨');
        expect(query['offset'], '3');
        return _json({
          'songTotal': 4,
          'artistTotal': 99,
          'songs': [_song],
        });
      }
      expect(query['api'], 'SYNO.AudioStation.Song');
      expect(query.containsKey('keyword'), isFalse);
      return _json({
        'offset': query['offset'],
        'total': 4,
        'songs': query['offset'] == '0'
            ? [
                _song,
                _song,
                {'title': '缺 ID'},
              ]
            : [
                {..._song, 'id': 'music_2'},
              ],
      });
    });
    final first = await client.songPage();
    expect(first.songs, hasLength(1));
    expect(first.nextOffset, 3);
    expect(first.hasMore, isTrue);
    final last = await client.songPage(offset: first.nextOffset);
    expect(last.songs.single.id, endsWith(':music_2'));
    expect(last.hasMore, isFalse);
    final results = await client.songPage(offset: 3, query: ' 海 & 雨 ');
    expect(results.hasMore, isFalse);
    expect(results.nextOffset, 4);
    await expectLater(client.songPage(limit: 0), throwsA(isA<MusicError>()));
    await expectLater(client.songPage(offset: -1), throwsA(isA<MusicError>()));
  });

  test(
    'DSM playlists page metadata and nested songs in original order',
    () async {
      const id = 'playlist_personal_smart/慢 & 轻';
      final requests = <String>[];
      final client = await _library((request) async {
        final query = request.url.queryParameters;
        expect(request.url.path, endsWith('/AudioStation/playlist.cgi'));
        expect(query['api'], 'SYNO.AudioStation.Playlist');
        expect(query['version'], '2');
        final offset = int.parse(query['offset']!);
        requests.add('${query['method']}:$offset');
        if (query['method'] == 'list') {
          return _json({
            'total': 2,
            'offset': offset,
            'playlists': [
              if (offset == 0)
                {'id': id, 'name': '慢 & 轻'}
              else
                {'id': 'playlist_shared_normal/10', 'name': '共享'},
            ],
          });
        }
        expect(query['id'], id);
        expect(query['additional'], 'songs_song_tag,songs_song_audio');
        return _json({
          'playlists': [
            {
              'id': id,
              'additional': {
                'songs_total': 3,
                'songs_offset': offset,
                'songs': offset == 0
                    ? [_song, _song]
                    : [
                        {
                          'title': '雨',
                          'id': 'music_9',
                          'additional': {
                            'song_tag': {'track': 9, 'disc': 0},
                          },
                        },
                      ],
              },
            },
          ],
        });
      });
      final lists = await client.playlists();
      expect(lists.map((list) => list.name), ['慢 & 轻', '共享']);
      final songs = await client.playlistSongs(lists.first.id);
      expect(songs.map((song) => song.title), ['海边', '海边', '雨']);
      expect(songs.map((song) => song.trackNumber), [null, null, 9]);
      expect(songs.map((song) => song.discNumber), [2, 2, null]);
      expect(songs.every(client.owns), isTrue);
      expect(requests, ['list:0', 'list:1', 'getinfo:0', 'getinfo:2']);
    },
  );

  test('DSM rejects wrong playlist IDs and repeated page offsets', () async {
    var calls = 0;
    final client = await _library((request) async {
      calls++;
      return _json({
        'playlists': [
          {
            'id': 'playlist_personal_normal/19',
            'additional': {
              'songs_offset': 0,
              'songs_total': 2,
              'songs': [_song],
            },
          },
        ],
      });
    });
    await expectLater(
      client.playlistSongs('other'),
      throwsA(isA<MusicError>()),
    );
    await expectLater(
      client.playlistSongs('playlist_personal_normal/19'),
      throwsA(isA<MusicError>()),
    );
    expect(calls, 3);
  });

  test(
    'cancel during DSM discovery prevents the password and OTP POST',
    () async {
      final started = Completer<void>();
      final pending = Completer<http.Response>();
      final client = _client((request) async {
        expect(request.method, 'GET');
        expect(request.body, isEmpty);
        started.complete();
        return pending.future;
      });
      final probe = client.ping();
      await started.future;
      client.close();
      pending.complete(_json(_discovery));
      await expectLater(probe, throwsA(isA<MusicError>()));
    },
  );

  test(
    'legacy DSM retries only API discovery and never retries login',
    () async {
      for (final code in [102, 103, 104, 105]) {
        final paths = <String>[];
        final client = _client((request) async {
          paths.add(request.url.pathSegments.last);
          if (request.method == 'POST') {
            expect(request.url.queryParameters['api'], 'SYNO.API.Auth');
            return _json(null, code: 103);
          }
          expect(request.body, isEmpty);
          expect(request.headers['cookie'], isNull);
          return paths.length == 1
              ? _json(null, code: code)
              : _json(_discovery);
        });
        await expectLater(client.ping(), throwsA(isA<MusicError>()));
        expect(
          paths,
          code == 105 ? ['entry.cgi'] : ['entry.cgi', 'query.cgi', 'entry.cgi'],
        );
      }
    },
  );

  test(
    'DSM discovers APIs under proxy path and verifies library before playing',
    () async {
      var songCalls = 0;
      final client = _client((request) async {
        expect(request.followRedirects, isFalse);
        expect(request.url.path, startsWith('/nas/webapi/'));
        expect(request.url.toString(), isNot(contains('session-value')));
        expect(request.url.toString(), isNot(contains('anti-csrf')));
        expect(request.url.queryParameters.containsKey('passwd'), isFalse);
        final query = request.url.queryParameters;
        if (query['api'] == 'SYNO.API.Info') {
          expect(request.headers['cookie'], isNull);
          expect(query['query'], contains('SYNO.AudioStation.Stream'));
          return _json(_discovery);
        }
        if (query['api'] == 'SYNO.API.Auth') {
          expect(request.url.path, '/nas/webapi/entry.cgi');
          expect(request.method, 'POST');
          expect(query['version'], '6');
          expect(query['method'], 'login');
          expect(request.bodyFields['otp_code'], '123456');
          expect(request.bodyFields['passwd'], 'sample+&');
          expect(request.bodyFields['account'], '用户');
          expect(request.bodyFields['session'], 'AudioStation');
          return _json({'sid': 'session-value', 'synotoken': 'anti-csrf'});
        }
        expect(request.headers['cookie'], 'id=session-value');
        expect(request.headers['x-syno-token'], 'anti-csrf');
        switch (query['api']) {
          case 'SYNO.AudioStation.Song':
            songCalls++;
            expect(query['version'], '3');
            expect(query['sort_by'], 'random');
            expect(request.url.path, endsWith('/AudioStation/song.cgi'));
            return _json({
              'songs': [
                _song,
                _song,
                {'title': '无效'},
              ],
            });
          case 'SYNO.AudioStation.Search':
            expect(query['method'], 'list');
            expect(query['keyword'], '雨 & 海');
            expect(query['version'], '1');
            return _json({
              'songs': [_song],
            });
          case 'SYNO.AudioStation.Cover':
            expect(query['id'], 'music_345');
            expect(query['method'], 'getsongcover');
            return http.Response.bytes(
              [1, 2, 3],
              200,
              headers: {'content-type': 'image/png'},
            );
          case 'SYNO.AudioStation.Lyrics':
            expect(query['id'], 'music_345');
            expect(query['method'], 'getlyrics');
            return _json({'lyrics': '[00:01]窗外'});
          default:
            throw StateError('Unexpected API');
        }
      }, base: '${_base}webapi/');
      await client.ping();
      expect(songCalls, 1);
      expect(await client.playlists(), isEmpty);
      final track = (await client.randomSongs()).single;
      expect(songCalls, 1);
      expect(track.source, MusicSource.audioStation);
      expect(track.id, endsWith(':music_345'));
      expect(track.id, isNot(contains('用户')));
      expect(track.path, isNull);
      expect(track.duration, const Duration(milliseconds: 215500));
      expect(track.album, '细雨');
      expect(track.artist, '小明');
      expect((await client.search(' 雨 & 海 ')).single.id, track.id);
      expect(await client.lyrics(track), '[00:01]窗外');
      expect(await client.artwork(track), [1, 2, 3]);
      final media = await client.resolve(track);
      expect(media.uri.path, '/nas/webapi/AudioStation/stream.cgi');
      expect(media.uri.queryParameters, {
        'api': 'SYNO.AudioStation.Stream',
        'version': '2',
        'method': 'stream',
        'id': 'music_345',
      });
      expect(client.streamHeaders(track)['Cookie'], 'id=session-value');
      await client.randomSongs();
      expect(songCalls, 2);
      final other = _client(
        (_) async => fail('cross-account request'),
        user: 'other',
      );
      expect(other.owns(track), isFalse);
      await expectLater(other.resolve(track), throwsA(isA<MusicError>()));
      expect(() => other.streamHeaders(track), throwsA(isA<MusicError>()));
      expect(_client((_) async => fail('unexpected')).owns(track), isTrue);
    },
  );

  test(
    'auth failure identifies verification and does not disclose server messages',
    () async {
      for (final (code, hint) in [
        (400, '密码'),
        (403, '动态验证码'),
        (404, '无效'),
        (402, '权限'),
      ]) {
        var requests = 0;
        final client = _client((request) async {
          requests++;
          if (requests == 1) return _json(_discovery);
          return _json(null, code: code);
        });
        await expectLater(
          client.ping(),
          throwsA(
            isA<MusicError>().having(
              (e) => e.message,
              'message',
              allOf(contains(hint), isNot(contains('private'))),
            ),
          ),
        );
        expect(requests, 2);
      }
    },
  );

  test(
    'missing suite, invalid discovery and redirection cannot receive credentials',
    () async {
      for (final response in [
        _json(<String, Object>{}),
        _json({
          ..._discovery,
          'SYNO.API.Auth': {'path': 'https://untrusted.example/auth.cgi'},
        }),
        _json({
          ..._discovery,
          'SYNO.API.Auth': {'path': '../other.cgi'},
        }),
        http.Response('login', 200),
        http.Response(
          '',
          302,
          headers: {'location': 'https://untrusted.example'},
        ),
      ]) {
        var count = 0;
        final client = _client((request) async {
          count++;
          expect(request.method, 'GET');
          expect(request.body, isEmpty);
          return response;
        });
        await expectLater(client.ping(), throwsA(isA<MusicError>()));
        expect(count, 1);
      }
    },
  );

  test(
    'older DSM path fallback, escaped cookies rejected and library access required',
    () async {
      for (final sid in ['bad;value', 'bad\r\nvalue', 'session-value']) {
        var count = 0;
        final client = _client((request) async {
          count++;
          switch (count) {
            case 1:
              return http.Response('', 404);
            case 2:
              expect(request.url.path, endsWith('/query.cgi'));
              return _json({
                ..._discovery,
                'SYNO.API.Auth': {'path': 'auth.cgi', 'maxVersion': 4},
              });
            case 3:
              expect(request.url.path, endsWith('/auth.cgi'));
              expect(
                request.bodyFields.containsKey('enable_syno_token'),
                isFalse,
              );
              return _json({'sid': sid});
            default:
              return _json(null, code: 105);
          }
        });
        await expectLater(client.ping(), throwsA(isA<MusicError>()));
        expect(count, sid == 'session-value' ? 4 : 3);
      }
    },
  );
}
