import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/track.dart';
import 'package:openm/playback/dlna.dart';
import 'package:openm/playback/lan_audio.dart';
import 'package:openm/playback/output_session.dart';
import 'package:openm/playback/player.dart';

const song = Track(
  id: 'private',
  title: 'Title',
  artist: 'A',
  source: MusicSource.netease,
);

class _Player extends Fake with ChangeNotifier implements Player {
  @override
  bool playing = true;
  @override
  Track current = song;
  @override
  int index = 0;
  @override
  bool get busy => false;
  @override
  String? get error => null;
  @override
  Duration position = const Duration(seconds: 4);
  @override
  Duration get duration => const Duration(minutes: 1);
  @override
  Future<void> toggle() async {
    playing = !playing;
    notifyListeners();
  }

  @override
  Future<void> seek(Duration value) async {
    position = value;
  }
}

void main() {
  final ip = InternetAddress.loopbackIPv4;
  late Library db;
  late File file;
  late HttpClient client;
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('lan-audio');
    db = Library.open(dir);
    file = File(db.cachePath(song))..writeAsStringSync('fLaC123456');
    db.cacheTrack(song, file.path);
    client = HttpClient();
    addTearDown(() async {
      client.close(force: true);
      db.dispose();
      await dir.delete(recursive: true);
    });
  });
  Future<(int, String)> request(
    Uri uri, {
    String method = 'GET',
    String? range,
  }) async {
    final req = await client.openUrl(method, uri);
    if (range != null) req.headers.set('Range', range);
    final res = await req.close();
    return (res.statusCode, await utf8.decoder.bind(res).join());
  }

  test('单曲临时地址不含路径，支持 HEAD 和范围请求，拒绝其他路径及方法', () async {
    final audio = await LanAudio.open(shareableAudio(db, song)!, ip, ip);
    addTearDown(audio.close);
    final url = audio.uri;
    expect(url.path, matches(r'^/[a-zA-Z0-9_-]{32}$'));
    expect(await request(url, method: 'HEAD'), (200, ''));
    expect(await request(url, range: 'bytes=1-3'), (206, 'LaC'));
    expect(await request(url, range: 'bytes=-2'), (206, '56'));
    expect((await request(url, range: 'bytes=99-')).$1, 416);
    expect((await request(url, method: 'POST')).$1, 404);
    expect((await request(url.replace(query: 'token=1'))).$1, 404);
    file.renameSync('${file.path}.old');
    file.writeAsStringSync('private');
    expect(await request(url), (200, 'fLaC123456'));
    await audio.close();
    await expectLater(request(url), throwsA(isA<SocketException>()));
  });
  test('拒绝公网、其他设备及跨源控制，过期自动撤销', () async {
    for (final value in [
      'http://10.0.0.1/x',
      'http://127.0.0.1:123/x',
      'http://user@127.0.0.1/x',
    ]) {
      expect(
        () => checkedRenderer(
          Uri.parse(value),
          ip,
          origin: Uri.parse('http://127.0.0.1'),
        ),
        throwsFormatException,
      );
    }
    await expectLater(
      LanAudio.open(file.path, ip, InternetAddress('8.8.8.8')),
      throwsFormatException,
    );
    final audio = await LanAudio.open(
      file.path,
      ip,
      ip,
      lifetime: const Duration(milliseconds: 50),
    );
    await audio.done.timeout(const Duration(seconds: 2));
    await expectLater(request(audio.uri), throwsA(isA<SocketException>()));
  });
  for (final mode in [
    '回到本机',
    '停止投放',
    '切换账号',
    '定位中取消',
    '设备换歌',
    '验证后换歌',
    '切到重复项',
    '断网',
  ]) {
    final resume = mode == '回到本机';
    test('DLNA 模拟设备：$mode', () async {
      final server = await HttpServer.bind(ip, 0);
      addTearDown(() => server.close(force: true));
      final actions = <String>[];
      late Uri uri;
      late OutputSession session;
      var positionReads = 0;
      final cancelled = mode == '定位中取消';
      final lost = mode == '断网';
      final verifyBeforeStop = mode == '验证后换歌';
      server.listen((req) async {
        final body = await utf8.decoder.bind(req).join();
        if (req.method == 'GET') {
          req.response.write(
            '<root xmlns="urn:schemas-upnp-org:device-1-0"><friendlyName>Speaker</friendlyName><service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType><controlURL>/control</controlURL></service></root>',
          );
        } else {
          final action = req.headers
              .value('SOAPAction')!
              .split('#')
              .last
              .replaceAll('"', '');
          actions.add(action);
          if (action == 'SetAVTransportURI') {
            uri = Uri.parse(
              RegExp('<CurrentURI>(.*?)</CurrentURI>').firstMatch(body)![1]!,
            );
          }
          if (action == 'Seek') expect(body, contains('00:00:04'));
          if (cancelled && action == 'Seek') unawaited(session.stop());
          if (lost && actions.length > 5) req.response.statusCode = 503;
          final source = verifyBeforeStop && action == 'GetPositionInfo'
              ? (positionReads++ == 0 ? uri.toString() : 'other')
              : mode == '设备换歌'
              ? 'other'
              : uri.toString();
          req.response.write(
            '<u:${action}Response xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><CurrentTransportState>PLAYING</CurrentTransportState><TrackURI>$source</TrackURI><RelTime>00:00:17</RelTime></u:${action}Response>',
          );
        }
        await req.response.close();
      });
      final speaker = await DlnaSpeaker.describe(
        Uri.parse('http://127.0.0.1:${server.port}/device'),
        ip,
        ip,
      );
      final player = _Player();
      final gateway = Gateway(() => '');
      addTearDown(gateway.close);
      final end = Completer<void>();
      session = OutputSession(player, db, gateway, song, end.complete);
      addTearDown(session.stop);
      await session.start(speaker);
      expect(player.playing, cancelled);
      if (!cancelled) expect(await request(uri), (200, 'fLaC123456'));
      if (mode == '切换账号') {
        gateway.close();
      } else if (!lost && !cancelled) {
        if (mode == '切到重复项') player.index++;
        await session.stop(resume: resume);
      }
      await end.future.timeout(const Duration(seconds: 12));
      expect(actions, [
        'SetAVTransportURI',
        'Seek',
        if (!cancelled) 'Play',
        if (verifyBeforeStop) ...[
          'GetPositionInfo',
          'GetPositionInfo',
        ] else ...[
          if (lost) ...[
            'GetTransportInfo',
            'GetPositionInfo',
            'GetTransportInfo',
          ],
          'GetPositionInfo',
          if (!lost && mode != '设备换歌') ...['GetPositionInfo', 'Stop'],
        ],
      ]);
      expect(player.playing, resume || cancelled);
      expect(
        player.position.inSeconds,
        resume || lost || mode == '停止投放' ? 17 : 4,
      );
      await expectLater(request(uri), throwsA(isA<SocketException>()));
    });
  }
}
