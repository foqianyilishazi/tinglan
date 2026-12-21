import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/audio_station.dart';
import 'package:openm/core/music_server.dart';
import 'package:openm/core/track.dart';

const _artist = '甲/乙 + 100% & ?';
const _album = '唱片/一 & 二';
const _record = {
  'name': _album,
  'artist': _artist,
  'album_artist': '组合/一',
  'year': '2012',
  'song_count': 3,
};
const _personal = {
  'id': 'playlist_personal_normal/12',
  'name': '个人',
  'owner': 'user',
};
final _error = throwsA(isA<MusicError>());

Map<String, Object> _song(int n, {int disc = 1, int score = 5}) => {
  'id': 'music_$n',
  'title': '曲 $n',
  'path': '/private/home/song.flac',
  'additional': {
    'song_tag': {
      'artist': _artist,
      'album': _album,
      'disc': disc,
      'track': '$n/9',
    },
    'song_audio': {'duration': '2.5', 'bitrate': 998500, 'container': 'FLAC'},
    'song_rating': {'rating': '$score'},
  },
};

http.Response _ok(Object data) => http.Response.bytes(
  utf8.encode(jsonEncode({'success': true, 'data': data})),
  200,
);

typedef _Read = http.Response Function(String api, Map<String, String> query);

Future<AudioStationClient> _connect(
  _Read read, {
  bool legacy = false,
  int playlistVersion = 3,
  http.Response? info,
  FutureOr<http.Response> Function(String method, Map<String, String> fields)?
  write,
}) async {
  final client = AudioStationClient(
    base: Uri.parse('https://nas.example/reverse/'),
    username: 'user',
    password: 'password',
    otp: '012345',
    client: () => MockClient((request) async {
      final q = request.url.queryParameters;
      expect(request.url.origin, 'https://nas.example');
      expect(request.url.path, startsWith('/reverse/webapi/'));
      expect(request.followRedirects, isFalse);
      expect(
        request.url.toString(),
        isNot(matches('password|012345|secret|csrf')),
      );
      final api = q['api']!.split('.').last;
      if (q['api'] == 'SYNO.API.Info') {
        expect(q['query'], contains('SYNO.AudioStation.Info'));
        expect(q['query'], contains('SYNO.AudioStation.Album'));
        expect(q['query'], contains('SYNO.AudioStation.Artist'));
        return _ok({
          'SYNO.API.Auth': {'path': 'entry.cgi', 'maxVersion': 6},
          if (info != null)
            'SYNO.AudioStation.Info': {'path': 'entry.cgi', 'maxVersion': 5},
          for (final name in [
            'Song',
            'Album',
            'Artist',
            'Search',
            if (playlistVersion > 0) 'Playlist',
            'Cover',
            'Stream',
            'Lyrics',
          ])
            'SYNO.AudioStation.$name': {
              'path': legacy && name == 'Artist'
                  ? '../other.cgi'
                  : 'AudioStation/${name.toLowerCase()}.cgi',
              'maxVersion': legacy
                  ? 1
                  : name == 'Playlist'
                  ? playlistVersion
                  : 3,
            },
        });
      }
      if (api == 'Auth') {
        expect(request.method, 'POST');
        expect(request.bodyFields['otp_code'], '012345');
        return _ok({'sid': 'secret', 'synotoken': 'csrf'});
      }
      expect(request.headers['cookie'], 'id=secret');
      expect(request.headers['x-syno-token'], 'csrf');
      if (request.method == 'POST') {
        expect(q['version'], '3');
        expect(q.keys, unorderedEquals(['api', 'method', 'version']));
        expect(api, q['method'] == 'setrating' ? 'Song' : 'Playlist');
        if (write == null) fail('Unexpected write: $api.${q['method']}');
        return write(q['method']!, request.bodyFields);
      }
      expect(request.method, 'GET');
      if (api == 'Info') {
        expect(q['version'], '4');
        expect(q['method'], 'getinfo');
        return info!;
      }
      if (q['sort_by'] == 'random') {
        if (legacy) expect(q['additional'], 'song_tag,song_audio');
        return _ok({
          'songs': [_song(1)],
        });
      }
      return read(api, q);
    }),
  );
  addTearDown(client.close);
  await client.ping();
  return client;
}

void main() {
  final allowed = _ok({
    'privilege': {'playlist_edit': true},
  });
  final success = http.Response('{"success":true}', 200);

  test(
    'DSM: only Playlist v3 and an explicit boolean privilege permit writes',
    () async {
      for (final (version, info) in [
        (0, allowed),
        (2, allowed),
        (3, null),
        (3, http.Response('', 403)),
        (3, _ok({})),
        for (final flag in [false, 1, 'true'])
          (
            3,
            _ok({
              'privilege': {'playlist_edit': flag},
            }),
          ),
      ]) {
        final client = await _connect(
          (api, q) {
            expect(api, 'Playlist');
            expect(q['version'], version == 2 || info == null ? '2' : '3');
            return _ok({
              'playlists': [_personal],
            });
          },
          playlistVersion: version,
          info: info,
        );
        expect(client.playlistsAvailable, version > 0);
        expect(client.starsAvailable, isTrue);
        expect(client.canAddToPlaylists, isFalse);
        final lists = await client.playlists();
        if (version == 0) {
          expect(lists, isEmpty);
          await expectLater(client.playlistSongs(_personal['id']!), _error);
        } else {
          expect(client.canEdit(lists.single), isFalse);
          await expectLater(client.deletePlaylist(lists.single), _error);
        }
        await expectLater(client.createPlaylist('新建'), _error);
        expect(client.playlistsRevision.value, 0);
      }
    },
  );

  test(
    'DSM: personal ownership must be unambiguous even when editing is allowed',
    () async {
      final client = await _connect(
        (api, q) => _ok({
          'playlists': [
            _personal,
            {
              'id': 'playlist_personal_normal/11',
              'name': '个人',
              'library': 'personal',
            },
            {'id': 'playlist_personal_normal/10', 'name': '未知'},
            {..._personal, 'id': 'playlist_shared_normal/1'},
            {..._personal, 'id': 'playlist_personal_smart/1'},
            for (final (i, extra) in [
              {'owner': 'other', 'library': 'personal'},
              {'library': 'shared'},
              {'read_only': true},
              {'isReadOnly': true},
              {'is_predefined': 1},
              {'smart': '1'},
              {'type': 'smart'},
              {'shared': true},
              {'can_edit': false},
            ].indexed)
              {
                ..._personal,
                'id': 'playlist_personal_normal/${20 + i}',
                ...extra,
              },
          ],
        }),
        info: allowed,
      );
      final lists = await client.playlists();
      expect(lists.where(client.canEdit), lists.take(2));
      final song = (await client.randomSongs()).single;
      for (final list in lists.skip(2)) {
        await expectLater(client.addToPlaylist(list, song), _error);
      }
      final cover = CatalogCover(client, 'music_1', '封面', 'artist/one');
      await expectLater(client.addToPlaylist(lists.first, cover), _error);
      await expectLater(client.createPlaylist('新建', song: cover), _error);
      expect(client.playlistsRevision.value, 0);
    },
  );

  test(
    'DSM: five-star writes are independent of playlist rights and serialized',
    () async {
      final writes = <Map<String, String>>[];
      final first = Completer<http.Response>();
      final client = await _connect(
        (_, _) => fail('unexpected GET'),
        write: (method, fields) {
          expect(method, 'setrating');
          writes.add(fields);
          return writes.length == 1 ? first.future : Future.value(success);
        },
      );
      final song = (await client.randomSongs()).single;
      final clearing = client.setStarred(song, false);
      await expectLater(client.setStarred(song, true), _error);
      expect(client.starsRevision.value, 0);
      first.complete(success);
      await clearing;
      expect(client.isStarred(song), isFalse);
      await client.setStarred(song, true);
      expect(client.isStarred(song), isTrue);
      expect(writes, [
        {'id': 'music_1', 'rating': '0'},
        {'id': 'music_1', 'rating': '5'},
      ]);
      expect(client.starsRevision.value, 2);
    },
  );

  test(
    'DSM v3: create, rename, append, remove one repeated entry and delete',
    () async {
      final writes = <Map<String, String>>[];
      final pages = <int>[];
      final id = _personal['id']!;
      final client = await _connect(
        (api, q) {
          expect(api, 'Playlist');
          expect(q['version'], '3');
          if (q['method'] == 'list') {
            return _ok({
              'playlists': [_personal],
            });
          }
          expect(q['method'], 'getinfo');
          expect(q['id'], id);
          expect(q['offset'], isNull);
          expect(q['limit'], isNull);
          expect(
            q['additional'],
            'songs_song_tag,songs_song_audio,songs_song_rating',
          );
          expect(q['songs_limit'], '100');
          final offset = int.parse(q['songs_offset']!);
          pages.add(offset);
          return _ok({
            'playlists': [
              {
                ..._personal,
                'additional': {
                  'songs_total': 3,
                  'songs_offset': offset,
                  'songs': offset == 0 ? [_song(1), _song(2)] : [_song(1)],
                },
              },
            ],
          });
        },
        info: allowed,
        write: (method, fields) {
          writes.add({'method': method, ...fields});
          return success;
        },
      );
      final list = (await client.playlists()).single;
      final snapshot = await client.playlistSongs(id);
      expect(client.canAddToPlaylists, isTrue);
      expect(snapshot.map((s) => s.playlistIndex), [0, 1, 2]);
      await client.createPlaylist(' 空 ');
      await client.createPlaylist('海 & 岸', song: snapshot.first);
      await client.renamePlaylist(list, '换名');
      await client.addToPlaylist(list, snapshot[1]);
      await client.removeFromPlaylist(list, snapshot, 2);
      await client.deletePlaylist(list);
      expect(pages, [0, 2, 0, 2]);
      expect(writes, [
        {'method': 'create', 'name': '空', 'library': 'personal'},
        {
          'method': 'create',
          'name': '海 & 岸',
          'library': 'personal',
          'songs': 'music_1',
        },
        {'method': 'rename', 'id': id, 'new_name': '换名'},
        {
          'method': 'updatesongs',
          'id': id,
          'offset': '-1',
          'limit': '0',
          'songs': 'music_2',
        },
        {
          'method': 'updatesongs',
          'id': id,
          'offset': '2',
          'limit': '1',
          'songs': '',
        },
        {'method': 'delete', 'id': id},
      ]);
      expect(client.playlistsRevision.value, 6);
      expect(client.canEdit(list), isFalse);
    },
  );

  test(
    'DSM: removal rejects permission changes, stale or incomplete snapshots',
    () async {
      var meta = <String, Object>{};
      var extra = <String, Object?>{};
      final client = await _connect((api, q) {
        if (q['method'] == 'list') {
          return _ok({
            'playlists': [_personal],
          });
        }
        return _ok({
          'playlists': [
            {
              ..._personal,
              ...meta,
              'additional': {
                'songs_total': 2,
                'songs_offset': 0,
                'songs': [_song(1), _song(2)],
                ...extra,
              },
            },
          ],
        });
      }, info: allowed);
      final list = (await client.playlists()).single;
      final snapshot = await client.playlistSongs(list.id);
      for (meta in [
        {'owner': 'other'},
        {'readonly': true},
        {'shared': true},
      ]) {
        await expectLater(client.removeFromPlaylist(list, snapshot, 0), _error);
      }
      meta = {};
      for (extra in [
        {'songs_total': null},
        {'songs_offset': null},
        {'songs_offset': 1},
        {
          'songs': [_song(2), _song(1)],
        },
        {
          'songs': [_song(1), {}],
        },
      ]) {
        await expectLater(client.removeFromPlaylist(list, snapshot, 0), _error);
      }
      expect(client.playlistsRevision.value, 0);
    },
  );

  test(
    'DSM: uncertain writes are not retried and cannot advance revisions',
    () async {
      var attempts = 0;
      final client = await _connect(
        (_, _) => fail('unexpected GET'),
        info: allowed,
        write: (method, fields) => switch (++attempts) {
          1 => throw TimeoutException('lost response'),
          2 => http.Response('{"success":false,"error":{"code":106}}', 200),
          3 => http.Response('<html/>', 200),
          _ => fail('unexpected retry'),
        },
      );
      for (var n = 1; n <= 3; n++) {
        await expectLater(client.createPlaylist('新建'), _error);
        expect(attempts, n);
        expect(client.playlistsRevision.value, 0);
      }
    },
  );

  test(
    'artist albums and newest albums use raw DSM offsets and composite IDs',
    () async {
      final client = await _connect((api, q) {
        expect(q['method'], 'list');
        final offset = int.parse(q['offset']!);
        if (api == 'Artist') {
          return _ok({
            'offset': offset,
            'total': 3,
            'artists': offset == 0
                ? [
                    {'name': _artist, 'album_count': '2'},
                    {},
                  ]
                : [
                    {'name': '另一位'},
                  ],
          });
        }
        expect(api, 'Album');
        if (q['artist'] != null) {
          expect(q['artist'], _artist);
        } else {
          expect(q['sort_by'], 'time');
          expect(q['sort_direction'], 'DESC');
          expect(q['limit'], '1');
        }
        return _ok({
          'offset': offset,
          'total': 2,
          'albums': [
            if (offset == 0) _record else {..._record, 'album_artist': '另一张'},
          ],
        });
      });
      expect(client.catalogAvailable, isTrue);
      final artists = await client.artists();
      expect(artists.map((a) => a.name), [_artist, '另一位']);
      expect(artists.first.albumCount, 2);
      final albums = await client.artistAlbums(artists.first.id);
      expect(albums.first.id, isNot(albums.last.id));
      expect(albums.first.year, 2012);
      expect(albums.first.songCount, 3);
      final page = await client.albumPage(newest: true, limit: 1);
      expect(page.albums.single.id, albums.first.id);
      expect(page.hasMore, isTrue);
      expect(page.nextOffset, 1);
      await expectLater(client.artistAlbums(albums.first.id), _error);
      await expectLater(client.albumSongs('album/%ZZ/a/b'), _error);
      await expectLater(client.albumPage(offset: -1), _error);
    },
  );

  test(
    'album song filters round trip all fields and order across discs and pages',
    () async {
      final client = await _connect((api, q) {
        if (api == 'Album') {
          return _ok({
            'albums': [_record],
          });
        }
        expect(api, 'Song');
        expect(q['album'], _album);
        expect(q['artist'], _artist);
        expect(q['album_artist'], '组合/一');
        return _ok({
          'total': 3,
          'offset': q['offset'],
          'songs': q['offset'] == '0'
              ? [_song(1, disc: 2), _song(3)]
              : [_song(2)],
        });
      });
      final album = (await client.albumPage()).albums.single;
      final songs = await client.albumSongs(album.id);
      expect(songs.map((s) => s.trackNumber), [2, 3, 1]);
      expect(songs.map((s) => s.discNumber), [1, 1, 2]);
      expect(songs.every(client.owns), isTrue);
    },
  );

  test(
    'scoped synthetic tracks are for getcover only, never song operations',
    () async {
      final calls = <String>[];
      final client = await _connect((api, q) {
        if (api == 'Album') {
          return _ok({
            'albums': [_record],
          });
        }
        if (api == 'Artist') {
          return _ok({
            'artists': [
              {'name': _artist},
            ],
          });
        }
        expect(api, 'Cover');
        expect(q['method'], 'getcover');
        expect(q['artist_name'], _artist);
        expect(q.containsKey('id'), isFalse);
        if (q['type'] == 'album') {
          expect(q['album_name'], _album);
          expect(q['album_artist_name'], '组合/一');
        }
        calls.add(q['type']!);
        return http.Response.bytes(
          [1],
          200,
          headers: {'content-type': 'image/png'},
        );
      });
      final album = (await client.albumPage()).albums.single;
      final artist = (await client.artists()).single;
      const list = ServerPlaylist(
        id: 'playlist_personal_normal/12',
        name: '个人',
      );
      for (final (id, art) in [
        (album.id, album.coverArt),
        (artist.id, artist.coverArt),
      ]) {
        Track probe(String scope, String? artwork) => Track(
          id: '$scope:$id',
          source: client.source,
          title: '',
          artist: '',
          artworkId: artwork,
          starred: true,
        );
        final track = CatalogCover(client, id, '封面', art);
        expect(client.owns(track), isFalse);
        expect(client.ownsArtwork(track), isTrue);
        expect(await client.artwork(probe(client.accountScope, art)), isNull);
        expect(
          await client.artwork(CatalogCover(client, id, '', 'music_1')),
          isNull,
        );
        expect(await client.artwork(track), [1]);
        expect(await client.artwork(probe('foreign', art)), isNull);
        expect(client.owns(probe(client.accountScope, 'music_1')), isFalse);
        expect(await client.lyrics(track), isNull);
        expect(client.isStarred(track), isFalse);
        await expectLater(client.resolve(track), _error);
        expect(() => client.streamHeaders(track), _error);
        await expectLater(client.setStarred(track, true), _error);
        await expectLater(client.createPlaylist('个人', song: track), _error);
        await expectLater(client.addToPlaylist(list, track), _error);
      }
      expect(calls, ['album', 'artist']);
      expect(client.starsRevision.value, 0);
      expect(client.playlistsRevision.value, 0);
    },
  );

  test(
    'rating filter, index-safe metadata, lyric text and session shutdown',
    () async {
      var lyric = 'https://other.example/file';
      final client = await _connect(
        (api, q) {
          if (api == 'Lyrics') return _ok({'lyrics': lyric});
          expect(api, 'Song');
          expect(q['additional'], contains('song_rating'));
          if (!q.containsKey('rating')) {
            return _ok({
              'songs': [_song(1)],
            });
          }
          expect(q['rating'], '5');
          return _ok({
            'offset': q['offset'],
            'total': 3,
            'songs': q['offset'] == '0'
                ? [_song(1), _song(2, score: 4)]
                : [_song(3)],
          });
        },
        write: (method, fields) {
          expect(method, 'setrating');
          expect(fields, {'id': 'music_1', 'rating': '0'});
          return http.Response('{"success":false,"error":{"code":105}}', 200);
        },
      );
      expect(client.source, MusicSource.audioStation);
      final song = (await client.songPage()).songs.single;
      expect(song.path, isNull);
      expect(song.audioDetails, 'FLAC  ·  999 kbps');
      expect(song.duration, const Duration(milliseconds: 2500));
      expect(client.isStarred(song), isTrue);
      expect(
        client.ratingNotice,
        allOf(contains('5'), contains('0'), contains('原评分')),
      );
      expect((await client.starredSongs()).map((s) => s.title), ['曲 1', '曲 3']);
      await expectLater(client.setStarred(song, false), _error);
      expect(client.isStarred(song), isTrue);
      expect(client.starsRevision.value, 0);
      expect(await client.lyrics(song), isNull);
      lyric = '1\n00:00:01,000 --> 00:00:02,000\n海边';
      expect(await client.lyrics(song), '[00:01.000]海边');
      client.close();
      expect(client.closed, isTrue);
      expect(client.owns(song), isFalse);
      expect(
        client.catalogAvailable ||
            client.starsAvailable ||
            client.canCreatePlaylist,
        isFalse,
      );
      await expectLater(client.resolve(song), _error);
    },
  );

  test(
    'legacy DSM keeps playlist order and raw duplicate positions but cannot edit',
    () async {
      final client = await _connect((api, q) {
        expect(api, 'Playlist');
        if (q['method'] == 'list') {
          return _ok({
            'playlists': [_personal],
          });
        }
        return _ok({
          'playlists': [
            {
              ..._personal,
              'additional': {
                'songs_total': 3,
                'songs_offset': 0,
                'songs': [_song(1), {}, _song(1)],
              },
            },
          ],
        });
      }, legacy: true);
      expect(
        client.catalogAvailable ||
            client.starsAvailable ||
            client.canCreatePlaylist,
        isFalse,
      );
      await expectLater(client.artists(), _error);
      await expectLater(client.starredSongs(), _error);
      final list = (await client.playlists()).single;
      final songs = await client.playlistSongs(list.id);
      expect(songs.map((s) => s.playlistIndex), [0, 2]);
      expect(client.canEdit(list), isFalse);
      await expectLater(client.removeFromPlaylist(list, songs, 1), _error);
      await expectLater(client.deletePlaylist(list), _error);
      await expectLater(client.createPlaylist('新'), _error);
      await expectLater(client.setStarred(songs.first, false), _error);
    },
  );
}
