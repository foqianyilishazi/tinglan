import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/media_browser.dart';
import 'package:openm/core/music_server.dart';
import 'package:openm/core/server_lyrics.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/track.dart';

const _song = {
  'Id': 's1',
  'Type': 'Audio',
  'Name': '云',
  'AlbumId': 'a',
  'Artists': ['甲', '乙'],
  'IndexNumber': 3,
  'ParentIndexNumber': 2,
  'MediaSources': [
    {'Container': 'FLAC', 'Bitrate': 990000},
  ],
};
const _list = {
  'Id': 'p',
  'Type': 'Playlist',
  'Name': '和声',
  'MediaType': 'Audio',
  'CanDelete': true,
  'ChildCount': 2,
};
http.Response _json(Object value) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), 200);
http.Response _items(List rows, {int? total}) =>
    _json({'Items': rows, 'TotalRecordCount': ?total});
Future<MediaBrowserClient> _connect(
  ServiceKind kind,
  MockClientHandler handle,
) async {
  final client = MediaBrowserClient(
    kind: kind,
    base: Uri.parse('https://test.example/music'),
    username: '听众',
    password: '',
    client: () => MockClient((r) async {
      expect(r.url.origin, 'https://test.example');
      expect(r.followRedirects, isFalse);
      if (r.url.path.endsWith('/AuthenticateByName')) {
        return _json({
          'User': {'Id': 'user'},
          'AccessToken': 'mock-session',
        });
      }
      expect(r.url.toString(), isNot(contains('mock-session')));
      expect(r.headers.values.any((v) => v.contains('mock-session')), isTrue);
      return handle(r);
    }),
  );
  addTearDown(client.close);
  await client.ping();
  return client;
}

void main() {
  final rejected = throwsA(isA<MusicError>());
  for (final kind in [ServiceKind.jellyfin, ServiceKind.emby]) {
    final emby = kind == ServiceKind.emby;
    final root = emby ? '/music/emby' : '/music';
    final items = emby ? '$root/Users/user/Items' : '$root/Items';
    test(
      '${kind.label}: paged artists, newest albums and multi-disc songs',
      () async {
        final client = await _connect(kind, (r) async {
          final q = r.url.queryParameters;
          if (r.url.path == '$root/Items/a/Images/Primary') {
            return http.Response.bytes([20], 200);
          }
          if (r.url.path == '$root/Artists/AlbumArtists') {
            expect(q['UserId'], 'user');
            return _items([
              {'Id': 'ar${q['StartIndex']}', 'Name': '甲', 'AlbumCount': 2},
            ], total: 2);
          }
          expect(r.url.path, items);
          if (q['IncludeItemTypes'] == 'MusicAlbum') {
            if (q['ArtistIds'] != null) return _items([]);
            if (q['AlbumArtistIds'] == null) {
              expect(
                (q['SortBy'], q['SortOrder']),
                ('DateCreated', 'Descending'),
              );
              expect((q['StartIndex'], q['Limit']), ('10', '1'));
            } else {
              expect(q['AlbumArtistIds'], 'ar0');
            }
            return _items([
              {
                'Id': 'a',
                'Name': '海',
                'Artists': ['甲'],
                'ChildCount': 3,
                'ProductionYear': 2025,
              },
            ], total: q['AlbumArtistIds'] == null ? 12 : 1);
          }
          expect(q['ParentId'], 'a');
          expect(q['SortBy'], 'ParentIndexNumber,IndexNumber');
          return _items([
            {
              ..._song,
              'UserData': {'IsFavorite': true},
            },
          ]);
        });
        await client.catalog.loadArtists();
        expect(client.catalog.artists.map((a) => a.id), ['ar0', 'ar1']);
        expect(client.catalog.artists.first.albumCount, 2);
        final page = await client.albumPage(offset: 10, limit: 1, newest: true);
        expect((page.hasMore, page.nextOffset), (true, 11));
        final album = (await client.artistAlbums('ar0')).single;
        expect(album, page.albums.single);
        expect(
          (album.year, album.songCount, album.artist, album.coverArt),
          (2025, 3, '甲', 'a'),
        );
        final track = (await client.albumSongs(album.id)).single;
        expect(
          (
            track.fileFormat,
            track.bitrateKbps,
            track.trackNumber,
            track.discNumber,
          ),
          ('flac', 990, 3, 2),
        );
        expect(client.isStarred(track), isTrue);
        expect(await client.artwork(track), [20]);
        await expectLater(client.albumSongs('../foreign'), rejected);
      },
    );

    test(
      '${kind.label}: favorites use the correct API and stale reads cannot revert writes',
      () async {
        final writes = <String>[];
        final stale = Completer<http.Response>();
        final started = Completer<void>();
        var delay = false;
        final client = await _connect(kind, (r) async {
          if (r.method == 'GET') {
            final q = r.url.queryParameters;
            expect((q['Filters'], q['IsFavorite']), ('IsFavorite', 'true'));
            if (delay) {
              started.complete();
              return stale.future;
            }
            return _items([
              {..._song, 'Id': q['StartIndex'] == '0' ? 's1' : 's2'},
            ], total: 2);
          }
          expect(
            r.url.path,
            emby
                ? '$root/Users/user/FavoriteItems/s1'
                : '$root/UserFavoriteItems/s1',
          );
          if (!emby) expect(r.url.queryParameters['UserId'], 'user');
          writes.add(r.method);
          return _json({'IsFavorite': r.method == 'POST'});
        });
        final favorites = await client.starredSongs();
        expect(favorites, hasLength(2));
        final track = favorites.first;
        expect(client.isStarred(track), isTrue);
        delay = true;
        final pending = client.starredSongs();
        await started.future;
        await client.setStarred(track, false);
        stale.complete(_items([_song]));
        await pending;
        expect(client.isStarred(track), isFalse);
        await client.setStarred(track, true);
        expect(writes, ['DELETE', 'POST']);
        expect(client.starsRevision.value, 2);
        expect(client.ratingNotice, isNull);
      },
    );

    test(
      '${kind.label}: guarded edits keep duplicate entries and never replace the playlist',
      () async {
        final writes = <http.Request>[];
        var allowed = true;
        String? second = 'row2';
        final client = await _connect(kind, (r) async {
          if (r.method != 'GET') {
            writes.add(r);
            return http.Response('', 204);
          }
          if (r.url.path == items) {
            if (r.url.queryParameters['Ids'] == 'p') {
              return _items([
                {..._list, 'CanDelete': allowed},
              ]);
            }
            return _items([
              _list,
              {..._list, 'Id': 'foreign', 'OwnerUserId': 'them'},
              {..._list, 'Id': 'locked', 'IsReadOnly': true},
              {'Id': 'unknown', 'Name': '读', 'Type': 'Playlist'},
            ]);
          }
          if (emby && r.url.path == '$root/Users/user/Items/p') {
            return _json({..._list, 'Overview': 'keep'});
          }
          expect(r.url.path, '$root/Playlists/p/Items');
          final first = r.url.queryParameters['StartIndex'] == '0';
          return _items([
            {..._song, 'PlaylistItemId': first ? 'row1' : second},
          ], total: 2);
        });
        final lists = await client.playlists();
        final list = lists.first;
        expect(lists.where(client.canEdit), [list]);
        for (final other in [
          ...lists.skip(1),
          const ServerPlaylist(id: 'p', name: 'copy'),
        ]) {
          await expectLater(client.deletePlaylist(other), rejected);
        }
        final songs = await client.playlistSongs('p');
        expect(songs.map((s) => s.playlistIndex), [0, 1]);
        expect(songs.map((s) => s.playlistEntryId), ['row1', 'row2']);
        expect(songs.first.key, songs.last.key);
        allowed = false;
        await expectLater(client.removeFromPlaylist(list, songs, 1), rejected);
        allowed = true;
        for (final id in ['changed', 'row1', null]) {
          second = id;
          await expectLater(
            client.removeFromPlaylist(list, songs, 1),
            rejected,
          );
        }
        expect(writes, isEmpty);
        second = 'row2';
        await client.removeFromPlaylist(list, songs, 1);
        expect(writes.single.url.queryParameters, {'EntryIds': 'row2'});
        await client.addToPlaylist(list, songs.first);
        expect(writes.last.url.queryParameters, {
          'Ids': 's1',
          'UserId': 'user',
        });
        await client.createPlaylist(' 首曲 ', song: songs.first);
        expect(writes.last.url.queryParameters['Name'], '首曲');
        if (!emby) expect(jsonDecode(writes.last.body)['IsPublic'], false);
        await client.renamePlaylist(list, '更名');
        expect(jsonDecode(writes.last.body), {
          if (emby) ..._list,
          if (emby) 'Overview': 'keep',
          'Name': '更名',
        });
        await client.deletePlaylist(list);
        expect(client.canEdit(list), isFalse);
        expect(writes.map((r) => '${r.method} ${r.url.path}'), [
          'DELETE $root/Playlists/p/Items',
          'POST $root/Playlists/p/Items',
          'POST $root/Playlists',
          emby ? 'POST $root/Items/p' : 'POST $root/Playlists/p',
          'DELETE $root/Items/p',
        ]);
        expect(client.playlistsRevision.value, 5);
      },
    );
  }

  test(
    'no automatic write retry or revision bump on timeout, HTML, concurrent write or disconnect',
    () async {
      final pending = Completer<http.Response>();
      final started = Completer<void>();
      var writes = 0;
      final client = await _connect(ServiceKind.jellyfin, (r) async {
        if (r.method == 'GET') return _items([_song]);
        if (++writes == 1) throw TimeoutException('test');
        if (writes == 2) return http.Response('<html>login</html>', 200);
        started.complete();
        return pending.future;
      });
      final track = (await client.randomSongs()).single;
      await expectLater(client.setStarred(track, true), rejected);
      expect(writes, 1);
      await expectLater(client.setStarred(track, true), rejected);
      final saving = client.setStarred(track, true);
      await started.future;
      await expectLater(client.setStarred(track, true), rejected);
      expect(client.starsRevision.value, 0);
      client.close();
      pending.complete(http.Response('', 204));
      await expectLater(saving, rejected);
      await expectLater(client.setStarred(track, true), rejected);
      expect(writes, 3);
    },
  );

  test(
    'Emby ignores delivery URLs and binary subtitles, builds a local text stream',
    () async {
      var calls = 0;
      final client = await _connect(ServiceKind.emby, (r) async {
        if (r.url.path.endsWith('/Items')) return _items([_song]);
        if (r.url.path.endsWith('/Items/s1')) {
          return _json({
            'Id': 's1',
            'MediaSources': [
              {
                'Id': '../other',
                'MediaStreams': [
                  {'Type': 'Subtitle', 'Index': 0, 'Codec': 'lrc'},
                ],
              },
              {
                'Id': 'source',
                'MediaStreams': [
                  {'Type': 'Subtitle', 'Index': 1, 'Codec': 'pgs'},
                  {
                    'Type': 'Subtitle',
                    'Index': 2,
                    'Codec': 'subrip',
                    'DeliveryUrl': 'https://other.example/file',
                  },
                ],
              },
            ],
          });
        }
        calls++;
        expect(
          r.url.path,
          '/music/emby/Items/s1/source/Subtitles/2/Stream.srt',
        );
        return http.Response.bytes(
          utf8.encode('1\r\n00:01:02,034 --> 00:01:04,500\r\n<i>雨</i>\r\n夜'),
          200,
        );
      });
      expect(
        await client.lyrics((await client.randomSongs()).single),
        '[01:02.034]雨 夜',
      );
      expect(calls, 1);
    },
  );

  test(
    'WebVTT, LRC and plain lyrics parse; error documents and invalid bytes do not',
    () {
      String? parse(String text) => serverLyrics(utf8.encode(text));
      expect(
        parse(
          'WEBVTT\n\n01:02:03.4 --> 01:02:06.0\n声\n\n02:03.45 --> 02:04.00\n音',
        ),
        '[62:03.400]声\n[02:03.450]音',
      );
      expect(parse('[00:01]第一句'), '[00:01]第一句');
      expect(parse('  纯文本  '), '纯文本');
      for (final invalid in [
        '<html>error</html>',
        '{"error":1}',
        'https://other.example/a.lrc',
        'WEBVTT',
        'a\x00b',
      ]) {
        expect(parse(invalid), isNull);
      }
      expect(serverLyrics([0xff]), isNull);
    },
  );
}
