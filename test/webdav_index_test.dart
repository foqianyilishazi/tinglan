import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/music_server.dart';
import 'package:openm/core/server_index.dart';
import 'package:openm/core/track.dart';
import 'package:openm/core/webdav.dart';
import 'package:sqlite3/sqlite3.dart';

const _origin = 'https://nas.example';
const _root = '/private-root/';
const _user = 'index-listener';
const _password = 'test-secret';
const _profile = 'profile-digest';

String _item(String href, {bool folder = false, int status = 200}) =>
    '<response><href>$href</href><propstat><prop><resourcetype>'
    '${folder ? '<collection/>' : ''}</resourcetype></prop>'
    '<status>HTTP/2 $status</status></propstat></response>';

http.Response _listing(
  List<String> rows, {
  Map<String, String> headers = const {},
}) => http.Response.bytes(
  utf8.encode(
    '<multistatus xmlns="DAV:">${_item('./', folder: true)}'
    '${rows.join()}</multistatus>',
  ),
  207,
  headers: headers,
);

void main() {
  late Database db;
  late ServerIndex index;
  late WebDavClient dav;
  late MockClientHandler respond;
  final calls = <String>[];
  final basic = 'Basic ${base64Encode(utf8.encode('$_user:$_password'))}';

  setUp(() {
    db = sqlite3.openInMemory();
    index = ServerIndex(db);
    calls.clear();
    respond = (_) async => _listing([_item('old.mp3')]);
    dav = WebDavClient(
      base: Uri.parse('$_origin$_root'),
      username: _user,
      password: _password,
      client: () => MockClient((request) {
        calls.add(request.url.path);
        expect(request.url.origin, _origin);
        expect(request.url.path, startsWith(_root));
        expect(request.url.userInfo, isEmpty);
        expect(request.url.hasQuery || request.url.hasFragment, isFalse);
        expect(request.followRedirects, isFalse);
        expect(request.headers['authorization'], basic);
        if (request.method == 'GET') {
          expect(request.url.path.toLowerCase(), endsWith('.lrc'));
        } else {
          expect(request.method, 'PROPFIND');
          expect(request.headers['depth'], '1');
          expect(request.body, contains('resourcetype'));
        }
        return respond(request);
      }),
    );
  });

  tearDown(() {
    dav.close();
    index.dispose();
    db.dispose();
  });

  Future<IndexChanges?> sync({
    bool Function()? cancelled,
    void Function(int)? progress,
  }) => index.sync(
    _profile,
    dav,
    cancelled: cancelled ?? () => false,
    progress: progress ?? (_) {},
  );

  Future<List<Track>> read([String query = '']) =>
      index.browse(_profile, dav, query: query).takeNext();

  test(
    'fresh Depth 1 scan exceeds search limits, batches and deduplicates',
    () async {
      expect(dav, isA<IndexableServer>());
      expect(dav.source, MusicSource.webdav);
      expect(dav.closed, isFalse);
      await dav.ping();
      respond = (request) async {
        final path = request.url.path;
        if (path == _root) {
          return _listing([
            for (var i = 0; i < 800; i++) _item('song$i.mp3'),
            _item('$_origin${_root}song%30.mp3'),
            for (var i = 0; i < 30; i++) _item('d$i/', folder: true),
            _item('$_root%649/', folder: true),
            _item('music.m3u8'),
          ]);
        }
        if (path == '${_root}d9/') {
          return _listing([_item('live/', folder: true)]);
        }
        if (path == '${_root}d9/live/') return _listing([_item('last.aac')]);
        return _listing([]);
      };
      final progress = <int>[];
      expect(await sync(progress: progress.add), (written: 801, removed: 0));
      expect(progress, [for (var i = 1; i <= 8; i++) i * 100, 801]);
      expect(calls.first, _root);
      expect(calls.skip(1).toSet(), hasLength(32));
      expect(calls, hasLength(33));
      expect(calls.last, '${_root}d9/live/');
      expect((await read('last')).single.fileFormat, 'aac');
      expect(await read('old'), isEmpty);
    },
  );

  test(
    'only canonical direct children can receive credentials or enter the index',
    () async {
      respond = (request) async => _listing([
        _item(request.url.path, folder: true),
        _item(_root, folder: true),
        _item('../', folder: true),
        for (final bad in [
          'https://other.example${_root}foreign',
          'https://user@nas.example${_root}credentials',
          '//nas.example:9443${_root}port',
          '/private-root-other/neighbor',
          'child/deeper',
          'bad?token=secret',
          'bad#fragment',
          'a%2Fb',
          'a%255Cb',
          'a%00b',
          '%252e%252e',
          'a/%2e%2E/escaped',
          '../private-root/escaped',
          '.hidden',
        ]) ...[_item('$bad/', folder: true), _item('$bad.mp3')],
        if (request.url.path == _root) ...[
          _item('valid/', folder: true),
          _item('$_origin$_root%76alid', folder: true),
        ] else ...[
          _item('ok.wav'),
          _item('./ok.wav'),
        ],
      ]);
      expect(await sync(), (written: 1, removed: 0));
      expect(calls, [_root, '${_root}valid/']);
      final song = (await read()).single;
      expect(song.id, '${dav.accountScope}:valid/ok.wav');
      expect(song.artist, '未知歌手');
      expect(song.album, 'valid');
      expect(await sync(), (written: 0, removed: 0));
    },
  );

  test(
    'interactive browse, search and random keep their smaller budgets',
    () async {
      respond = (request) async => request.url.path == _root
          ? _listing([
              for (var i = 0; i < 30; i++) _item('d$i/', folder: true),
              for (var i = 0; i < 101; i++) _item('song$i.wav'),
              _item('denied.mp3', status: 403),
            ])
          : _listing([]);
      await dav.ping();
      expect((await dav.browse()).songs, hasLength(101));
      expect(calls, [_root]);
      expect(await dav.search('SONG'), hasLength(100));
      expect(await dav.randomSongs(), hasLength(30));
      calls.clear();
      expect(await dav.search('absent'), isEmpty);
      expect(calls, hasLength(24));
    },
  );

  test(
    'indexed directory metadata, scoped IDs and same-stem LRC survive SQLite',
    () async {
      respond = (request) async {
        if (request.method == 'GET') {
          return http.Response.bytes(utf8.encode('[00:01]歌词'), 200);
        }
        return switch (request.url.pathSegments.length) {
          2 => _listing([_item('乐队/', folder: true), _item('root.ogg')]),
          3 => _listing([_item('新%20专辑/', folder: true)]),
          _ => _listing([
            _item('北%20风%23.FLaC'),
            _item('北%20风%23.LrC'),
            _item('cover.jpg'),
            _item('嘉宾 - Outro.Opus'),
          ]),
        };
      };
      expect(await sync(), (written: 3, removed: 0));
      final song = (await read('乐队')).single;
      expect(song.title, '北 风#');
      expect(song.artist, '乐队');
      expect(song.album, '新 专辑');
      expect(song.fileFormat, 'flac');
      expect(song.path, isNull);
      expect(song.artworkId, 'cover.jpg');
      expect(song.lyricId, '北 风#.LrC');
      expect(dav.owns(song), isTrue);
      final stream = (await dav.resolve(song)).uri;
      expect(stream.pathSegments, ['private-root', '乐队', '新 专辑', '北 风#.FLaC']);
      final guest = (await read('outro')).single;
      expect(guest.artist, '嘉宾');
      expect(guest.title, 'Outro');
      expect(guest.fileFormat, 'opus');
      expect(await read('private-search-term'), isEmpty);
      expect(calls, hasLength(3));
      final stored = db
          .select('SELECT * FROM server_index')
          .map((row) => row.values.join())
          .join();
      for (final secret in [
        _user,
        _password,
        basic,
        _origin,
        'private-root',
        'private-search-term',
      ]) {
        expect(stored, isNot(contains(secret)));
      }
      expect(await dav.lyrics(song), '[00:01]歌词');
      expect(calls.last, stream.path.replaceFirst('.FLaC', '.LrC'));
      expect(guest.lyricId, isNull);
      expect(await dav.lyrics(guest), '[00:01]歌词');
      expect(
        calls.last,
        (await dav.resolve(guest)).uri.path.replaceFirst('.Opus', '.lrc'),
      );
      for (final name in [
        'wrong.lrc',
        '../北 风#.lrc',
        'https://other.example/s.lrc',
      ]) {
        final forged = Track(
          id: song.id,
          source: song.source,
          title: song.title,
          artist: song.artist,
          lyricId: name,
        );
        expect(await dav.lyrics(forged), isNull);
      }
      expect(calls, hasLength(5));
    },
  );

  test('failed or incomplete subtrees cannot replace a prior snapshot', () async {
    await sync();
    final before = index.status(_profile, dav);
    for (final bad in [
      http.Response('', 302, headers: {'location': 'https://other.example/'}),
      http.Response('denied', 403),
      http.Response('<multistatus xmlns="DAV:"><response>', 207),
      http.Response('<multistatus xmlns="DAV:"/>', 207),
      http.Response.bytes(List.filled(2097153, 65), 207),
      _listing([], headers: {'content-range': 'bytes 0-9/500'}),
      _listing([], headers: {'content-length': '1000'}),
      _listing([], headers: {'link': '<https://other.example/>; rel="next"'}),
      _listing(['<error><number-of-matches-within-limits/></error>']),
      _listing([_item('partial.mp3', status: 206)]),
      _listing([_item('broken.mp3', status: 403)]),
      _listing([_item('a.mp3'), '<response/>']),
      _listing([_item('same'), _item('same/', folder: true)]),
      _listing([
        '<response><href>./</href><status>HTTP/1.1 507 Insufficient Storage</status></response>',
      ]),
    ]) {
      respond = (request) async => request.url.path == _root
          ? _listing([_item('new.mp3'), _item('child/', folder: true)])
          : bad;
      await expectLater(sync(), throwsA(isA<MusicError>()));
      expect(index.status(_profile, dav), before);
      expect((await read()).single.title, 'old');
    }
    respond = (_) async => _listing([]);
    expect(await sync(), (written: 0, removed: 1));
  });

  test(
    'a never-ending child alias or oversized path fails rather than truncating',
    () async {
      await sync();
      final before = index.status(_profile, dav);
      calls.clear();
      respond = (_) async => _listing([_item('loop/', folder: true)]);
      await expectLater(sync(), throwsA(isA<MusicError>()));
      expect(calls, hasLength(65));
      respond = (_) async => _listing([_item('${'a' * 4097}.mp3')]);
      await expectLater(sync(), throwsA(isA<MusicError>()));
      expect(index.status(_profile, dav), before);
      expect((await read()).single.title, 'old');
    },
  );

  test(
    'the folder budget includes queued children, not just requests',
    () async {
      await sync();
      calls.clear();
      respond = (_) async => _listing([
        for (var i = 0; i < 10000; i++) _item('d$i/', folder: true),
      ]);
      await expectLater(
        sync(),
        throwsA(
          isA<MusicError>().having(
            (error) => error.message,
            'limit',
            contains('曲库过大'),
          ),
        ),
      );
      expect(calls, [_root]);
      expect((await read()).single.title, 'old');
    },
  );

  test(
    'cancellation before, between batches and in flight stops further work',
    () async {
      await sync();
      final before = index.status(_profile, dav);
      calls.clear();
      await dav.scanIndex(
        cancelled: () => true,
        onBatch: (_) => fail('cancelled'),
      );
      expect(calls, isEmpty);
      var cancel = false;
      respond = (_) async => _listing([
        _item('child/', folder: true),
        for (var i = 0; i < 222; i++) _item('new$i.mp3'),
      ]);
      final counts = <int>[];
      expect(
        await sync(
          cancelled: () => cancel,
          progress: (count) {
            counts.add(count);
            cancel = true;
          },
        ),
        isNull,
      );
      expect(counts, [100]);
      expect(calls, [_root]);
      cancel = false;
      final started = Completer<void>();
      final pending = Completer<http.Response>();
      respond = (_) {
        started.complete();
        return pending.future;
      };
      final scan = sync(cancelled: () => cancel, progress: counts.add);
      await started.future;
      cancel = true;
      pending.complete(
        _listing([_item('late.mp3'), _item('late/', folder: true)]),
      );
      expect(await scan, isNull);
      expect(counts, [100]);
      expect(calls, [_root, _root]);
      expect(index.status(_profile, dav), before);
      expect((await read()).single.title, 'old');
    },
  );

  test(
    'closing even on the final batch cannot commit a partial scan',
    () async {
      await sync();
      final before = index.status(_profile, dav);
      respond = (_) async => _listing([_item('new.mp3')]);
      await expectLater(
        sync(progress: (_) => dav.close()),
        throwsA(isA<MusicError>()),
      );
      expect(dav.closed, isTrue);
      expect(index.status(_profile, dav), before);
      await expectLater(sync(), throwsA(isA<MusicError>()));
      expect(calls, hasLength(2));
    },
  );
}
