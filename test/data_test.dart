import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/lyrics.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/playlist_order.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/track.dart';
import 'package:sqlite3/sqlite3.dart';

// One second, 8 kHz, mono PCM, with no embedded tags.
File makeWave(Directory dir, {String name = '小明 - 晨光'}) {
  final bytes = ByteData(16044);
  void word(int pos, String s) =>
      bytes.buffer.asUint8List().setAll(pos, s.codeUnits);
  void u32(int pos, int n) => bytes.setUint32(pos, n, Endian.little);
  word(0, 'RIFF');
  u32(4, 16036);
  word(8, 'WAVEfmt ');
  u32(16, 16);
  u32(20, 65537);
  u32(24, 8000);
  u32(28, 16000);
  u32(32, 16 * 65536 + 2);
  word(36, 'data');
  u32(40, 16000);
  return File('${dir.path}/$name.wav')
    ..writeAsBytesSync(bytes.buffer.asUint8List());
}

void main() {
  test('导入 WAV 的音轨号和碟号；旧库重新导入可补齐标签且保留喜欢和歌单', () async {
    final home = await Directory.systemTemp.createTemp('openm-tag-');
    addTearDown(() => home.delete(recursive: true));
    final file = makeWave(home);
    // RIFF id3 chunk, ID3v2.4 with two 4-byte text frames.
    const textFrameHeader = [0, 0, 0, 4, 0, 0, 3];
    final bytes = Uint8List.fromList([
      ...file.readAsBytesSync(),
      ...'id3 '.codeUnits,
      ...[38, 0, 0, 0],
      ...'ID3'.codeUnits,
      ...[4, 0, 0, 0, 0, 0, 28],
      ...'TRCK'.codeUnits,
      ...textFrameHeader,
      ...'7/9'.codeUnits,
      ...'TPOS'.codeUnits,
      ...textFrameHeader,
      ...'2/3'.codeUnits,
    ]);
    ByteData.sublistView(bytes).setUint32(4, bytes.length - 8, Endian.little);
    file.writeAsBytesSync(bytes);
    final db = Library.open(home);
    await db.importFiles([file.path]);
    final song = db.tracks.single;
    expect(song.trackNumber, 7);
    expect(song.discNumber, 2);
    final list = db.createPlaylist('原歌单');
    db.addToPlaylist(list, song);
    db.toggleFavorite(song);
    db.dispose();
    // Reproduce the pre-upgrade schema only in this temporary fixture.
    final old = sqlite3.open('${home.path}/library.sqlite');
    old.execute('DROP TABLE track_numbers');
    old.dispose();
    final reopened = Library.open(home);
    addTearDown(reopened.dispose);
    expect(reopened.playlistTracks(list).single.trackNumber, isNull);
    final result = await reopened.importFiles([file.path]);
    expect(result, (added: 0, duplicates: 1, failed: 0));
    final updated = reopened.playlistTracks(list).single;
    expect(updated.trackNumber, 7);
    expect(updated.discNumber, 2);
    expect(reopened.favorite(updated), isTrue);
  });

  test('在线、缓存和歌单共享音轨号，重开和清除缓存保留标签且按音源隔离', () async {
    final home = await Directory.systemTemp.createTemp('openm-numbers-');
    addTearDown(() => home.delete(recursive: true));
    Track song(MusicSource source, {int? number, int? disc}) => Track(
      id: '42',
      title: '晨光',
      artist: '小明',
      source: source,
      trackNumber: number,
      discNumber: disc,
    );
    final first = song(MusicSource.netease, number: 10, disc: 2);
    final other = song(MusicSource.tencent, number: 3);
    final db = Library.open(home);
    final list = db.createPlaylist('通勤');
    final path = db.cachePath(first);
    File(path).writeAsBytesSync([1]);
    db.cacheTrack(song(first.source), path);
    db.addToPlaylist(list, first);
    db.addToPlaylist(list, other);
    db.setPlaylistOrder(list, PlaylistOrder.track);
    expect(db.tracks.single.trackNumber, 10);
    db.cacheTrack(song(first.source), path);
    db.dispose();
    final reopened = Library.open(home);
    addTearDown(reopened.dispose);
    expect(reopened.tracks.single.discNumber, 2);
    expect(reopened.playlistTracks(list).map((t) => t.trackNumber), [10, 3]);
    final order = reopened.playlistOrder(list);
    expect(order, PlaylistOrder.track);
    expect(
      order.apply(reopened.playlistTracks(list)).map((t) => t.trackNumber),
      [3, 10],
    );
    await reopened.removeCache(first);
    expect(reopened.find(first.key)?.trackNumber, 10);
    expect(reopened.find(first.key)?.discNumber, 2);
    expect(reopened.find(other.key)?.discNumber, isNull);
    reopened.deletePlaylist(list);
    expect(reopened.playlistOrder(list), PlaylistOrder.original);
  });

  test('服务器歌单排序按服务账号和歌单 ID 持久化隔离', () async {
    final home = await Directory.systemTemp.createTemp('openm-server-order-');
    addTearDown(() => home.delete(recursive: true));
    var db = Library.open(home);
    Gateway gateway() => Gateway(
      () => 'https://demo.example',
      loadPlaylistOrder: db.serverPlaylistOrder,
      savePlaylistOrder: db.setServerPlaylistOrder,
      discardPlaylistOrder: db.deleteServerPlaylistOrder,
    );

    var session = gateway();
    session.configurePlaylistScope('navidrome:account-a');
    session.setPlaylistOrder('same-id', PlaylistOrder.title);
    session.setPlaylistOrder('other-id', PlaylistOrder.track);
    expect(session.playlistOrder('same-id'), PlaylistOrder.title);
    expect(session.playlistOrder('other-id'), PlaylistOrder.track);
    session.configurePlaylistScope('navidrome:account-b');
    expect(session.playlistOrder('same-id'), PlaylistOrder.original);
    session.setPlaylistOrder('same-id', PlaylistOrder.artist);
    session.close();
    session.setPlaylistOrder('same-id', PlaylistOrder.newest);
    expect(session.playlistOrder('same-id'), PlaylistOrder.original);
    db.dispose();

    db = Library.open(home);
    addTearDown(db.dispose);
    session = gateway();
    addTearDown(session.close);
    session.configurePlaylistScope('navidrome:account-a');
    expect(session.playlistOrder('same-id'), PlaylistOrder.title);
    expect(session.playlistOrder('other-id'), PlaylistOrder.track);
    session.configurePlaylistScope('navidrome:account-b');
    expect(session.playlistOrder('same-id'), PlaylistOrder.artist);
    session.removePlaylistOrder('same-id');
    expect(session.playlistOrder('same-id'), PlaylistOrder.original);
    session.configurePlaylistScope('navidrome:account-a');
    expect(session.playlistOrder('same-id'), PlaylistOrder.title);
  });

  test('服务器歌单排序不存文件路径，忘记服务器只清除对应排序', () async {
    final home = await Directory.systemTemp.createTemp('openm-order-forget-');
    addTearDown(() => home.delete(recursive: true));
    final db = Library.open(home);
    addTearDown(db.dispose);
    const id = 'folder/commute.m3u8';
    final first = ServiceProfile(ServiceKind.webdav, 'https://one.example/');
    final other = ServiceProfile(ServiceKind.webdav, 'https://two.example/');
    for (final profile in [first, other]) {
      final scope = '${profile.key}:user';
      db.rememberService(profile, historyScope: scope);
      db.setServerPlaylistOrder(scope, id, PlaylistOrder.title);
    }
    final raw = sqlite3.open(
      '${home.path}/library.sqlite',
      mode: OpenMode.readOnly,
    );
    addTearDown(raw.dispose);
    final paths = raw.select(
      'SELECT 1 FROM settings WHERE instr(name, ?) OR instr(value, ?)',
      [id, id],
    );
    db.forgetProfile(first);
    expect(
      db.serverPlaylistOrder('${first.key}:user', id),
      PlaylistOrder.original,
    );
    expect(
      db.serverPlaylistOrder('${other.key}:user', id),
      PlaylistOrder.title,
    );
    expect(paths, isEmpty);
  });

  test(
    'Rust probes a WAV, SQLite deduplicates, reopens, deletes only its copy',
    () async {
      final home = await Directory.systemTemp.createTemp('openm-');
      addTearDown(() => home.delete(recursive: true));
      final wave = makeWave(home);
      final invalid = File('${home.path}/broken.mp3')
        ..writeAsStringSync('not audio');
      var library = Library.open(home);
      final result = await library.importFiles([
        wave.path,
        wave.path,
        invalid.path,
        '${home.path}/gone.wav',
      ]);
      expect(result, (added: 1, duplicates: 1, failed: 2));
      final song = library.tracks.single;
      expect(song.title, '晨光');
      expect(song.artist, '小明');
      expect(song.duration, const Duration(seconds: 1));
      library.markPlayed(song);
      library.toggleFavorite(song);
      library.gateway = 'https://gateway.example/api';
      library.dispose();
      library = Library.open(home);
      addTearDown(library.dispose);
      expect(library.gateway, 'https://gateway.example/api');
      expect(library.favorite(song), isTrue);
      expect(library.recent?.key, song.key);
      final gateway = Gateway(() => '');
      expect((await gateway.resolve(song)).uri.toFilePath(), song.path);
      library.remove(song);
      expect(library.tracks, isEmpty);
      expect(wave.existsSync(), isTrue);
      await expectLater(gateway.resolve(song), throwsA(isA<MusicError>()));
    },
  );

  test(
    'all providers use encoded query parameters and refresh playback URLs',
    () async {
      for (final source in MusicSource.metingSources) {
        var requests = 0;
        final gateway = Gateway(
          () => 'https://example.org/api',
          client: () => MockClient((request) async {
            final query = request.url.queryParameters;
            expect(query['server'], source.name);
            requests++;
            if (query['type'] == 'search') {
              expect(query['id'], '歌 & 1');
              return http.Response.bytes(
                utf8.encode('[{"id":5,"title":"曲目","track":"03/12","disc":2}]'),
                200,
              );
            }
            expect(query['type'], 'url');
            expect(query['id'], '5');
            return http.Response(
              '{"url":"https://example.org/$requests", "duration":${source == MusicSource.qishui ? 10000 : 10}}',
              200,
            );
          }),
        );
        final track = (await gateway.search(source, ' 歌 & 1 ')).single;
        expect(track.title, '曲目');
        expect(track.trackNumber, 3);
        expect(track.discNumber, 2);
        expect(track.key, '${source.name}:5');
        expect(requests, 1);
        expect(
          (await gateway.resolve(track)).duration,
          const Duration(seconds: 10),
        );
        expect((await gateway.resolve(track)).uri.path, '/3');
      }
    },
  );

  test(
    'unconfigured, invalid credentials, oversized data, and non-HTTPS results are rejected',
    () async {
      for (final invalid in [
        '',
        'http://example.org',
        'https://u:s@example.org',
        'https://example.org?token=X',
      ]) {
        expect(gatewayUri(invalid), isNull);
      }
      const song = Track(
        id: 'a',
        title: 'A',
        artist: 'B',
        source: MusicSource.kugou,
      );
      await expectLater(
        Gateway(() => '').resolve(song),
        throwsA(isA<MusicError>()),
      );
      for (final response in [
        http.Response('', 403),
        http.Response('x' * 1048577, 200),
        http.Response('{"url":"file:///tmp/unsafe"}', 200),
      ]) {
        final gateway = Gateway(
          () => 'https://example.org',
          client: () => MockClient((_) async => response),
        );
        await expectLater(gateway.resolve(song), throwsA(isA<MusicError>()));
      }
    },
  );
  test('歌词、歌单和音频缓存可独立离线持久化', () async {
    final home = await Directory.systemTemp.createTemp('openm-offline-');
    addTearDown(() => home.delete(recursive: true));
    final library = Library.open(home);
    addTearDown(library.dispose);
    const track = Track(
      id: '42',
      title: '晨光',
      artist: '小明',
      source: MusicSource.netease,
    );
    library.saveLyric(track, '[00:01.20]第一句\n[00:03.00]第二句');
    expect(library.lyric(track.key), contains('第一句'));
    final audio = File(library.cachePath(track))..writeAsStringSync('audio');
    library.cacheTrack(track, audio.path);
    expect(library.cachedPath(track), audio.path);
    final playlist = library.createPlaylist('  通勤  ');
    library.addToPlaylist(playlist, track);
    expect(library.playlistTracks(playlist).single.key, track.key);
    await library.removeCache(track);
    expect(library.cachedPath(track), isNull);
    expect(library.lyric(track.key), contains('第一句'));
    final parsed = Lyrics.parse(library.lyric(track.key)!);
    expect(parsed.current(const Duration(seconds: 2))?.text, '第一句');
  });
}
