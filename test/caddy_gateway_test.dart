// Opt in with --dart-define=OPENM_TEST_CADDY=true on macOS or Linux.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:openm/core/connections.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/track.dart';
import 'package:openm/playback/src/protected_audio.dart';

import '../bin/openm_gateway.dart';
import 'data_test.dart' show makeWave;

const _enabled = bool.fromEnvironment('OPENM_TEST_CADDY');
const _host = '127.0.0.1';

Future<HttpServer> _server() async {
  final server = await HttpServer.bind(_host, 0);
  addTearDown(() => server.close(force: true));
  return server;
}

Map<String, Object> _metingSong(Uri endpoint, String source) {
  String link(String type, String id) => endpoint
      .replace(
        queryParameters: {
          'server': source,
          'type': type,
          'id': id,
          if (type == 'url') 'redirect': '1',
        },
      )
      .toString();

  // Exercise the secondary-link fallback even for sources that also send id.
  return {
    'title': '晨光',
    'author': '小乐队',
    'url': link('url', '42'),
    'pic': link('pic', 'p'),
    'lrc': link('lrc', 'l'),
    'duration': switch (source) {
      'netease' || 'tencent' => 185000,
      'qishui' || 'kugou' => 185,
      _ => throw StateError('未知来源'),
    },
  };
}

Future<({Uri endpoint, IOClient Function() client})> _startCaddy(
  Directory dir, {
  int? verifier,
  int? adapter,
  int? dav,
  String? key,
}) async {
  final probe = await ServerSocket.bind(_host, 0);
  final port = probe.port;
  await probe.close();
  var config = await File('deploy/Caddyfile.example').readAsString();
  expect(config, contains('skip_install_trust'));
  if (dav != null) {
    config = config.replaceFirst('@api path /api', '''
      handle /dav/* {
        reverse_proxy $_host:$dav
      }
      @api path /api''');
  }
  if (verifier != null) {
    config = config
        .replaceFirst('import openm_disabled', 'import openm_authenticated')
        .replaceFirst('127.0.0.1:8790', '$_host:$verifier')
        .replaceFirst('127.0.0.1:8787', '$_host:$adapter')
        .replaceFirst('@api path /api', '''
          handle /media/* {
            root * ./public
            file_server
          }
          @api path /api''');
  }
  await File('${dir.path}/Caddyfile').writeAsString(config);
  final process = await Process.start(
    'caddy',
    ['run', '--config', 'Caddyfile', '--adapter', 'caddyfile'],
    workingDirectory: dir.path,
    includeParentEnvironment: false,
    environment: {
      'HOME': dir.path,
      'PATH': Platform.environment['PATH']!,
      'XDG_DATA_HOME': '${dir.path}/data',
      'XDG_CONFIG_HOME': '${dir.path}/config',
      'OPENM_PRIVATE_HOST': 'localhost:$port',
      'OPENM_PRIVATE_BIND': _host,
      'OPENM_FRONT_KEY': ?key,
    },
  );
  process.stdout.drain<void>();
  process.stderr.drain<void>();
  addTearDown(() async {
    process.kill();
    await process.exitCode.timeout(const Duration(seconds: 5));
  });
  final root = File('${dir.path}/data/caddy/pki/authorities/local/root.crt');
  final endpoint = Uri.https('localhost:$port', '/api');
  for (var i = 0; i < 100; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    if (!root.existsSync()) continue;
    final trust = SecurityContext()..setTrustedCertificates(root.path);
    IOClient client() =>
        IOClient(HttpClient(context: trust)..findProxy = (_) => 'DIRECT');
    final check = client();
    try {
      final response = await check.get(endpoint.resolve('/ready'));
      expect(response.statusCode, 404);
      return (endpoint: endpoint, client: client);
    } on IOException {
      // The local CA and listener can be ready before the leaf certificate.
    } finally {
      check.close();
    }
  }
  fail('临时 Caddy HTTPS 入口未就绪，请核对版本、配置及端口。');
}

void main() {
  group('本机 Caddy HTTPS', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('openm-caddy-');
      addTearDown(() => dir.delete(recursive: true));
    });

    test('默认拒绝，不需要任何账号或凭据', () async {
      final caddy = await _startCaddy(dir);
      final client = caddy.client();
      addTearDown(client.close);
      final response = await client.get(caddy.endpoint);
      expect(response.statusCode, 503);
      expect(jsonDecode(response.body), {'error': 503});
      expect(response.headers['cache-control'], contains('no-store'));
    });

    test('WebDAV 直连：受保护目录、音频分段、下载与离线读取', () async {
      final dav = await _server();
      final data = await makeWave(dir).readAsBytes();
      final calls = <String>[];
      final auth = 'Basic ${base64Encode(utf8.encode('listener:fixture'))}';
      dav.listen((req) async {
        expect(req.headers.value('authorization'), auth);
        expect(req.uri.hasQuery, isFalse);
        calls.add(req.method);
        final response = req.response;
        if (req.method == 'PROPFIND') {
          expect(req.headers.value('depth'), '1');
          expect(req.uri.pathSegments, ['dav', 'My Music', '']);
          expect(await utf8.decoder.bind(req).join(), contains('resourcetype'));
          response.statusCode = 207;
          response.headers.contentType = ContentType('application', 'xml');
          response.add(
            utf8.encode('''
              <d:multistatus xmlns:d="DAV:"><d:response>
                <d:href>/dav/My%20Music/晨光.wav</d:href>
                <d:propstat><d:prop><d:resourcetype/></d:prop>
                  <d:status>HTTP/1.1 200 OK</d:status>
                </d:propstat>
              </d:response></d:multistatus>'''),
          );
        } else {
          expect(req.uri.pathSegments, ['dav', 'My Music', '晨光.wav']);
          response.headers.contentType = ContentType('audio', 'wav');
          final range = req.headers.value('range');
          if (range == null) {
            response.add(data);
          } else {
            expect(range, 'bytes=12-47');
            response.statusCode = 206;
            response.headers.set('Content-Range', 'bytes 12-47/${data.length}');
            response.add(data.sublist(12, 48));
          }
        }
        await response.close();
      });
      final caddy = await _startCaddy(dir, dav: dav.port);
      final library = Library.open(dir);
      addTearDown(library.dispose);
      final services = ClientConnections(library, client: caddy.client);
      addTearDown(services.leave);
      final connection = await services.probe(
        ServiceProfile(
          ServiceKind.webdav,
          '${caddy.endpoint.origin}/dav/My Music/',
        ),
        username: 'listener',
        secret: 'fixture',
      );
      services.enter(connection);
      final gateway = connection.gateway;
      final track = (await gateway.search(MusicSource.webdav, '晨光')).single;
      final uri = (await services.resolve(track)).uri;
      final audio = ProtectedAudio(
        uri,
        services.streamHeaders(track, uri),
        client: caddy.client,
      );
      addTearDown(audio.close);
      final part = await audio.request(12, 48);
      expect(part.sourceLength, data.length);
      expect(await part.stream.expand((b) => b).toList(), data.sublist(12, 48));
      await library.downloadTrack(
        track,
        (path) => gateway.download(track, path),
      );
      services.leave();
      services.enter(await services.probe(ServiceProfile.local));
      final cached = (await services.resolve(track)).uri;
      expect(cached.scheme, 'file');
      expect(await File.fromUri(cached).readAsBytes(), data);
      expect(services.streamHeaders(track, cached), isEmpty);
      expect(calls, ['PROPFIND', 'GET', 'GET']);
    });

    Future<void> checkFlow({required bool metingV3}) async {
      final account = metingV3 ? 'acct_openm_mock_user_42' : 'fixture.42';
      final verifier = await _server();
      final adapter = await _server();
      final upstream = await _server();
      final random = Random.secure();
      final key = base64Url.encode(
        List.generate(32, (_) => random.nextInt(256)),
      );
      final endpoint = Uri.http('$_host:${upstream.port}', '/api');
      final gateway = OpenMGateway(
        endpoint: endpoint,
        token: 'local-test-only',
        frontKey: key,
        metingV3: metingV3,
      );
      adapter.listen(gateway.serve);
      var verifyStatus = 403;
      var sendAccount = false;
      verifier.listen((request) async {
        expect(request.uri.path, '/verify-openm');
        expect(request.headers.value('x-openm-device-ip'), _host);
        expect(request.headers['x-openm-account'], isNull);
        expect(request.headers['x-openm-key'], isNull);
        expect(request.headers['authorization'], isNull);
        expect(request.headers['cookie'], isNull);
        request.response.statusCode = verifyStatus;
        if (sendAccount) {
          request.response.headers.set('X-OpenM-Account', account);
        }
        await request.response.close();
      });
      final caddy = await _startCaddy(
        dir,
        verifier: verifier.port,
        adapter: adapter.port,
        key: key,
      );
      final media = Directory('${dir.path}/public/media')
        ..createSync(recursive: true);
      final wav = makeWave(media, name: 'sample');
      File('${media.path}/cover.jpg').writeAsBytesSync([1, 2, 3]);
      final requests = <String>[];
      upstream.listen((request) async {
        final query = request.uri.queryParameters;
        final assertion = request.headers.value('x-openmusic-assertion')!;
        final claims = jsonDecode(
          utf8.decode(base64Url.decode(base64Url.normalize(assertion))),
        );
        expect(claims['sub'], account);
        expect(claims['purpose'], 'account');
        if (metingV3) expect(claims['aud'], endpoint.origin);
        requests.add('${query['server']}:${query['type']}:${query['id']}');
        if (metingV3 && query['type'] == 'lrc') {
          request.response.headers.contentType = ContentType.text;
          request.response.write('[00:01]晨光');
          await request.response.close();
          return;
        }
        if (metingV3 && query['type'] == 'pic') {
          await request.response.redirect(
            caddy.endpoint.resolve('/media/cover.jpg'),
          );
          return;
        }
        final body = switch (query['type']) {
          'search' => [
            if (metingV3)
              _metingSong(endpoint, query['server']!)
            else
              {'id': '42', 'name': '晨光', 'pic_id': 'p', 'lyric_id': 'l'},
          ],
          'lyrics' => {'lyrics': '[00:01]晨光'},
          'pic' => {'url': '${caddy.endpoint.origin}/media/cover.jpg'},
          'url' => {'url': '${caddy.endpoint.origin}/media/sample.wav'},
          _ => throw StateError('未知请求'),
        };
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(body));
        await request.response.close();
      });
      final direct = caddy.client();
      addTearDown(direct.close);
      Future<int> checkAuth() async => (await direct.get(
        caddy.endpoint.replace(query: 'server=kugou&type=url&id=42'),
        headers: {
          'X-OpenM-Account': 'unverified',
          'X-OpenM-Device-IP': '192.0.2.1',
          'X-OpenM-Key': 'not-a-key',
          'Authorization': 'unused',
          'Cookie': 'unused=test',
        },
      )).statusCode;
      expect(await checkAuth(), 403);
      verifyStatus = 200;
      // A buggy verifier returning 200 without identity must fail closed.
      expect(await checkAuth(), 401);
      expect(requests, isEmpty);
      sendAccount = true;
      expect(await checkAuth(), 200);
      expect(requests, ['kugou:url:42']);
      final library = Library.open(dir);
      addTearDown(library.dispose);
      final client = Gateway(
        () => caddy.endpoint.toString(),
        client: caddy.client,
        cachedPath: library.cachedPath,
      );
      final aggregate = Gateway(
        () => caddy.endpoint.toString(),
        client: caddy.client,
        aggregateMeting: true,
      );
      addTearDown(aggregate.close);
      requests.clear();
      final songs = await aggregate.search(MusicSource.kugou, '晨光 & 1');
      expect(songs.map((song) => song.source), MusicSource.metingSources);
      expect(
        requests,
        unorderedEquals([
          for (final source in MusicSource.metingSources)
            '${source.name}:search:晨光 & 1',
        ]),
      );
      requests.clear();
      final selected = songs.firstWhere(
        (song) => song.source == MusicSource.tencent,
      );
      expect((await aggregate.resolve(selected)).uri.path, '/media/sample.wav');
      expect(await aggregate.lyrics(selected), '[00:01]晨光');
      expect(await aggregate.artwork(selected), [1, 2, 3]);
      expect(requests, [
        'tencent:url:42',
        metingV3 ? 'tencent:lrc:l' : 'tencent:lyrics:l',
        'tencent:pic:p',
      ]);
      for (final source in MusicSource.metingSources) {
        requests.clear();
        final song = (await client.search(source, '晨光 & 1')).single;
        expect(song.id, '42');
        expect(song.title, '晨光');
        expect(song.lyricId, 'l');
        expect(song.artworkId, 'p');
        if (metingV3) {
          expect(song.artist, '小乐队');
          expect(song.duration, const Duration(seconds: 185));
        }
        expect((await client.resolve(song)).uri.path, '/media/sample.wav');
        expect(await client.lyrics(song), '[00:01]晨光');
        expect(await client.artwork(song), [1, 2, 3]);
        await library.downloadTrack(
          song,
          (path) => client.download(song, path),
        );
        final local = (await client.resolve(song)).uri;
        expect(local.scheme, 'file');
        expect(File.fromUri(local).readAsBytesSync(), wav.readAsBytesSync());
        expect(requests, [
          for (final item in [
            'search:晨光 & 1',
            'url:42',
            metingV3 ? 'lrc:l' : 'lyrics:l',
            'pic:p',
            'url:42',
          ])
            '${source.name}:$item',
        ]);
      }
      requests.clear();
      verifyStatus = 403;
      sendAccount = false;
      expect(await checkAuth(), 403);
      expect(requests, isEmpty);
    }

    for (final metingV3 in [false, true]) {
      final protocol = metingV3 ? 'Meting 3.4.13' : 'OpenM JSON';
      test(
        '$protocol：验证失败不代签；成功后四源搜索、地址、歌词、封面和下载走完整链路',
        () => checkFlow(metingV3: metingV3),
      );
    }
  }, skip: _enabled ? false : '需本机 Caddy，启用方式见 docs/gateway.md');
}
