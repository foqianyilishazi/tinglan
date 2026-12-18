import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/lyrics.dart';
import 'package:openm/core/track.dart';
import 'package:sqlite3/sqlite3.dart';

const _song = Track(
  id: '42',
  title: '晨光',
  artist: '小明',
  source: MusicSource.netease,
  artworkId: 'cover-42',
  lyricId: 'lyric-42',
);

void main() {
  late Directory dir;
  setUp(
    () async => dir = await Directory.systemTemp.createTemp('openm-offline-'),
  );
  tearDown(() async => dir.delete(recursive: true));

  test('离线续播重开按来源和原顺序恢复，跳过未缓存和已移除项，不保存路径', () async {
    var library = Library.open(dir);
    addTearDown(() => library.dispose());
    const other = Track(
      id: '42',
      title: '第二首',
      artist: '乙',
      source: MusicSource.tencent,
      duration: Duration(minutes: 2),
    );
    const online = Track(
      id: 'untouched',
      title: '未缓存',
      artist: '丙',
      source: MusicSource.qishui,
    );
    for (final song in [_song, other]) {
      final copy = File(library.cachePath(song))..writeAsBytesSync([1]);
      library.cacheTrack(song, copy.path);
    }
    const queue = [_song, online, other];
    const offset = Duration(milliseconds: 33200);
    library.savePlayback(queue, 0, Duration.zero, RepeatMode.one);
    library.savePlayback(queue, 2, offset, RepeatMode.all);
    library.savePlayback(queue, 1, Duration.zero, RepeatMode.off);
    library.dispose();
    final db = sqlite3.open('${dir.path}/library.sqlite');
    final rows = db.select('SELECT value FROM settings').toString();
    db.dispose();
    expect(rows, isNot(contains(dir.path)));
    expect(rows, isNot(contains(online.id)));
    library = Library.open(dir);
    final saved = library.bookmark!;
    expect(saved.tracks.map((t) => t.key), [_song.key, other.key]);
    expect(saved.index, 1);
    expect(saved.position, offset);
    expect(saved.repeat, RepeatMode.all);
    await library.removeCache(_song);
    expect(library.bookmark?.index, 0);
    expect(library.bookmark?.tracks.single.key, other.key);
    await library.removeCache(other);
    expect(library.bookmark, isNull);
  });

  test('同曲多次出现，跨轮随机按精确位置恢复并剔除已经移除的缓存', () async {
    var library = Library.open(dir);
    addTearDown(() => library.dispose());
    const other = Track(
      id: '7',
      title: '雨',
      artist: '乙',
      source: MusicSource.tencent,
    );
    for (final song in [_song, other]) {
      final copy = File(library.cachePath(song))..writeAsBytesSync([1]);
      library.cacheTrack(song, copy.path);
    }
    library.savePlayback(
      [_song, other, _song],
      2,
      const Duration(seconds: 17),
      RepeatMode.shuffle,
      shuffle: (indices: [0, 2, 1, 2, 0, 1], cursor: 3),
    );
    library.dispose();
    library = Library.open(dir);
    expect(library.bookmark!.index, 2);
    expect(library.bookmark!.shuffle!.cursor, 3);
    await library.removeCache(other);
    final bookmark = library.bookmark!;
    expect(bookmark.index, 1);
    expect(bookmark.shuffle!.indices, [0, 1, 1, 0]);
    expect(bookmark.shuffle!.cursor, 2);
    expect(bookmark.position, const Duration(seconds: 17));
  });

  test('损坏的进度记录不阻断曲库，播到结尾归零，清空队列重启后不再恢复', () {
    var library = Library.open(dir);
    addTearDown(() => library.dispose());
    final copy = File(library.cachePath(_song))..writeAsBytesSync([1]);
    library.cacheTrack(_song, copy.path);
    const queue = [_song];
    library.savePlayback(queue, 0, const Duration(seconds: 5), RepeatMode.one);
    library.dispose();
    final db = sqlite3.open('${dir.path}/library.sqlite');
    db.execute("UPDATE settings SET value='{' WHERE name='cursor'");
    db.dispose();
    library = Library.open(dir);
    expect(library.bookmark, isNull);
    expect(library.tracks.single.key, _song.key);
    library.savePlayback(queue, 0, const Duration(days: 2), RepeatMode.all);
    expect(library.bookmark?.position, Duration.zero);
    library.clearPlayback();
    library.dispose();
    library = Library.open(dir);
    expect(library.bookmark, isNull);
  });

  test('未下载的在线歌曲加入歌单后可重开，删除音频缓存不影响歌单或歌词', () async {
    var library = Library.open(dir);
    addTearDown(() => library.dispose());
    final id = library.createPlaylist(' 通勤 ');
    library.addToPlaylist(id, _song);
    library.addToPlaylist(id, _song);
    library.saveLyric(_song, '[00:01]晨光歌词');
    expect(library.playlists.single.count, 1);
    expect(library.playlistTracks(id).single.title, '晨光');
    expect(library.tracks, isEmpty);
    library.dispose();
    library = Library.open(dir);
    final restored = library.playlistTracks(id).single;
    expect(restored.artworkId, 'cover-42');
    expect(restored.lyricId, 'lyric-42');
    expect(restored.path, isNull);
    library.renamePlaylist(id, ' 清晨 ');
    final path = library.cachePath(restored);
    File(path).writeAsBytesSync([1, 2, 3]);
    library.cacheTrack(restored, path);
    final offline = Gateway(
      () => '',
      cachedPath: library.cachedPath,
      client: () => throw StateError('离线播放不应发出网络请求'),
    );
    expect((await offline.resolve(_song)).uri.toFilePath(), path);
    expect(library.cacheBytes, 3);
    await library.removeCache(restored);
    expect(File(path).existsSync(), isFalse);
    expect(library.playlistTracks(id).single.key, _song.key);
    expect(library.lyric(_song.key), contains('晨光歌词'));
    library.dispose();
    library = Library.open(dir);
    expect(library.playlists.single.name, '清晨');
    expect(library.playlistTracks(id).single.path, isNull);
    library.deletePlaylist(id);
    expect(library.playlists, isEmpty);
    expect(library.lyric(_song.key), contains('晨光歌词'));
  });

  test('歌单移除后追加保持顺序，来源相同ID不冲突', () {
    final library = Library.open(dir);
    addTearDown(library.dispose);
    final id = library.createPlaylist('顺序');
    const second = Track(
      id: '42',
      title: '另一首',
      artist: 'B',
      source: MusicSource.tencent,
    );
    const third = Track(
      id: '43',
      title: '末尾',
      artist: 'C',
      source: MusicSource.netease,
    );
    library.addToPlaylist(id, _song);
    library.addToPlaylist(id, second);
    library.removeFromPlaylist(id, _song);
    library.addToPlaylist(id, third);
    expect(library.playlistTracks(id).map((t) => t.key), [
      second.key,
      third.key,
    ]);
    expect(() => library.addToPlaylist(-1, _song), throwsA(isA<MusicError>()));
    expect(() => library.createPlaylist(' '), throwsA(isA<MusicError>()));
  });

  test('已有缓存表可迁移为独立在线曲目信息', () {
    final library = Library.open(dir);
    final path = library.cachePath(_song);
    File(path).writeAsBytesSync([1]);
    library.cacheTrack(_song, path);
    library.dispose();
    final db = sqlite3.open('${dir.path}/library.sqlite');
    db.execute('DROP TABLE online_tracks');
    db.dispose();
    final reopened = Library.open(dir);
    addTearDown(reopened.dispose);
    final id = reopened.createPlaylist('旧缓存');
    reopened.addToPlaylist(id, reopened.tracks.single);
    expect(reopened.playlistTracks(id).single.title, _song.title);
  });

  test('旧版绝对路径随应用目录迁移，离线播放与删除只使用新副本', () async {
    final home = Directory('${dir.path}/old')..createSync();
    final library = Library.open(home);
    final id = library.createPlaylist('通勤');
    library.addToPlaylist(id, _song);
    final oldFile = File(library.cachePath(_song))..writeAsBytesSync([1, 2, 3]);
    library.cacheTrack(_song, oldFile.path);
    final oldItem = library.tracks.single;
    library.dispose();
    final db = sqlite3.open('${home.path}/library.sqlite');
    db.execute('UPDATE cached_tracks SET path=?', [oldFile.path]);
    db.dispose();

    final moved = home.renameSync('${dir.path}/moved');
    oldFile.parent.createSync(recursive: true);
    oldFile.writeAsBytesSync([9]);
    final reopened = Library.open(moved);
    addTearDown(reopened.dispose);
    final path = reopened.cachePath(_song);
    expect(reopened.tracks.single.path, path);
    expect(reopened.playlistTracks(id).single.path, path);
    expect(reopened.cacheBytes, 3);
    final gateway = Gateway(() => '', cachedPath: reopened.cachedPath);
    expect((await gateway.resolve(_song)).uri.toFilePath(), path);
    await reopened.removeCache(_song);
    expect(File(path).existsSync(), isFalse);
    expect(oldFile.readAsBytesSync(), [9]);
    await expectLater(gateway.resolve(oldItem), throwsA(isA<MusicError>()));
    expect(reopened.playlistTracks(id).single.path, isNull);
  });

  test('缓存文件缺失时忽略库中外部路径，允许重新下载', () async {
    final external = File('${dir.path}/original.mp3')..writeAsBytesSync([9]);
    final library = Library.open(dir);
    expect(
      () => library.cacheTrack(_song, external.path),
      throwsA(isA<MusicError>()),
    );
    final path = library.cachePath(_song);
    File(path).writeAsBytesSync([1]);
    library.cacheTrack(_song, path);
    library.dispose();
    File(path).deleteSync();
    final db = sqlite3.open('${dir.path}/library.sqlite');
    db.execute('UPDATE cached_tracks SET path=?', [external.path]);
    db.dispose();

    final reopened = Library.open(dir);
    addTearDown(reopened.dispose);
    expect(reopened.tracks, isEmpty);
    expect(reopened.find(_song.key)?.path, isNull);
    expect(reopened.cachedPath(_song), isNull);
    expect(reopened.cacheBytes, 0);
    await reopened.downloadTrack(_song, (p) => File(p).writeAsBytes([2, 3]));
    expect(reopened.cachedPath(_song), path);
    expect(reopened.cacheBytes, 2);
    expect(external.readAsBytesSync(), [9]);
  });

  test('同曲重复下载合并，失败后可重新下载', () async {
    final library = Library.open(dir);
    addTearDown(library.dispose);
    var calls = 0;
    final pending = Completer<void>();
    Future<void> fetch(String path) async {
      calls++;
      await pending.future;
      await File(path).writeAsBytes([1, 2]);
    }

    final first = library.downloadTrack(_song, fetch);
    final second = library.downloadTrack(_song, fetch);
    expect(identical(first, second), isTrue);
    expect(library.downloading(_song), isTrue);
    pending.complete();
    await Future.wait([first, second]);
    expect(calls, 1);
    expect(library.downloading(_song), isFalse);
    await library.removeCache(_song);
    await expectLater(
      library.downloadTrack(_song, (_) async {
        throw const MusicError('网络中断');
      }),
      throwsA(isA<MusicError>()),
    );
    expect(library.cachedPath(_song), isNull);
    expect(library.downloading(_song), isFalse);
    await library.downloadTrack(_song, (path) => File(path).writeAsBytes([3]));
    expect(library.cacheBytes, 1);
  });

  for (final source in MusicSource.metingSources) {
    test('${source.label}搜索、取流、歌词、封面和下载使用正确编号', () async {
      final requests = <String>[];
      final gateway = Gateway(
        () => 'https://gateway.example/api',
        client: () => MockClient((request) async {
          expect(request.followRedirects, isFalse);
          if (request.url.host == 'media.example') {
            return http.Response.bytes(
              [1, 2, 3],
              200,
              headers: {'content-type': 'audio/mpeg'},
            );
          }
          final query = request.url.queryParameters;
          expect(query['server'], source.name);
          requests.add(query['type']!);
          final data = switch (query['type']) {
            'search' => [
              {
                'id': '42',
                'title': '晨光',
                'artist': '小明',
                'pic_id': 'cover-42',
                'lyric_id': 'lyric-42',
              },
            ],
            'url' => {'url': 'https://media.example/audio.mp3'},
            'lyrics' => {'lyrics': '[00:01]晨光'},
            'pic' => {'url': 'https://media.example/cover.jpg'},
            _ => throw StateError('未知请求'),
          };
          if (query['type'] == 'lyrics') expect(query['id'], 'lyric-42');
          if (query['type'] == 'pic') expect(query['id'], 'cover-42');
          return http.Response.bytes(
            utf8.encode(jsonEncode({'data': data})),
            200,
          );
        }),
      );
      final track = (await gateway.search(source, '晨 光 &')).single;
      expect(track.artworkId, 'cover-42');
      expect(await gateway.lyrics(track), contains('晨光'));
      expect((await gateway.picture(track))?.path, '/cover.jpg');
      expect((await gateway.resolve(track)).uri.host, 'media.example');
      final path = '${dir.path}/${source.name}.audio';
      await gateway.download(track, path);
      expect(File(path).readAsBytesSync(), [1, 2, 3]);
      expect(requests, containsAll(['search', 'lyrics', 'pic', 'url']));
      expect(dir.listSync().whereType<Directory>(), isEmpty);
    });
  }

  test('直连网关拒绝业务失败和伪装成歌词的 URL，空别名不覆盖有效字段', () async {
    Object data = {'success': false, 'data': []};
    final gateway = Gateway(
      () => 'https://gateway.example/api',
      client: () => MockClient(
        (_) async => http.Response.bytes(utf8.encode(jsonEncode(data)), 200),
      ),
    );
    await expectLater(
      gateway.search(_song.source, '晨光'),
      throwsA(isA<MusicError>()),
    );
    data = {'lyrics': ' https://media.example/audio'};
    await expectLater(gateway.lyrics(_song), throwsA(isA<MusicError>()));
    data = {'lrc': ' ', 'lyrics': '[00:01]歌词'};
    expect(await gateway.lyrics(_song), '[00:01]歌词');
    data = {'url': '', 'pic': 'https://media.example/cover'};
    expect((await gateway.picture(_song))?.path, '/cover');
    data = [
      {
        'id': 'https://media.example/audio',
        'mid': '42',
        'name': '晨光',
        'pic_id': '//media.example/cover',
      },
    ];
    final song = (await gateway.search(_song.source, '晨光')).single;
    expect(song.id, '42');
    expect(song.artworkId, isNull);
  });

  test('音频下载拒绝重定向、HTML和空响应，失败保留原文件并清理临时文件', () async {
    for (final response in [
      http.Response('', 302),
      http.Response('<html/>', 200, headers: {'content-type': 'text/html'}),
      http.Response('', 200),
    ]) {
      final gateway = Gateway(
        () => 'https://gateway.example/api',
        client: () => MockClient((request) async {
          if (request.url.host == 'gateway.example') {
            return http.Response('{"url":"https://media.example/audio"}', 200);
          }
          expect(request.followRedirects, isFalse);
          return response;
        }),
      );
      final file = File('${dir.path}/song.audio')..writeAsBytesSync([9]);
      await expectLater(
        gateway.download(_song, file.path),
        throwsA(isA<MusicError>()),
      );
      expect(file.readAsBytesSync(), [9]);
      expect(dir.listSync().whereType<Directory>(), isEmpty);
    }
  });

  test('音频流中断不会保存部分文件', () async {
    final gateway = Gateway(
      () => 'https://gateway.example/api',
      client: () => MockClient.streaming((request, body) async {
        if (request.url.host == 'gateway.example') {
          return http.StreamedResponse(
            Stream.value(utf8.encode('{"url":"https://media.example/audio"}')),
            200,
          );
        }
        return http.StreamedResponse(
          Stream<List<int>>.multi((controller) {
            controller.add([1, 2]);
            controller.addError(http.ClientException('interrupted'));
            controller.close();
          }),
          200,
        );
      }),
    );
    final path = '${dir.path}/song.audio';
    await expectLater(
      gateway.download(_song, path),
      throwsA(isA<MusicError>()),
    );
    expect(File(path).existsSync(), isFalse);
    expect(dir.listSync(), isEmpty);
  });

  test('不安全封面地址被拒绝，封面请求有大小限制并复用', () async {
    for (final url in [
      'http://media.example/a',
      'https://u:s@media.example/a',
    ]) {
      final gateway = Gateway(
        () => 'https://gateway.example/api',
        client: () => MockClient(
          (_) async => http.Response(jsonEncode({'url': url}), 200),
        ),
      );
      await expectLater(gateway.picture(_song), throwsA(isA<MusicError>()));
    }
    var calls = 0;
    final gateway = Gateway(
      () => 'https://gateway.example/api',
      client: () => MockClient((request) async {
        calls++;
        return request.url.host == 'gateway.example'
            ? http.Response('{"url":"https://media.example/art"}', 200)
            : http.Response.bytes(List.filled(2 * 1024 * 1024 + 1, 0), 200);
      }),
    );
    final first = gateway.artwork(_song);
    expect(identical(first, gateway.artwork(_song)), isTrue);
    await expectLater(first, throwsA(isA<MusicError>()));
    expect(calls, 2);
  });

  test('LRC支持多时间标签、偏移、乱序和纯文本，混合说明不阻断高亮', () {
    final lyrics = Lyrics.parse(
      '\ufeff[ti:歌]\n说明\n[00:03.12][00:06.123]重复句\n[00:01.1]开头\n[offset:-100]\n[00:88]无效',
    );
    expect(lyrics.lines.map((line) => line.text), ['开头', '重复句', '重复句']);
    expect(lyrics.lines.map((line) => line.at?.inMilliseconds), [
      1000,
      3020,
      6023,
    ]);
    expect(lyrics.current(const Duration(milliseconds: 999)), isNull);
    expect(lyrics.current(const Duration(seconds: 4))?.text, '重复句');
    final plain = Lyrics.parse('第一行\n第二行');
    expect(plain.timed, isFalse);
    expect(plain.lines.map((line) => line.text), ['第一行', '第二行']);
    expect(Lyrics.parse('').lines, isEmpty);
  });
}
