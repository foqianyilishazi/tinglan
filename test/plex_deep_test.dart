import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/editable_library.dart';
import 'package:openm/core/music_server.dart';
import 'package:openm/core/plex.dart';
import 'package:openm/core/track.dart';

const _token = 'fixture-token';
const _machine = 'fixture-pms';
const _plugin = 'com.plexapp.plugins.library';
const _sections = {
  'Directory': [
    {'type': 'artist', 'key': '8'},
    {'type': 'movie', 'key': '2'},
    {'type': 'artist', 'key': '9'},
  ],
};
const _song = {
  'type': 'track',
  'ratingKey': '12',
  'title': '月光',
  'grandparentTitle': '星河',
  'parentTitle': '四季',
};
const _list = {
  'ratingKey': '7',
  'type': 'playlist',
  'title': '夜游',
  'playlistType': 'audio',
  'smart': false,
};
final _error = throwsA(isA<MusicError>());

http.Response _json(Map data) => http.Response.bytes(
  utf8.encode(jsonEncode({'MediaContainer': data})),
  200,
  headers: {'content-type': 'application/json'},
);

http.Response _page(http.Request req, List items, {int cap = 100}) {
  final query = req.url.queryParameters;
  final start = int.parse(query['X-Plex-Container-Start']!);
  final size = int.parse(query['X-Plex-Container-Size']!);
  expect(req.headers['X-Plex-Container-Start'], '$start');
  expect(req.headers['X-Plex-Container-Size'], '$size');
  final rows = items.skip(start).take(size).take(cap).toList();
  return _json({
    'offset': start,
    'size': rows.length,
    'totalSize': items.length,
    'Metadata': rows,
  });
}

PlexClient _client(
  FutureOr<http.Response> Function(http.Request) handle, {
  Object? machine = _machine,
  String token = _token,
}) {
  final client = PlexClient(
    base: Uri.parse('https://music.example:32400/pms'),
    token: token,
    client: () => MockClient((req) async {
      expect(req.url.origin, 'https://music.example:32400');
      expect(req.url.path, startsWith('/pms/'));
      expect(req.headers['X-Plex-Token'], token);
      expect(req.url.toString(), isNot(contains(token)));
      expect(req.followRedirects, isFalse);
      if (req.url.path == '/pms/library/sections') {
        expect(req.method, 'GET');
        return _json({..._sections, 'machineIdentifier': ?machine});
      }
      return handle(req);
    }),
  );
  addTearDown(client.close);
  return client;
}

Track _track(PlexClient client) => Track(
  id: '${client.accountScope}:12',
  source: MusicSource.plex,
  title: '月光',
  artist: '星河',
);

Map _album(int id, int addedAt) => {
  'type': 'album',
  'ratingKey': '$id',
  'title': '专辑$id',
  'parentTitle': '星河',
  'year': '2025',
  'leafCount': 2,
  'addedAt': addedAt,
};

void main() {
  test(
    'Plex: artists and albums page across music sections using raw rows',
    () async {
      final client = _client((req) {
        final params = req.url.queryParameters;
        expect(params['sort'], 'titleSort:asc');
        final section = req.url.pathSegments[3];
        expect(section, anyOf('8', '9'));
        expect(req.url.path, '/pms/library/sections/$section/all');
        if (params['type'] == '8') {
          return _page(req, [
            if (section == '8') _song,
            {
              'type': 'artist',
              'ratingKey': '1$section',
              'title': '星$section',
              'childCount': '3',
            },
          ], cap: 1);
        }
        expect(params['type'], '9');
        return _page(
          req,
          section == '8'
              ? [_album(21, 20), _song]
              : [_album(22, 40), _album(23, 30)],
        );
      });
      expect(client, isA<EditableLibrary>());
      expect(client.source, MusicSource.plex);
      await client.catalog.loadArtists();
      final artists = client.catalog.artists;
      expect(artists.map((a) => a.id), ['18', '19']);
      expect((artists.first.albumCount, artists.first.coverArt), (3, '18'));
      final first = await client.albumPage(limit: 3);
      expect(first.albums.map((a) => a.id), ['21', '22']);
      expect((first.nextOffset, first.hasMore), (3, true));
      final album = first.albums.first;
      expect(
        (album.name, album.artist, album.year, album.songCount, album.coverArt),
        ('专辑21', '星河', 2025, 2, '21'),
      );
      final last = await client.albumPage(offset: first.nextOffset, limit: 3);
      expect(last.albums.single.id, '23');
      expect((last.nextOffset, last.hasMore), (4, false));
      await expectLater(client.albumPage(offset: -1), _error);
      await expectLater(client.albumPage(limit: 0, newest: true), _error);
    },
  );

  test(
    'Plex: newest merges addedAt globally even when PMS caps page size',
    () async {
      final client = _client((req) {
        expect(req.url.queryParameters['type'], '9');
        expect(req.url.queryParameters['sort'], 'addedAt:desc');
        return _page(
          req,
          req.url.pathSegments[3] == '8'
              ? [_album(1, 35), _album(2, 15)]
              : [_album(3, 40), _album(4, 30), _album(5, 10)],
          cap: 1,
        );
      });
      final ids = <String>[];
      var offset = 0;
      for (final more in [true, true, false]) {
        final page = await client.albumPage(
          newest: true,
          limit: 2,
          offset: offset,
        );
        expect(page.hasMore, more);
        ids.addAll(page.albums.map((a) => a.id));
        offset = page.nextOffset;
      }
      expect(ids, ['3', '1', '4', '2', '5']);
      final jump = await client.albumPage(newest: true, offset: 1, limit: 3);
      expect(jump.albums.map((a) => a.id), ['1', '4', '2']);
    },
  );

  test(
    'Plex: children, source audio metadata and covers use safe numeric IDs',
    () async {
      final client = _client((req) {
        switch (req.url.path) {
          case '/pms/library/metadata/18/children':
            return _page(req, [_album(21, 1), _album(22, 2)], cap: 1);
          case '/pms/library/metadata/21/children':
            return _page(req, [
              {
                ..._song,
                'index': 3,
                'parentIndex': 2,
                'duration': 123400,
                'originalTitle': '星河 & 旅人',
                'userRating': '10.0',
                'thumb': 'https://other.example/unsafe',
                'Media': [
                  {'audioCodec': 'ALAC', 'container': 'm4a', 'bitrate': '850'},
                ],
              },
              {
                ..._song,
                'ratingKey': '13',
                'Media': [
                  {
                    'Part': [
                      {
                        'key': '/library/parts/1/2/file.flac',
                        'Stream': [
                          {'streamType': 4, 'codec': 'lrc'},
                          {'streamType': 2, 'codec': 'flac', 'bitrate': 790},
                        ],
                      },
                    ],
                  },
                ],
              },
            ], cap: 1);
          case '/pms/library/metadata/21/thumb':
            return http.Response.bytes(
              [1, 2],
              200,
              headers: {'content-type': 'image/png'},
            );
          default:
            fail('Unexpected metadata request');
        }
      });
      expect((await client.artistAlbums('18')).map((a) => a.id), ['21', '22']);
      final songs = await client.albumSongs('21');
      final song = songs.first;
      expect(
        (song.artist, song.album, song.discNumber, song.trackNumber),
        ('星河 & 旅人', '四季', 2, 3),
      );
      expect(song.duration, const Duration(milliseconds: 123400));
      expect(
        (song.fileFormat, song.bitrateKbps, song.starred),
        ('alac', 850, true),
      );
      expect((songs.last.fileFormat, songs.last.bitrateKbps), ('flac', 790));
      expect(
        (songs.last.path, songs.last.lyricId, songs.last.playlistIndex),
        (null, null, null),
      );
      expect(song.artworkId, '21');
      expect(await client.artwork(song), [1, 2]);
      await expectLater(client.artistAlbums('../unsafe'), _error);
      await expectLater(client.albumSongs('1?auth=1'), _error);
    },
  );

  test(
    'Plex: page exact personal 10s, set and clear ratings only once',
    () async {
      final ratings = <String>[];
      final client = _client((req) {
        final query = req.url.queryParameters;
        if (req.method == 'PUT') {
          expect(req.url.path, '/pms/:/rate');
          expect(query['identifier'], _plugin);
          expect(query['key'], '12');
          ratings.add(query['rating']!);
          return http.Response('', 204);
        }
        expect(query['type'], '10');
        expect(query['userRating'], '10');
        return _page(req, [
          if (req.url.pathSegments[3] == '8') ...[
            {..._song, 'ratingKey': '11', 'rating': 10, 'userRating': 9.5},
            {..._song, 'userRating': 10},
          ] else ...[
            {..._song, 'ratingKey': '13', 'userRating': '10.0'},
            {..._song, 'ratingKey': '14', 'rating': 10},
          ],
        ], cap: 1);
      });
      expect(client.ratingNotice, allOf(contains('10'), contains('清除')));
      final stars = await client.starredSongs();
      expect(stars.map((s) => s.id.split(':').last), ['12', '13']);
      expect(stars.every((s) => s.starred && client.isStarred(s)), isTrue);
      await client.setStarred(stars.first, false);
      expect(client.isStarred(stars.first), isFalse);
      await client.setStarred(stars.first, true);
      expect(client.isStarred(_track(client)), isTrue);
      expect(client.starsRevision.value, 2);
      client.close();
      expect(client.closed, isTrue);
      expect(client.streamHeaders(stars.first), isEmpty);
      await expectLater(client.setStarred(stars.first, false), _error);
      expect(ratings, ['-1', '10']);
    },
  );

  test(
    'Plex: ambiguous writes are not repeated or counted as successes',
    () async {
      final replies = [
        http.Response('', 503),
        http.Response('<html>login</html>', 200),
        _json({'error': 'no'}),
        http.Response('', 307, headers: {'location': 'https://other.example'}),
      ];
      var sent = 0;
      final client = _client((req) {
        expect(req.method, 'PUT');
        return replies[sent++];
      });
      for (var i = 0; i < replies.length; i++) {
        await expectLater(
          client.setStarred(_track(client), true),
          throwsA(
            isA<MusicError>().having((e) => e.retryable, 'retryable', false),
          ),
        );
        expect(sent, i + 1);
        expect(client.isStarred(_track(client)), isFalse);
      }
      expect(client.starsRevision.value, 0);
    },
  );

  test(
    'Plex: only issued, personal, regular audio playlists are writable',
    () async {
      final client = _client((req) {
        expect(req.method, 'GET');
        expect(req.url.path, '/pms/playlists');
        expect(req.url.queryParameters['playlistType'], 'audio');
        return _page(req, [
          _list,
          {..._list, 'ratingKey': '8', 'smart': 1},
          {..._list, 'ratingKey': '9', 'shared': true},
          {..._list, 'ratingKey': '10', 'owner': 'other'},
          {..._list, 'ratingKey': '11', 'isOwner': false},
          {..._list, 'ratingKey': '12', 'readOnly': '1'},
          {..._list, 'ratingKey': '13', 'canEdit': false},
          {..._list, 'ratingKey': '14', 'smart': null},
          {..._list, 'ratingKey': '15', 'playlistType': 'video'},
        ], cap: 3);
      });
      final lists = await client.playlists();
      expect(lists.length, 8);
      expect(lists.where(client.canEdit).single.id, '7');
      for (final list in [
        ...lists.skip(1),
        const ServerPlaylist(id: '7', name: '夜游'),
      ]) {
        await expectLater(client.deletePlaylist(list), _error);
        await expectLater(client.renamePlaylist(list, 'new'), _error);
        await expectLater(client.addToPlaylist(list, _track(client)), _error);
      }
      final other = _client(
        (_) => fail('foreign account'),
        token: 'other-token',
      );
      await expectLater(
        client.addToPlaylist(lists.first, _track(other)),
        _error,
      );
      await expectLater(
        client.createPlaylist('new', song: _track(other)),
        _error,
      );
      await expectLater(client.setStarred(_track(other), true), _error);
      expect(await client.lyrics(_track(other)), isNull);
      expect(client.playlistsRevision.value, 0);
    },
  );

  test(
    'Plex: ping supplies the server URI for first song and append',
    () async {
      final writes = <(String, String, Map<String, String>)>[];
      final client = _client((req) {
        if (req.method == 'GET') {
          expect(req.url.path, '/pms/playlists');
          return _page(req, [
            {..._list, 'smart': 0},
          ]);
        }
        writes.add((req.method, req.url.path, req.url.queryParameters));
        return _json({'size': 0});
      });
      await client.ping();
      final list = (await client.playlists()).single;
      final song = _track(client);
      expect(client.requiresPlaylistSong, isTrue);
      await expectLater(client.createPlaylist('空列表'), _error);
      await expectLater(client.renamePlaylist(list, 'bad\nname'), _error);
      await client.createPlaylist(' 风 & 月 ', song: song);
      await client.renamePlaylist(list, '日落');
      await client.addToPlaylist(list, song);
      await client.deletePlaylist(list);
      expect(client.canEdit(list), isFalse);
      await expectLater(client.deletePlaylist(list), _error);
      const uri = 'server://$_machine/$_plugin/library/metadata/12';
      expect(writes.map((w) => (w.$1, w.$2)), [
        ('POST', '/pms/playlists'),
        ('PUT', '/pms/playlists/7'),
        ('PUT', '/pms/playlists/7/items'),
        ('DELETE', '/pms/playlists/7'),
      ]);
      expect(writes[0].$3, {
        'title': '风 & 月',
        'smart': '0',
        'type': 'audio',
        'uri': uri,
      });
      expect(writes[1].$3, {'title': '日落'});
      expect(writes[2].$3, {'uri': uri});
      expect(writes[3].$3, isEmpty);
      expect(client.playlistsRevision.value, 4);
    },
  );

  test(
    'Plex: resolve a missing machine locally; block unsafe identifiers and concurrent adds',
    () async {
      var identities = 0;
      var writes = 0;
      final reply = Completer<http.Response>();
      final client = _client((req) {
        switch (req.url.path) {
          case '/pms/playlists':
            return _page(req, [_list]);
          case '/pms/identity':
            identities++;
            return _json({'machineIdentifier': _machine});
          case '/pms/playlists/7/items':
            writes++;
            return reply.future;
          default:
            fail('Unexpected request');
        }
      }, machine: null);
      await client.ping();
      final list = (await client.playlists()).single;
      final pending = client.addToPlaylist(list, _track(client));
      await expectLater(client.addToPlaylist(list, _track(client)), _error);
      reply.complete(http.Response('', 502));
      await expectLater(pending, _error);
      expect((identities, writes, client.playlistsRevision.value), (1, 1, 0));
      for (final machine in [
        'foo/../../bar',
        'user@host',
        'bad?auth=1',
        true,
      ]) {
        final bad = _client((_) => fail('unsafe URI'), machine: machine);
        await bad.ping();
        await expectLater(
          bad.createPlaylist('list', song: _track(bad)),
          _error,
        );
      }
    },
  );

  test(
    'Plex: recheck access and every page, delete only the second occurrence',
    () async {
      final calls = <String>[];
      final client = _client((req) {
        final path = req.url.path;
        final offset = req.url.queryParameters['X-Plex-Container-Start'];
        calls.add('${req.method} $path${offset == null ? '' : ' $offset'}');
        switch (path) {
          case '/pms/playlists':
            return _page(req, [_list]);
          case '/pms/playlists/7':
            return _json({
              'Metadata': [
                {..._list, 'leafCount': 3},
              ],
            });
          case '/pms/playlists/7/items':
            expect(req.url.queryParameters.containsKey('sort'), isFalse);
            return _page(req, [
              {..._song, 'playlistItemID': 91},
              {..._song, 'ratingKey': '13', 'playlistItemID': 32},
              {..._song, 'playlistItemID': '97'},
            ], cap: 2);
          case '/pms/playlists/7/items/97':
            expect(req.url.query, isEmpty);
            return http.Response('', 200);
          default:
            fail('Unexpected playlist write');
        }
      });
      final list = (await client.playlists()).single;
      final songs = await client.playlistSongs(list.id);
      expect(songs.first.key, songs.last.key);
      expect(songs.map((s) => s.playlistEntryId), ['91', '32', '97']);
      expect(songs.map((s) => s.playlistIndex), [0, 1, 2]);
      calls.clear();
      await client.removeFromPlaylist(list, songs, 2);
      expect(calls, [
        'GET /pms/playlists/7',
        'GET /pms/playlists/7/items 0',
        'GET /pms/playlists/7/items 2',
        'DELETE /pms/playlists/7/items/97',
      ]);
      expect(client.playlistsRevision.value, 1);
    },
  );

  test(
    'Plex: stale, ambiguous or incomplete snapshots never issue a delete',
    () async {
      const one = {..._song, 'playlistItemID': 91};
      const two = {..._song, 'playlistItemID': 92};
      Map detail = _list;
      var rows = <Map>[one, two];
      var totalKnown = true;
      final client = _client((req) {
        expect(req.method, 'GET');
        switch (req.url.path) {
          case '/pms/playlists':
            return _page(req, [_list]);
          case '/pms/playlists/7':
            return _json({
              'Metadata': [detail],
            });
          case '/pms/playlists/7/items':
            return _json({
              'Metadata': rows,
              if (totalKnown) 'totalSize': rows.length,
            });
          default:
            fail('Unexpected write');
        }
      });
      final list = (await client.playlists()).single;
      final original = await client.playlistSongs(list.id);
      for (final change in [
        {'smart': true},
        {'shared': 1},
        {'readOnly': true},
        {'ratingKey': '8'},
        {'leafCount': 3},
      ]) {
        detail = {..._list, ...change};
        await expectLater(client.removeFromPlaylist(list, original, 1), _error);
      }
      detail = _list;
      for (final changed in [
        [
          {...one, 'playlistItemID': 51},
          two,
        ],
        [two, one],
        [one],
      ]) {
        rows = changed;
        await expectLater(client.removeFromPlaylist(list, original, 1), _error);
      }
      for (final bad in [
        _song,
        two,
        {...one, 'playlistItemID': '../unsafe'},
        {...one, 'type': 'video'},
      ]) {
        rows = [bad, two];
        final snapshot = await client.playlistSongs(list.id);
        await expectLater(
          client.removeFromPlaylist(list, snapshot, snapshot.length - 1),
          _error,
        );
      }
      rows = [one, two];
      totalKnown = false;
      await expectLater(client.removeFromPlaylist(list, original, 1), _error);
      expect(client.playlistsRevision.value, 0);
    },
  );

  test(
    'Plex: only fetch matching local lyric streams, parse timed text without retaining URLs',
    () async {
      final streams = <Map>[
        {'streamType': 2, 'key': '/library/streams/40'},
        {'streamType': 4, 'id': 42, 'key': '/library/streams/41'},
        for (final key in [
          'https://other.example/library/streams/42',
          '//other.example/library/streams/42',
          '/library/streams/42?X-Plex-Token=bad',
          '/library/streams/42#x',
          '/library/streams/../42',
          '/library/streams/%34%32',
          '/library/streams/42.exe',
          '/library/metadata/42',
          '/library/streams/42\n',
        ])
          {'streamType': 4, 'key': key},
      ];
      var downloads = 0;
      var response = http.Response.bytes(
        utf8.encode('WEBVTT\n\n00:01.250 --> 00:03.100\n<i>海浪</i>'),
        200,
      );
      final client = _client((req) {
        expect(req.method, 'GET');
        if (req.url.path == '/pms/library/metadata/12') {
          return _json({
            'Metadata': [
              {
                ..._song,
                'Media': [
                  {
                    'Part': [
                      {'Stream': streams},
                    ],
                  },
                ],
              },
            ],
          });
        }
        expect(
          req.url.path,
          anyOf('/pms/library/streams/42', '/pms/library/streams/42.lrc'),
        );
        expect(req.url.query, isEmpty);
        downloads++;
        return response;
      });
      final song = _track(client);
      expect(await client.lyrics(song), isNull);
      expect(downloads, 0);
      streams.add({'streamType': '4', 'id': 42, 'key': '/library/streams/42'});
      expect(await client.lyrics(song), '[00:01.250]海浪');
      streams.last['key'] = '/library/streams/42.lrc';
      response = http.Response('[00:02.00]Lyrics', 200);
      expect(await client.lyrics(song), '[00:02.00]Lyrics');
      response = http.Response('<html>login</html>', 200);
      expect(await client.lyrics(song), isNull);
      response = http.Response('', 404);
      expect(await client.lyrics(song), isNull);
      response = http.Response.bytes(List.filled(512 * 1024 + 1, 65), 200);
      await expectLater(client.lyrics(song), _error);
      expect(downloads, 5);
    },
  );
}
