import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/artwork_cache.dart';
import 'package:openm/core/track.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);
final _gif = base64Decode('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==');

Track _song({
  MusicSource source = MusicSource.subsonic,
  String id = 'private-track',
  String? artworkId = 'https://private.example/cover?key=private-id',
}) => Track(
  source: source,
  id: id,
  title: 'private-title',
  artist: 'private-artist',
  artworkId: artworkId,
);

void main() {
  late Directory home;
  late ArtworkCache cache;
  const account = '../private-profile';
  final song = _song();
  List<File> images() =>
      home.listSync(recursive: true).whereType<File>().toList();

  setUp(() {
    home = Directory.systemTemp.createTempSync('openm-art-');
    cache = ArtworkCache(home);
  });
  tearDown(() => home.deleteSync(recursive: true));

  test('并发封面合并，重启后离线命中，不在文件名或内容存入 URL 和元数据', () async {
    var calls = 0;
    Future<Uint8List?> fetch() async {
      calls++;
      return _png;
    }

    final first = cache.load(account, song, fetch);
    expect(identical(cache.load(account, song, fetch), first), isTrue);
    expect(await first, _png);
    final file = images().single;
    expect(file.path, isNot(contains('private')));
    expect(latin1.decode(file.readAsBytesSync()), isNot(contains('private')));
    expect(await ArtworkCache(home).load(account, song, fetch), _png);
    expect(calls, 1);
  });

  test('账号、来源、曲目、封面版本分别隔离；忘记账号不影响其他服务', () async {
    await cache.load(account, song, () async => _png);
    for (final other in [
      _song(id: 'other'),
      _song(source: MusicSource.jellyfin),
      _song(artworkId: 'new'),
      _song(artworkId: null),
    ]) {
      expect(await cache.load(account, other, () async => null), isNull);
    }
    expect(await cache.load('other', song, () async => _gif), _gif);
    cache.clearScope(account);
    expect(images(), hasLength(1));
    cache = ArtworkCache(home);
    expect(await cache.load(account, song, () async => null), isNull);
    expect(await cache.load('other', song, () async => null), _gif);
  });

  test('忘记后即刻重连，旧请求不能覆盖新图片或清除新的在途请求', () async {
    final started = Completer<void>();
    final delayed = Completer<Uint8List?>();
    final pending = cache.load(account, song, () {
      started.complete();
      return delayed.future;
    });
    await started.future;
    cache.clearScope(account);
    final fresh = cache.load(account, song, () async => _gif);
    delayed.complete(_png);
    expect(await pending, isNull);
    expect(await fresh, _gif);
    expect(
      await ArtworkCache(home).load(account, song, () async => null),
      _gif,
    );
  });

  test('过期后网络异常、空响应或无法解码时保留旧图，刷新成功才替换', () async {
    await cache.load(account, song, () async => _png);
    images().single.setLastModifiedSync(
      DateTime.now().subtract(const Duration(days: 8)),
    );
    expect(
      await cache.load(
        account,
        song,
        () async => throw const SocketException('offline'),
      ),
      _png,
    );
    expect(await cache.load(account, song, () async => null), _png);
    expect(await cache.load(account, song, () async => Uint8List(8)), _png);
    expect(await cache.load(account, song, () async => _gif), _gif);
    expect(
      await ArtworkCache(home).load(account, song, () async => null),
      _gif,
    );
  });

  test('首次失败仍可重试，超大、空、损坏或错误响应不落盘', () async {
    await expectLater(
      cache.load(
        account,
        song,
        () async => throw const SocketException('offline'),
      ),
      throwsA(isA<SocketException>()),
    );
    for (final data in [
      Uint8List(0),
      Uint8List(2 * 1024 * 1024 + 1)..setAll(0, _png),
      Uint8List.sublistView(_png, 0, 16),
      utf8.encode('{"error":"unauthorized"}'),
    ]) {
      expect(await cache.load(account, song, () async => data), isNull);
      expect(images(), isEmpty);
    }
    expect(await cache.load(account, song, () async => _png), _png);
  });

  test('相同长度的内容损坏不命中；重新加载后可离线使用', () async {
    await cache.load(account, song, () async => _png);
    final file = images().single;
    final data = file.readAsBytesSync();
    data.last ^= 1;
    file.writeAsBytesSync(data);
    expect(await cache.load(account, song, () async => _gif), _gif);
    expect(
      await ArtworkCache(home).load(account, song, () async => null),
      _gif,
    );
  });

  test('完整的图片文件误放到别的账号也不命中，并清理中断写入的临时文件', () async {
    await cache.load(account, song, () async => _png);
    final original = images().single;
    await cache.load('other', song, () async => _gif);
    final other = images().firstWhere((file) => file.path != original.path);
    original.copySync(other.path);
    final interrupted = other.parent.createTempSync('.cover-');
    File('${interrupted.path}/image').writeAsBytesSync(_gif);
    cache = ArtworkCache(home);
    expect(await cache.load('other', song, () async => null), isNull);
    expect(await cache.load('other', song, () async => _gif), _gif);
    expect(interrupted.existsSync(), isFalse);
  });

  test('跨账号、重启后仍执行总容量限制，优先淘汰最早写入的封面', () async {
    await cache.load(account, song, () async => _png);
    final budget = images().single.lengthSync() * 2;
    images().single.setLastModifiedSync(
      DateTime.now().subtract(const Duration(days: 1)),
    );
    cache = ArtworkCache(home, maxBytes: budget);
    await Future.wait([
      cache.load('second', song, () async => _png),
      cache.load('third', song, () async => _png),
    ]);
    expect(images(), hasLength(2));
    expect(await cache.load(account, song, () async => null), isNull);
    expect(await cache.load('second', song, () async => null), _png);
    expect(await cache.load('third', song, () async => null), _png);
  });

  test('磁盘路径不可用时仍可在线取图', () async {
    File('${home.path}/artwork').createSync();
    expect(await cache.load(account, song, () async => _png), _png);
  });
}
