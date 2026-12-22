import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/meting.dart';
import 'package:openm/core/track.dart';

final _api = Uri.parse('https://music.example/api');
const _song = Track(
  id: '42',
  title: '晨光',
  artist: '小明',
  source: MusicSource.kugou,
);

http.Response _json(Object value, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  status,
  headers: {'content-type': 'application/json'},
);

MetingClient _client(MockClientHandler handler, {String token = ''}) =>
    MetingClient(
      endpoint: _api,
      token: token,
      client: () => MockClient(handler),
    );

void main() {
  test('直连聚合搜索不带 server，按实际来源区分同 ID 歌曲及资源', () async {
    final gateway = Gateway(
      () => _api.toString(),
      aggregateMeting: true,
      meting: _client((request) async {
        final query = request.url.queryParameters;
        if (query['type'] == 'url') {
          expect(query, {'type': 'url', 'server': 'tencent', 'id': '42'});
          return _json({'url': 'https://cdn.example/song'});
        }
        expect(query, {'type': 'search', 'id': '晨光'});
        return _json([
          {'source': 'netease', 'id': '42', 'title': '晨光'},
          {
            'server': 'tencent',
            'id': '42',
            'title': '晨光',
            'pic': '/api?server=kugou&type=pic&id=wrong',
          },
          {
            'title': '晚风',
            'url': '/api?server=qishui&type=url&id=43',
            'duration': 3,
          },
          {'id': '44', 'title': '未知'},
        ]);
      }),
    );
    addTearDown(gateway.close);
    final songs = await gateway.search(MusicSource.kugou, '晨光');
    expect(songs.map((s) => s.key), ['netease:42', 'tencent:42', 'qishui:43']);
    expect(songs[1].artworkId, isNull);
    expect(songs.last.duration, const Duration(seconds: 3));
    await gateway.resolve(songs[1]);
  });
  test('aggregate search omits server and preserves per-row source', () async {
    final requests = <http.Request>[];
    final gateway = Gateway(
      () => _api.toString(),
      aggregateMeting: true,
      client: () => MockClient((request) async {
        requests.add(request);
        return _json([
          {'id': 'n1', 'name': '网易歌曲', 'artist': '歌手', 'source': 'netease'},
          {'id': 'k1', 'title': '酷狗歌曲', 'author': '歌手', 'server': 'kugou'},
        ]);
      }),
    );
    final songs = await gateway.search(MusicSource.kugou, '音乐');
    expect(requests.single.url.queryParameters, {'type': 'search', 'id': '音乐'});
    expect(songs.map((song) => song.source), [
      MusicSource.netease,
      MusicSource.kugou,
    ]);
  });
  test(
    'direct Meting routes four sources, honors units and refreshes media',
    () async {
      var serial = 0;
      final client = _client((request) async {
        expect(request.followRedirects, isFalse);
        expect(request.headers.containsKey('authorization'), isFalse);
        final params = request.url.queryParameters;
        final source = params['server']!;
        if (params['type'] == 'search') {
          expect(params['id'], '歌名 & 作者');
          return _json([
            {
              'title': '晨光',
              'author': '小明',
              'trackNumber': '03/12',
              'disc': 2,
              'duration': {'kugou', 'qishui'}.contains(source) ? 3 : 3000,
              'url': '$_api?server=$source&type=url&id=42&redirect=1',
              'pic': '/api?server=$source&type=pic&id=cover%2D42',
              'lrc': '/api?server=$source&type=lrc&id=words',
            },
            {'id': 42, 'name': '重复歌曲'},
            {'title': '无效音源', 'url': '/api?server=other&type=url&id=43'},
            {
              'title': '重复参数',
              'url': '/api?server=$source&type=url&id=44&id=45',
            },
            {'title': '临时链接', 'id': 'https://cdn.example/abc'},
            {
              'title': '站外链接',
              'url': 'https://other.example/api?server=$source&type=url&id=45',
            },
          ]);
        }
        expect(params, {'server': source, 'type': 'url', 'id': '42'});
        return _json({
          'url': 'https://cdn.example/${++serial}',
          'duration': 3500,
        });
      });
      final gateway = Gateway(() => _api.toString(), meting: client);
      for (final source in MusicSource.metingSources) {
        final song = (await gateway.search(source, ' 歌名 & 作者 ')).single;
        expect(song.key, '${source.name}:42');
        expect(song.title, '晨光');
        expect(song.artist, '小明');
        expect((song.trackNumber, song.discNumber), (3, 2));
        expect(song.artworkId, 'cover-42');
        expect(song.lyricId, 'words');
        expect(song.duration, const Duration(seconds: 3));
        final first = await gateway.resolve(song);
        expect(first.uri, isNot((await gateway.resolve(song)).uri));
        expect(
          first.duration?.inMilliseconds,
          source == MusicSource.kugou ? 3000 : 3500,
        );
      }
    },
  );

  test(
    'Meting sends session bearer only to API, not redirected cover',
    () async {
      const token = 'fixture';
      const text = '[00:02.00]晨光';
      const track = Track(
        id: '42',
        title: '晨光',
        artist: '小明',
        source: MusicSource.kugou,
        artworkId: 'cover-42',
        lyricId: 'words',
      );
      final calls = <String>[];
      http.Client makeClient() => MockClient((request) async {
        expect(request.followRedirects, isFalse);
        expect(request.url.toString(), isNot(contains(token)));
        calls.add(request.url.host);
        if (request.url.host == 'cdn.example') {
          expect(request.headers.containsKey('authorization'), isFalse);
          return http.Response.bytes([1, 2, 3], 200);
        }
        expect(request.url.host, _api.host);
        expect(request.headers['authorization'], 'Bearer $token');
        final params = request.url.queryParameters;
        if (params['type'] == 'pic') {
          expect(params['id'], 'cover-42');
          return http.Response(
            '',
            302,
            headers: {'location': 'https://cdn.example/art'},
          );
        }
        expect(params['type'], 'lrc');
        expect(params['id'], 'words');
        return http.Response.bytes(
          utf8.encode(text),
          200,
          headers: {'content-type': 'text/plain; charset=utf-8'},
        );
      });
      final gateway = Gateway(
        () => _api.toString(),
        client: makeClient,
        meting: MetingClient(endpoint: _api, token: token, client: makeClient),
      );
      expect(await gateway.artwork(track), [1, 2, 3]);
      expect(await gateway.lyrics(track), text);
      expect(calls, [_api.host, 'cdn.example', _api.host]);
    },
  );

  test(
    'direct search accepts a plain or prefixed token without signing',
    () async {
      for (final input in [
        'fixture',
        'Bearer fixture',
        '  bearer   fixture  ',
      ]) {
        var calls = 0;
        final client = _client((request) async {
          calls++;
          expect(request.headers['authorization'], 'Bearer fixture');
          expect(request.headers.containsKey('X-OpenMusic-Assertion'), isFalse);
          expect(request.headers.containsKey('X-OpenMusic-Signature'), isFalse);
          expect(request.url.toString(), isNot(contains('fixture')));
          return _json([
            {'id': '42', 'title': '晨光', 'author': '小明'},
          ]);
        }, token: input);
        expect((await client.search(_song.source, '音乐')).single.id, '42');
        expect(calls, 1);
      }
    },
  );

  test(
    'ambiguous denials depend on the request, never assume a missing signature',
    () async {
      for (final token in ['', 'fixture']) {
        for (final status in [401, 403, 200]) {
          var requests = 0;
          final client = _client((request) async {
            requests++;
            expect(
              request.headers.containsKey('authorization'),
              token.isNotEmpty,
            );
            return _json({
              'success': false,
              'code': 'OPENMUSIC_AUTH_REQUIRED',
              'error': 'private',
            }, status);
          }, token: token);
          await expectLater(
            client.search(_song.source, '歌'),
            throwsA(
              isA<MusicError>().having(
                (e) => e.message,
                'message',
                allOf(
                  contains(token.isEmpty ? '未填写 API Token' : '已携带 API Token'),
                  isNot(contains('签名')),
                  isNot(contains('private')),
                  isNot(contains('fixture')),
                ),
              ),
            ),
          );
          expect(requests, 1);
        }
      }
    },
  );

  test('rejects incomplete or repeated Bearer prefixes before networking', () {
    for (final invalid in ['Bearer ', 'Bearer Bearer fixture', 'Bearer a\nb']) {
      expect(
        () => MetingClient(endpoint: _api, token: invalid),
        throwsA(isA<MusicError>()),
      );
    }
  });

  test(
    'distinguishes unavailable music accounts from invalid session tokens',
    () async {
      for (final (status, code, message) in [
        (503, 'MUSIC_ACCOUNT_UNAVAILABLE', '切换音源'),
        (403, 'MUSIC_URL_UNAVAILABLE', '播放地址'),
        (422, 'MUSIC_VERIFICATION_REQUIRED', '验证'),
        (401, 'UNAUTHORIZED', '未填写 API Token'),
      ]) {
        final client = _client((_) async => _json({'code': code}, status));
        await expectLater(
          client.resolve(_song),
          throwsA(
            isA<MusicError>().having(
              (e) => e.message,
              'message',
              contains(message),
            ),
          ),
        );
      }
    },
  );

  test(
    'empty search is valid; malformed rows, large responses, and login pages are not',
    () async {
      final client = _client((_) async => _json([]));
      expect(await client.search(_song.source, '歌'), isEmpty);
      for (final response in [
        _json([
          {'title': '无稳定编号'},
        ]),
        _json({'success': false}),
        http.Response('<html>Login</html>', 200),
        http.Response('[]', 200, headers: {'content-type': 'text/html'}),
        http.Response('[]${' ' * (1024 * 1024)}', 200),
        http.Response('', 302, headers: {'location': 'https://other.example/'}),
        http.Response('', 401),
      ]) {
        final client = _client((_) async => response);
        await expectLater(
          client.search(_song.source, '歌'),
          throwsA(isA<MusicError>()),
        );
      }
    },
  );

  test(
    'rejects unsafe addresses, injected headers, protected media and remote lyrics',
    () async {
      for (final uri in [
        'http://music.example/api',
        'https://user@music.example/api',
        '$_api?key=private',
        '$_api#fragment',
        'https://music.example/admin',
      ]) {
        expect(
          () => MetingClient(endpoint: Uri.parse(uri)),
          throwsA(isA<MusicError>()),
        );
      }
      expect(
        () => MetingClient(endpoint: _api, token: 'a\nb'),
        throwsA(isA<MusicError>()),
      );
      for (final url in [
        'http://cdn.example/song',
        'https://user@cdn.example/song',
        '$_api?type=url',
        'https://music.example/audio/qishui?ticket=private',
      ]) {
        final client = _client((_) async => _json({'url': url}));
        await expectLater(client.resolve(_song), throwsA(isA<MusicError>()));
      }
      final client = _client(
        (_) async => http.Response('https://cdn.example/lrc', 200),
      );
      await expectLater(client.lyrics(_song), throwsA(isA<MusicError>()));
    },
  );
}
