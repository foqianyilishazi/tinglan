import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/connections.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/plex.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/track.dart';

const _base = 'https://music.example:32400/pms';
const _sections = {
  'Directory': [
    {'type': 'artist', 'key': '8'},
    {'type': 'movie', 'key': '5'},
    {'type': 'artist', 'key': '9'},
    {'type': 'artist', 'key': '../unsafe'},
  ],
};
const _track = {
  'ratingKey': '12',
  'type': 'track',
  'title': '月光',
  'grandparentTitle': '星河',
  'parentTitle': '四季',
  'parentRatingKey': '123',
  'duration': 152100,
};
const _part = '/library/parts/45/123/file.flac';

http.Response _response(Map body) => http.Response.bytes(
  utf8.encode(jsonEncode({'MediaContainer': body})),
  200,
  headers: {'content-type': 'application/json'},
);

Map _detail(String key) => {
  'Metadata': [
    {
      ..._track,
      'Media': [
        {
          'Part': [
            {'key': key},
          ],
        },
      ],
    },
  ],
};

PlexClient _plex(MockClientHandler handler, {String token = 'fixture-only'}) =>
    PlexClient(
      base: Uri.parse('$_base/'),
      token: token,
      client: () => MockClient(handler),
    );

void main() {
  test(
    'Plex: one offset spans all music sections, independent from search',
    () async {
      final calls = <String>[];
      final client = _plex((request) async {
        if (request.url.path.endsWith('/sections')) return _response(_sections);
        final params = request.url.queryParameters;
        final section = request.url.pathSegments[3];
        final start = int.parse(params['X-Plex-Container-Start']!);
        final limit = int.parse(params['X-Plex-Container-Size']!);
        expect(request.headers['X-Plex-Container-Start'], '$start');
        expect(request.headers['X-Plex-Container-Size'], '$limit');
        expect(params['sort'], 'titleSort:asc');
        expect(params['type'], '10');
        final search = params['title'] != null;
        if (search) expect(params['title'], '星 & 月');
        calls.add('$section-$start-$limit');
        final ids = search
            ? (section == '8' ? ['1'] : ['4', '6'])
            : (section == '8' ? ['1', 'invalid', '3'] : ['4', '5', '6']);
        final rows = ids.skip(start).take(limit);
        return _response({
          'size': rows.length,
          'totalSize': ids.length,
          'offset': start,
          'Metadata': [
            for (final id in rows) {..._track, 'ratingKey': id, 'title': id},
          ],
        });
      });
      final first = await client.songPage(limit: 2);
      expect(first.songs.single.title, '1');
      expect((first.nextOffset, first.hasMore), (2, true));
      final second = await client.songPage(offset: first.nextOffset, limit: 2);
      expect(second.songs.map((s) => s.title), ['3', '4']);
      expect((second.nextOffset, second.hasMore), (4, true));
      const query = ' 星 & 月 ';
      final search = await client.songPage(limit: 2, query: query);
      expect(search.songs.map((s) => s.title), ['1', '4']);
      final last = await client.songPage(offset: second.nextOffset, limit: 2);
      expect(last.songs.map((s) => s.title), ['5', '6']);
      expect(last.hasMore, isFalse);
      final end = await client.songPage(
        offset: search.nextOffset,
        limit: 2,
        query: query,
      );
      expect(end.songs.single.title, '6');
      expect(end.hasMore, isFalse);
      await expectLater(client.songPage(limit: 0), throwsA(isA<MusicError>()));
      expect(calls, [
        '8-0-2',
        '8-2-2',
        '9-0-1',
        '8-0-2',
        '9-0-1',
        '9-1-2',
        '9-1-2',
      ]);
    },
  );

  test(
    'Plex: audio playlists support ordered duplicates, paging, and playback',
    () async {
      final client = _plex((request) async {
        final path = request.url.path;
        expect(request.headers['X-Plex-Token'], 'fixture-only');
        expect(request.url.toString(), isNot(contains('fixture-only')));
        if (path == '/pms/library/metadata/12') {
          return _response(_detail(_part));
        }
        final params = request.url.queryParameters;
        final start = int.parse(params['X-Plex-Container-Start']!);
        expect(params['X-Plex-Container-Size'], '100');
        expect(params.containsKey('sort'), isFalse);
        if (path == '/pms/playlists') {
          expect(params['playlistType'], 'audio');
          return _response({
            'totalSize': 2,
            'Metadata': [
              if (start == 0)
                {'ratingKey': '7', 'title': '电影', 'playlistType': 'video'}
              else
                {
                  'ratingKey': '8',
                  'title': '夜游',
                  'playlistType': 'audio',
                  'leafCount': 3,
                },
            ],
          });
        }
        if (path == '/pms/playlists/9/items') return _response({'size': 0});
        expect(path, '/pms/playlists/8/items');
        return _response({
          'totalSize': 3,
          'Metadata': start == 0
              ? [
                  {..._track, 'playlistItemID': 5},
                  {
                    ..._track,
                    'ratingKey': '13',
                    'title': '海浪',
                    'playlistItemID': 6,
                    'index': 11,
                    'parentIndex': 3,
                    'addedAt': 1725963600,
                  },
                ]
              : [
                  {..._track, 'playlistItemID': 7},
                ],
        });
      });
      final list = (await client.playlists()).single;
      expect((list.id, list.name, list.songCount), ('8', '夜游', 3));
      final songs = await client.playlistSongs(list.id);
      expect(songs.map((s) => s.title), ['月光', '海浪', '月光']);
      expect(songs.map((s) => s.trackNumber), [null, 11, null]);
      expect(songs[1].discNumber, 3);
      expect(songs[1].playlistAddedAt, isNull);
      expect(songs.last.key, songs.first.key);
      expect((await client.resolve(songs.last)).uri.path, '/pms$_part');
      expect(await client.playlistSongs('9'), isEmpty);
      await expectLater(
        client.playlistSongs('../unsafe'),
        throwsA(isA<MusicError>()),
      );
    },
  );

  test('Plex: refuse repeated pages when a playlist ignores paging', () async {
    final client = _plex(
      (_) async => _response({
        'totalSize': 3,
        'Metadata': [
          {..._track, 'playlistItemID': 5},
        ],
      }),
    );
    await expectLater(client.playlistSongs('13'), throwsA(isA<MusicError>()));
  });

  test(
    'Plex: choose only music libraries, resolve, cover and download with headers',
    () async {
      final dir = Directory.systemTemp.createTempSync('openm-plex');
      final db = Library.open(dir);
      addTearDown(() {
        db.dispose();
        dir.deleteSync(recursive: true);
      });
      final image = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      final identifiers = <String>{};
      final searched = <String>[];
      final services = ClientConnections(
        db,
        client: () => MockClient((req) async {
          final uri = req.url;
          expect(uri.origin, 'https://music.example:32400');
          expect(uri.toString(), isNot(contains('fixture-only')));
          expect(req.headers['X-Plex-Token'], 'fixture-only');
          identifiers.add(req.headers['X-Plex-Client-Identifier']!);
          expect(req.followRedirects, isFalse);
          switch (uri.path) {
            case '/pms/library/sections':
              return _response(_sections);
            case '/pms/library/sections/8/all':
            case '/pms/library/sections/9/all':
              expect(uri.queryParameters['type'], '10');
              if (uri.queryParameters['sort'] == 'random') {
                expect(uri.queryParameters['X-Plex-Container-Size'], '30');
              } else {
                expect(uri.queryParameters['title'], '月光 & 星');
                searched.add(uri.pathSegments[3]);
              }
              return _response({
                'Metadata': [
                  _track,
                  {..._track, 'type': 'album', 'ratingKey': '13'},
                ],
              });
            case '/pms/library/metadata/12':
              return _response(_detail(_part));
            case '/pms/library/metadata/123/thumb':
              return http.Response.bytes(
                image,
                200,
                headers: {'content-type': 'image/png'},
              );
            case '/pms$_part':
              return http.Response.bytes(
                [3, 4, 5],
                200,
                headers: {'content-type': 'audio/flac'},
              );
            default:
              fail('Unexpected PMS endpoint');
          }
        }),
      );
      final result = await services.probe(
        ServiceProfile(ServiceKind.plex, _base),
        secret: ' fixture-only ',
      );
      expect(services.current, isNull);
      services.enter(result);
      final gateway = result.gateway;
      final track = (await gateway.search(MusicSource.plex, ' 月光 & 星 ')).single;
      expect(searched, ['8', '9']);
      expect(track.artist, '星河');
      expect(track.album, '四季');
      expect(track.duration, const Duration(milliseconds: 152100));
      expect(track.key, isNot(contains('fixture-only')));
      expect((await gateway.server!.randomSongs()).single.key, track.key);
      expect(await gateway.artwork(track), image);
      final uri = (await services.resolve(track)).uri;
      expect(uri.toString(), '$_base$_part');
      expect(
        services.streamHeaders(track, uri)['X-Plex-Token'],
        'fixture-only',
      );
      expect(services.streamHeaders(track, Uri.file('/offline')), isEmpty);
      expect(
        () => services.streamHeaders(
          track,
          Uri.parse('https://cdn.example/file.flac'),
        ),
        throwsA(isA<MusicError>()),
      );
      final path = '${dir.path}/sample.flac';
      await gateway.download(track, path);
      expect(await File(path).readAsBytes(), [3, 4, 5]);
      expect(identifiers.single, isNotEmpty);
      services.leave();
      expect(gateway.canAccess(track), isFalse);
      expect(
        () => gateway.streamHeaders(track, uri),
        throwsA(isA<MusicError>()),
      );
      await expectLater(
        gateway.search(MusicSource.plex, '月光'),
        throwsA(isA<MusicError>()),
      );
      expect(db.profileFor(ServiceKind.plex)?.address, _base);
      expect(
        () => services.streamHeaders(track, uri),
        throwsA(isA<MusicError>()),
      );
      await expectLater(services.resolve(track), throwsA(isA<MusicError>()));
    },
  );

  test(
    'Plex: refuse invalid credentials, login pages and non-music libraries',
    () async {
      for (final token in ['', 'not a token', 'bad\nvalue']) {
        expect(
          () => _plex((_) async => fail('unexpected login'), token: token),
          throwsA(isA<MusicError>()),
        );
      }
      for (final response in [
        http.Response('fixture-only', 401),
        http.Response('<html>login</html>', 200),
        _response({
          'Directory': [
            {'type': 'movie', 'key': '1'},
          ],
        }),
      ]) {
        await expectLater(
          _plex((_) async => response).ping(),
          throwsA(
            isA<MusicError>().having(
              (e) => e.message,
              'message',
              isNot(contains('fixture-only')),
            ),
          ),
        );
      }
    },
  );

  test(
    'Plex: a different account cannot resolve, reuse headers or fetch art',
    () async {
      final source = _plex(
        (req) async => _response(
          req.url.path.endsWith('sections')
              ? _sections
              : {
                  'Metadata': [_track],
                },
        ),
      );
      final other = _plex(
        (_) async => fail('must not connect'),
        token: 'different-fixture',
      );
      final track = (await source.randomSongs()).single;
      expect(other.owns(track), isFalse);
      expect(other.streamHeaders(track), isEmpty);
      expect(await other.artwork(track), isNull);
      await expectLater(other.resolve(track), throwsA(isA<MusicError>()));
    },
  );

  test('Plex: only same-server part routes are playable', () async {
    var key = '';
    final source = _plex((req) async {
      if (req.url.path.endsWith('sections')) return _response(_sections);
      if (req.url.path.endsWith('all')) {
        return _response({
          'Metadata': [_track],
        });
      }
      return _response(_detail(key));
    });
    final track = (await source.search('月')).single;
    for (final bad in [
      'https://elsewhere.example$_part',
      '//host$_part',
      '$_part?auth=1',
      '/library/parts/1/2/..',
      '/library/parts/1/2/%2F',
      '/outside/file.flac',
    ]) {
      key = bad;
      await expectLater(source.resolve(track), throwsA(isA<MusicError>()));
    }
  });
}
