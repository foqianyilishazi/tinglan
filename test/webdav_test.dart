import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/connections.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/track.dart';
import 'package:openm/core/webdav.dart';

const _host = 'https://dav.example';
const _base = '$_host/music';
const _user = '听众';
const _password = 'fixture-only';

String _item(String href, {bool folder = false, int status = 200}) =>
    '<response><href>$href</href><propstat><prop><resourcetype>'
    '${folder ? '<collection/>' : ''}</resourcetype></prop>'
    '<status>HTTP/1.1 $status Status</status></propstat></response>';

http.Response _listing(List<String> items) => http.Response.bytes(
  utf8.encode(
    '<?xml version="1.0" encoding="utf-8"?>'
    '<multistatus xmlns="DAV:">${items.join()}</multistatus>',
  ),
  207,
  headers: {'content-type': 'application/xml; charset=utf-8'},
);

WebDavClient _dav(
  MockClientHandler handler, {
  String url = _base,
  String user = _user,
  String password = _password,
}) => WebDavClient(
  base: Uri.parse(url),
  username: user,
  password: password,
  client: () => MockClient(handler),
);

void main() {
  test(
    'WebDAV lists M3U files lazily and resolves relative tracks in order',
    () async {
      final calls = <String>[];
      final client = _dav((request) async {
        final path = request.url.pathSegments.join('/');
        calls.add(path);
        expect(request.url.origin, _host);
        expect(request.headers['authorization'], isNotNull);
        expect(request.followRedirects, isFalse);
        if (request.method == 'PROPFIND') {
          return _listing([
            _item('轻%20音乐.M3U8'),
            _item('旧歌.m3u'),
            _item('歌手%20-%20歌.mp3'),
          ]);
        }
        expect(request.method, 'GET');
        return http.Response.bytes(
          utf8.encode(
            [
              '\uFEFF#EXTM3U',
              '#EXTINF:300,歌手 - 歌',
              './歌手%20-%20歌.mp3',
              '../现场/海%20风.flac',
              r'现场\歌手 - 歌.m4a',
              '歌手 - 歌.mp3',
              '../../private/song.mp3',
              'https://other.example/music/外部.mp3',
              '//other.example/share/s.mp3',
              'file:///music/local.mp3',
              '/music/absolute.mp3',
              'nested.m3u',
              '../%2e%2e/outside.mp3',
              '%252e%252e/outside.mp3',
              'a%2Fb.mp3',
              'a%5Cb.mp3',
              'a%FF.mp3',
              'a.mp3?key=private',
            ].join('\r\n'),
          ),
          200,
        );
      });
      final listing = await client.browse(Uri.parse('$_base/专辑/'));
      expect(listing.playlists.map((p) => p.name), ['旧歌', '轻 音乐']);
      expect(calls, ['music/专辑/']);
      final list = listing.playlists.last;
      final tracks = await client.playlistSongs(list.id);
      expect(tracks.map((song) => song.title), ['歌', '海 风', '歌', '歌']);
      expect(tracks.first.id, listing.songs.single.id);
      expect(tracks.first.id, tracks.last.id);
      expect(tracks.every(client.owns), isTrue);
      final stream = await client.resolve(tracks[1]);
      expect(stream.uri.pathSegments, ['music', '现场', '海 风.flac']);
      expect(tracks[1].album, '现场');
      expect(calls, ['music/专辑/', 'music/专辑/轻 音乐.M3U8']);
      final other = _dav((_) async => fail('foreign account'), user: 'other');
      await expectLater(
        other.playlistSongs(list.id),
        throwsA(isA<MusicError>()),
      );
      for (final id in [
        tracks.first.id,
        '${list.id.split(':').first}:../out.m3u',
      ]) {
        await expectLater(client.playlistSongs(id), throwsA(isA<MusicError>()));
      }
      expect(calls, hasLength(2));
    },
  );

  test('WebDAV rejects invalid M3U responses and oversized files', () async {
    for (final response in [
      http.Response.bytes([255], 200),
      http.Response('<html>private</html>', 200),
      http.Response.bytes(List.filled(1024 * 1024 + 1, 65), 200),
      http.Response('', 302, headers: {'location': 'https://other.example/'}),
    ]) {
      final client = _dav(
        (request) async => request.method == 'PROPFIND'
            ? _listing([_item('test.m3u')])
            : response,
      );
      final list = (await client.browse()).playlists.single;
      await expectLater(
        client.playlistSongs(list.id),
        throwsA(isA<MusicError>()),
      );
    }
  });

  test(
    'switching service cancels WebDAV downloads without caching late data',
    () async {
      final home = Directory.systemTemp.createTempSync('openm-dav');
      final db = Library.open(home);
      addTearDown(() {
        db.dispose();
        home.deleteSync(recursive: true);
      });
      final started = Completer<void>();
      final pending = Completer<http.Response>();
      final services = ClientConnections(
        db,
        client: () => MockClient((request) async {
          if (request.method == 'PROPFIND') {
            return _listing([_item('song.wav')]);
          }
          expect(request.headers['authorization'], isNotNull);
          started.complete();
          return pending.future;
        }),
      );
      final connection = await services.probe(
        ServiceProfile(ServiceKind.webdav, _base),
        username: _user,
        secret: _password,
      );
      services.enter(connection);
      final gateway = connection.gateway;
      final song = (await gateway.search(MusicSource.webdav, 'song')).single;
      final fetch = db.downloadTrack(
        song,
        (path) => gateway.download(song, path),
      );
      await started.future;
      services.enter(await services.probe(ServiceProfile.local));
      pending.complete(
        http.Response.bytes(
          [1, 2, 3],
          200,
          headers: {'content-type': 'audio/wav'},
        ),
      );
      await expectLater(fetch, throwsA(isA<MusicError>()));
      expect(db.cachedPath(song), isNull);
      expect(db.downloading(song), isFalse);
      expect(File(db.cachePath(song)).parent.listSync(), isEmpty);
    },
  );

  test('WebDAV accepts spaces in the directory but not the authority', () {
    final profile = ServiceProfile(ServiceKind.webdav, '$_host/音乐/My Music/');
    expect(Uri.parse(profile.address).pathSegments, ['音乐', 'My Music', '']);
    expect(profile.source, MusicSource.webdav);
    for (final address in [
      'https://bad host/path',
      'https://u:p@dav.example/music',
      '$_base?pass=x',
    ]) {
      expect(
        () => ServiceProfile(ServiceKind.webdav, address),
        throwsA(isA<MusicError>()),
      );
    }
  });

  test('leaving during a search cancels remaining PROPFIND requests', () async {
    final pending = Completer<http.Response>();
    final started = Completer<void>();
    var calls = 0;
    final dav = _dav((request) async {
      if (++calls == 1) {
        return _listing([_item('a/', folder: true), _item('b/', folder: true)]);
      }
      started.complete();
      return pending.future;
    });
    final search = dav.search('song');
    await started.future;
    dav.close();
    pending.complete(_listing([_item('song.mp3')]));
    await expectLater(search, throwsA(isA<MusicError>()));
    await expectLater(dav.browse(), throwsA(isA<MusicError>()));
    expect(calls, 2);
  });

  test(
    'large listings stay browsable; search bounds its result count',
    () async {
      final server = _dav(
        (_) async => _listing([
          _item('/music/', folder: true),
          for (var i = 0; i < 800; i++) _item('现场%20$i.m4a'),
        ]),
      );
      await server.ping();
      expect((await server.browse()).songs, hasLength(800));
      expect(await server.search('现场'), hasLength(100));
    },
  );

  test(
    'sidecars are optional, limited to valid filenames in the same directory',
    () async {
      var calls = 0;
      final server = _dav((request) async {
        calls++;
        if (request.method == 'PROPFIND') {
          return _listing([
            _item('wind.mp3'),
            _item('wind.png'),
            _item('wind.lrc'),
          ]);
        }
        return http.Response(
          '<html>login</html>',
          request.url.path.endsWith('.png') ? 404 : 200,
          headers: {'content-type': 'text/html'},
        );
      });
      final song = (await server.browse()).songs.single;
      expect(await server.lyrics(song), isNull);
      expect(await server.artwork(song), isNull);
      final restored = Track(
        id: song.id,
        source: song.source,
        title: song.title,
        artist: song.artist,
        artworkId: '../cover.jpg',
        lyricId: 'https://other.example/song.lrc',
      );
      expect(await server.lyrics(restored), isNull);
      expect(await server.artwork(restored), isNull);
      expect(calls, 3);
    },
  );

  test('Basic PROPFIND, nested folder, stream, lyrics and artwork', () async {
    final calls = <String>[];
    final basic = 'Basic ${base64Encode(utf8.encode('$_user:$_password'))}';
    final dav = _dav((request) async {
      expect(request.followRedirects, isFalse);
      expect(request.url.origin, _host);
      expect(request.url.hasQuery, isFalse);
      expect(request.headers['authorization'], basic);
      final path = request.url.pathSegments.join('/');
      calls.add(path);
      if (request.method == 'GET') {
        if (path.endsWith('.LRC')) {
          return http.Response.bytes(utf8.encode('[00:01]歌词'), 200);
        }
        expect(path, 'music/新 专辑/cover.jpg');
        return http.Response.bytes(
          [1, 2, 3],
          200,
          headers: {'content-type': 'image/jpeg'},
        );
      }
      expect(request.method, 'PROPFIND');
      expect(request.headers['depth'], '1');
      expect(request.body, contains('resourcetype'));
      if (path == 'music/') {
        return _listing([
          _item('/music/', folder: true),
          _item('新%20专辑/', folder: true),
          _item('.hidden/', folder: true),
          _item('cover.jpg'),
        ]);
      }
      expect(path, 'music/新 专辑/');
      return _listing([
        _item('$_host/music/新%20专辑/', folder: true),
        _item('/music/新%20专辑/歌手%20-%20歌%2B曲%23.FLaC'),
        _item('歌手 - 歌+曲%23.FLaC'),
        _item('歌手 - 歌+曲%23.LRC'),
        _item('cover.jpg'),
        _item('note.txt'),
      ]);
    });
    await dav.ping();
    final root = await dav.browse();
    expect(root.folders.single.name, '新 专辑');
    expect(root.songs, isEmpty);
    expect(calls, ['music/']);
    final folder = await dav.browse(root.folders.single.uri);
    final song = folder.songs.single;
    expect(song.source, MusicSource.webdav);
    expect(song.artist, '歌手');
    expect(song.title, '歌+曲#');
    expect(song.album, '新 专辑');
    expect(song.id, isNot(contains(_host)));
    expect(song.id, isNot(contains(_password)));
    expect(dav.streamHeaders(song)['Authorization'], basic);
    final stream = await dav.resolve(song);
    expect(stream.uri.pathSegments, ['music', '新 专辑', '歌手 - 歌+曲#.FLaC']);
    expect(stream.uri.hasFragment, isFalse);
    expect(stream.uri.hasQuery, isFalse);
    expect(await dav.artwork(song), [1, 2, 3]);
    expect(await dav.lyrics(song), '[00:01]歌词');
    expect(calls.length, 4);
  });

  test(
    'anonymous depth-one search uses the configured directory and sidecars',
    () async {
      var count = 0;
      final server = _dav(
        (request) async {
          count++;
          expect(request.headers.containsKey('authorization'), isFalse);
          expect(request.url.pathSegments.first, 'My Music');
          final child = request.url.pathSegments.length > 2;
          return _listing([
            _item(request.url.path, folder: true),
            if (!child) _item('Live/', folder: true),
            if (child) ...[
              _item('House.mp3'),
              _item('HOUSE.png'),
              _item('Folder.JPG'),
              _item('noextension'),
              _item('mp3'),
              _item('.song.mp3'),
            ],
          ]);
        },
        url: '$_host/My Music',
        user: '',
        password: '',
      );
      expect(await server.search(' '), isEmpty);
      expect(count, 0);
      final result = (await server.search('hoUSE')).single;
      expect(result.artworkId, 'HOUSE.png');
      expect(server.streamHeaders(result), isEmpty);
      expect((await server.search('live')).single.key, result.key);
      expect((await server.randomSongs()).single.key, result.key);
      expect(count, 6);
    },
  );

  test(
    'rejects out-of-directory or invalid entries and untrusted restored IDs',
    () async {
      var requests = 0;
      final server = _dav((request) async {
        requests++;
        return _listing([
          _item('/music/', folder: true),
          _item('https://other.example/music/foreign.mp3'),
          _item('//dav.example:9443/music/foreign.mp3'),
          _item('/music-extra/song.mp3'),
          _item('../song.mp3'),
          _item('a/b.mp3'),
          _item('bad.mp3?x=1'),
          _item('bad.mp3#fragment'),
          _item('a%2Fb.mp3'),
          _item('a%255Cb.mp3'),
          _item('a%00b.mp3'),
          _item('denied.mp3', status: 403),
          _item('available.mp3'),
        ]);
      });
      final song = (await server.browse()).songs.single;
      expect(song.title, 'available');
      final other = _dav((_) async => fail('invalid account'), user: 'other');
      expect(other.owns(song), isFalse);
      expect(() => other.streamHeaders(song), throwsA(isA<MusicError>()));
      for (final suffix in [
        '..%2Fsecret.mp3',
        '%2e%2e/s.mp3',
        '%252e%252e/s.mp3',
        '/outside.mp3',
        'a%5Cb.mp3',
        '%ZZ.mp3',
        'bad.wav?x=1',
      ]) {
        final restored = Track(
          id: '${song.id.split(':').first}:$suffix',
          title: 'song',
          artist: 'a',
          source: MusicSource.webdav,
        );
        expect(server.owns(restored), isFalse, reason: suffix);
        await expectLater(server.resolve(restored), throwsA(isA<MusicError>()));
      }
      for (final path in [
        '$_host/else/',
        '$_host/music-old/',
        'https://other.example/music/',
        '$_base/sub/?key=x',
      ]) {
        await expectLater(
          server.browse(Uri.parse(path)),
          throwsA(isA<MusicError>()),
        );
      }
      expect(requests, 1);
    },
  );

  test(
    'rejects redirects, non-DAV pages, bad auth and invalid XML without leaking bodies',
    () async {
      for (final response in [
        http.Response('private', 401),
        http.Response(
          'private',
          302,
          headers: {'location': 'https://other.example/'},
        ),
        http.Response('<html>private</html>', 200),
        http.Response('<!DOCTYPE bad><multistatus xmlns="DAV:"/>', 207),
        http.Response('<invalid', 207),
        _listing([_item('/music/')]),
      ]) {
        final server = _dav((_) async => response);
        await expectLater(
          server.ping(),
          throwsA(
            isA<MusicError>().having(
              (e) => e.message,
              'message',
              isNot(contains('private')),
            ),
          ),
        );
      }
      for (final url in [
        'http://dav.example',
        'https://me@dav.example',
        '$_base/?key=1',
      ]) {
        expect(
          () => _dav((_) async => fail('invalid URI'), url: url),
          throwsA(isA<MusicError>()),
        );
      }
      expect(
        () => _dav((_) async => fail('partial credentials'), user: ''),
        throwsA(isA<MusicError>()),
      );
    },
  );

  test(
    'search bounds traversal; direct navigation beyond the scan stays available',
    () async {
      int calls = 0;
      final server = _dav((request) async {
        calls++;
        final root = request.url.path == '/music/';
        return _listing([
          _item(request.url.path, folder: true),
          if (root)
            for (int i = 0; i < 60; i++) _item('album$i/', folder: true),
          if (request.url.path == '/music/album9/') _item('track.wav'),
        ]);
      });
      expect(await server.search('track'), isEmpty);
      expect(calls, 24);
      final found = await server.browse(Uri.parse('$_base/album9/'));
      expect(found.songs.single.title, 'track');
    },
  );

  test('accepts prefixed DAV XML for an empty root collection', () async {
    final server = _dav(
      (request) async => http.Response(
        '<D:multistatus xmlns:D="DAV:"><D:response><D:href>/</D:href>'
        '<D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>'
        '<D:status>HTTP/2 200</D:status></D:propstat></D:response></D:multistatus>',
        207,
      ),
      url: _host,
    );
    expect((await server.browse()).songs, isEmpty);
  });
}
