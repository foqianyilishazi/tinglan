import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import '../bin/openm_gateway.dart';

const _token = 'test-upstream-token-only';
const _frontKey = 'test-frontend-key-with-at-least-32-characters';
const _account = 'acct_openm_mock_user_42';
const _media = 'https://media.example/42.mp3?expires=123';
const _cover = 'https://media.example/cover.jpg?expires=123';
const _lyric = '[00:01.00]晨光\n[00:02.00]下一句';

typedef _Reply = ({
  int status,
  Object? data,
  String? cacheControl,
  String? contentType,
});

final class _Fixture {
  _Fixture(this.server, this.client, this.gateway);
  final HttpServer server;
  final HttpClient client;
  final OpenMGateway gateway;

  Future<_Reply> request({
    String source = 'netease',
    String type = 'search',
    String id = '42',
    bool authenticate = true,
    Map<String, List<String>> headers = const {},
    String method = 'GET',
    String path = '/api',
    String? query,
    String? body,
  }) async {
    var uri = Uri.http('127.0.0.1:${server.port}', path, {
      'server': source,
      'type': type,
      'id': id,
    });
    if (query != null) {
      uri = uri.replace(query: query);
    }
    final outgoing = await client.openUrl(method, uri);
    outgoing.followRedirects = false;
    if (authenticate) {
      outgoing.headers
        ..set('X-OpenM-Key', _frontKey)
        ..set('X-OpenM-Account', _account);
    }
    headers.forEach((name, values) {
      outgoing.headers.removeAll(name);
      for (final value in values) {
        outgoing.headers.add(name, value);
      }
    });
    if (body != null) {
      final bytes = utf8.encode(body);
      outgoing.contentLength = bytes.length;
      outgoing.add(bytes);
    }
    final response = await outgoing.close();
    final text = await utf8.decoder.bind(response).join();
    return (
      status: response.statusCode,
      data: jsonDecode(text),
      cacheControl: response.headers.value(HttpHeaders.cacheControlHeader),
      contentType: response.headers.contentType?.mimeType,
    );
  }
}

Future<void> _json(
  HttpRequest request,
  Object? data, {
  int status = 200,
}) async {
  final response = request.response;
  response.statusCode = status;
  response.headers.contentType = ContentType.json;
  response.write(jsonEncode(data));
  await response.close();
}

Future<_Fixture> _start(
  Future<void> Function(HttpRequest) upstreamHandler, {
  bool metingV3 = false,
  Duration timeout = const Duration(seconds: 2),
  HttpClient Function()? clientFactory,
}) async {
  final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final gateway = OpenMGateway(
    endpoint: Uri.http('127.0.0.1:${upstream.port}', '/api'),
    token: _token,
    frontKey: _frontKey,
    metingV3: metingV3,
    timeout: timeout,
    clientFactory: clientFactory,
  );
  final pending = <Future<void>>[];
  upstream.listen((request) {
    final task = () async {
      try {
        await upstreamHandler(request);
      } on IOException {
        // Timeouts and size limits deliberately disconnect the mock upstream.
      }
    }();
    pending.add(task);
    unawaited(task);
  });
  server.listen((request) {
    final task = gateway.serve(request);
    pending.add(task);
    unawaited(task);
  });
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 2)
    ..findProxy = (_) => 'DIRECT';
  addTearDown(() async {
    client.close(force: true);
    await server.close(force: true);
    await upstream.close(force: true);
    await Future.wait(pending);
  });
  return _Fixture(server, client, gateway);
}

String _encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

String _signature(String assertion, Uri uri) {
  final hash = sha256.convert(const <int>[]);
  final message = '$assertion\nGET\n${uri.toString()}\n$hash';
  final mac = Hmac(sha256, utf8.encode(_token)).convert(utf8.encode(message));
  return _encode(mac.bytes);
}

void main() {
  test(
    'aggregate search signs each source and interleaves distinct IDs despite a failure',
    () async {
      final sources = <String>{};
      final fixture = await _start((request) async {
        final source = request.uri.queryParameters['server']!;
        sources.add(source);
        expect(request.headers.value('X-OpenMusic-Signature'), isNotEmpty);
        expect(request.uri.queryParameters['id'], 'A & B');
        if (source == 'kugou') return _json(request, {}, status: 503);
        await _json(request, [
          {'id': 42, 'title': 'song', 'source': 'spoofed'},
          {'id': '42', 'title': 'duplicate'},
          if (source == 'netease') {'id': 43, 'title': 'next'},
        ]);
      }, metingV3: true);
      final result = await fixture.request(query: 'type=search&id=A%20%26%20B');
      expect(result.status, 200);
      expect(sources, {'netease', 'tencent', 'qishui', 'kugou'});
      expect((result.data as List).map((row) => row['source']), [
        'netease',
        'tencent',
        'qishui',
        'netease',
      ]);
    },
  );

  test(
    'only searches may omit server; denied searches never look empty',
    () async {
      var count = 0;
      final fixture = await _start((request) async {
        count++;
        await _json(request, {}, status: 401);
      });
      for (final query in [
        'type=url&id=42',
        'type=search&id=42&other=x',
        'type=search&type=search&id=42',
      ]) {
        expect((await fixture.request(query: query)).status, 400);
      }
      expect(count, 0);
      expect((await fixture.request(query: 'type=search&id=42')).status, 401);
      expect(count, 4);
    },
  );

  test(
    'configuration rejects missing secrets and unsafe upstream endpoints',
    () {
      OpenMGateway create({
        String endpoint = 'https://upstream.example/api',
        String token = _token,
        String frontKey = _frontKey,
        Duration timeout = const Duration(seconds: 10),
      }) => OpenMGateway(
        endpoint: Uri.parse(endpoint),
        token: token,
        frontKey: frontKey,
        timeout: timeout,
      );

      for (final endpoint in [
        'http://upstream.example/api',
        'http://localhost/api',
        'https://user:password@upstream.example/api',
        'https://upstream.example/api?token=value',
        'https://upstream.example/api#fragment',
        'https://upstream.example/other',
      ]) {
        expect(() => create(endpoint: endpoint), throwsArgumentError);
      }
      for (final token in ['', 'contains a space', 'contains\na\nnewline']) {
        expect(() => create(token: token), throwsArgumentError);
      }
      for (final key in ['', 'short', 'has a space ${'x' * 32}', _frontKey]) {
        expect(
          () => create(token: key == _frontKey ? key : _token, frontKey: key),
          throwsArgumentError,
        );
      }
      expect(() => create(timeout: Duration.zero), throwsArgumentError);
      expect(create(), isA<OpenMGateway>());
      expect(
        create(endpoint: 'http://127.0.0.1:12345/api'),
        isA<OpenMGateway>(),
      );
    },
  );

  test(
    'all sources and request types sign the exact query and verified account',
    () async {
      final seen = <HttpRequest>[];
      final payloads = <String, Object>{
        'search': [
          {
            'id': '42',
            'name': '晨光',
            'artist': ['歌手'],
            'pic_id': 'cover-42',
            'lyric_id': 'lyric-42',
            'url': _media,
            'pic': _cover,
            'token': 'must-be-dropped',
          },
        ],
        'url': {
          'url': _media,
          'durationMs': 185000,
          'cookie': 'must-be-dropped',
        },
        'lyrics': {'lyric': _lyric, 'url': _media},
        'pic': {'pic': _cover, 'lyric': _lyric},
      };
      final fixture = await _start((request) async {
        seen.add(request);
        await _json(request, {
          'success': true,
          'data': payloads[request.uri.queryParameters['type']],
        });
      });
      final before = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final nonces = <String>{};
      for (final source in ['netease', 'tencent', 'qishui', 'kugou']) {
        for (final type in payloads.keys) {
          final reply = await fixture.request(
            source: source,
            type: type,
            id: ' 歌 & 1? ',
            headers: const {
              'Authorization': ['Bearer forged'],
              'X-OpenMusic-Assertion': ['forged'],
              'X-OpenMusic-Signature': ['forged'],
            },
          );
          expect(reply.status, 200);
          expect(reply.cacheControl, 'no-store, private');
          expect(reply.contentType, 'application/json');
          final request = seen.last;
          expect(request.uri.path, '/api');
          expect(request.uri.queryParameters, {
            'server': source,
            'type': type,
            'id': '歌 & 1?',
          });
          expect(request.headers.value('authorization'), 'Bearer $_token');
          expect(request.headers['x-openm-key'], isNull);
          expect(request.headers['x-openm-account'], isNull);
          final assertion = request.headers.value('x-openmusic-assertion')!;
          final claims =
              jsonDecode(
                    utf8.decode(
                      base64Url.decode(base64Url.normalize(assertion)),
                    ),
                  )
                  as Map<String, dynamic>;
          expect(
            claims.keys,
            unorderedEquals(['v', 'sub', 'purpose', 'ts', 'nonce']),
          );
          expect(claims['v'], 1);
          expect(claims['sub'], _account);
          expect(claims['purpose'], 'account');
          expect(
            claims['ts'],
            inInclusiveRange(
              before,
              DateTime.now().millisecondsSinceEpoch ~/ 1000,
            ),
          );
          final nonce = claims['nonce'] as String;
          expect(base64Url.decode(base64Url.normalize(nonce)), hasLength(18));
          expect(nonces.add(nonce), isTrue);
          final signature = request.headers.value('x-openmusic-signature');
          expect(signature, _signature(assertion, request.uri));
          expect(
            signature,
            isNot(
              _signature(assertion, request.uri.replace(query: 'id=tampered')),
            ),
          );
          expect(reply.data, switch (type) {
            'search' => [
              {
                'id': '42',
                'name': '晨光',
                'artist': ['歌手'],
                'artworkId': 'cover-42',
                'lyricId': 'lyric-42',
              },
            ],
            'url' => {'url': _media, 'durationMs': 185000},
            'lyrics' => {'lyrics': _lyric},
            'pic' => {'url': _cover},
            _ => throw StateError('unexpected type'),
          });
        }
      }
      final reply = await fixture.request(
        headers: const {
          'X-OpenM-Account': ['another.verified:7'],
        },
      );
      expect(reply.status, 200);
      final assertion = seen.last.headers.value('x-openmusic-assertion')!;
      final claims =
          jsonDecode(
                utf8.decode(base64Url.decode(base64Url.normalize(assertion))),
              )
              as Map<String, dynamic>;
      expect(claims['sub'], 'another.verified:7');
      expect(
        seen.last.headers.value('x-openmusic-signature'),
        _signature(assertion, seen.last.uri),
      );
    },
  );

  test('only the local CLI probe signs the fixed GET /admin/check', () async {
    final seen = <HttpRequest>[];
    final fixture = await _start((request) async {
      seen.add(request);
      await _json(request, {
        'success': true,
        'data': {'role': 'admin'},
      });
    }, metingV3: true);
    expect((await fixture.request(path: '/admin/check')).status, 404);
    expect((await fixture.request(type: 'check')).status, 400);
    expect(seen, isEmpty);
    await fixture.gateway.checkMeting();
    final request = seen.single;
    expect(request.method, 'GET');
    expect(request.uri.toString(), '/admin/check');
    expect(request.headers.value('authorization'), 'Bearer $_token');
    expect(request.headers['x-openm-key'], isNull);
    expect(request.headers['x-openm-account'], isNull);
    final assertion = request.headers.value('x-openmusic-assertion')!;
    final claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(assertion))),
    );
    expect(claims['purpose'], 'system');
    expect(claims['sub'], 'openmusic:system');
    expect(claims['aud'], request.requestedUri.origin);
    expect(
      request.headers.value('x-openmusic-signature'),
      _signature(assertion, request.uri),
    );
  });

  test(
    'probe rejects HTTP failures, redirects, false success and large bodies',
    () async {
      var status = 200;
      Object? reply;
      final paths = <String>[];
      final fixture = await _start((request) async {
        paths.add(request.uri.path);
        if (status == 302) {
          request.response.headers.set('location', '/follow');
        }
        await _json(request, reply, status: status);
      }, metingV3: true);
      for (reply in [
        {'success': false},
        {'success': 'true'},
        {'success': true, 'padding': 'a' * 65536},
        null,
      ]) {
        await expectLater(fixture.gateway.checkMeting(), throwsA(anything));
      }
      reply = {'success': true};
      for (status in [302, 401, 403, 503]) {
        await expectLater(fixture.gateway.checkMeting(), throwsA(anything));
      }
      expect(paths, hasLength(8));
      expect(paths, everyElement('/admin/check'));
    },
  );

  test(
    'Meting v3 rejects non-account subjects before contacting upstream',
    () async {
      var count = 0;
      final fixture = await _start((request) async {
        count++;
        await _json(request, []);
      }, metingV3: true);
      for (final user in [
        'personal',
        'openmusic:system',
        'acct_short',
        'acct_${'x' * 65}',
      ]) {
        final result = await fixture.request(
          headers: {
            'X-OpenM-Account': [user],
          },
        );
        expect(result.status, 401);
      }
      expect(count, 0);
      expect((await fixture.request()).status, 200);
      expect(count, 1);
    },
  );

  test('Meting v3 extracts IDs only from matching API links', () async {
    final fixture = await _start((request) async {
      final api = '${request.requestedUri.origin}/api?server=netease';
      final audio = '$api&type=url&id=42';
      await _json(request, [
        {
          'title': '晨光',
          'author': '歌手',
          'url': '$audio&quality=standard&redirect=1',
          'pic': '/api?server=netease&type=pic&id=cover%2D42',
          'lrc': '$api&type=lrc&id=words',
          'duration': 185000,
        },
        {
          'id': 77,
          'name': '曲目',
          'url': audio,
          'pic': _cover,
          'lrc': '$api&type=url&id=42',
        },
        for (final link in [
          _media,
          '//other.example/api?server=netease&type=url&id=42',
          'https://other.example/api?server=netease&type=url&id=42',
          audio.replaceFirst('/api?', '/other?'),
          audio.replaceFirst('netease', 'tencent'),
          '$api&type=pic&id=42',
          '$audio&id=43',
          '$audio&server=netease',
          '$audio#fragment',
          '$api&type=url&id=%0A',
          '$api&type=url&id=https%3A%2F%2Fother.example',
          '$api&type=url&id=%FF',
        ])
          {'title': 'ignored', 'url': link},
      ]);
    }, metingV3: true);
    final response = await fixture.request();
    expect(response.status, 200);
    expect(response.data, [
      {
        'id': '42',
        'title': '晨光',
        'artist': '歌手',
        'artworkId': 'cover-42',
        'lyricId': 'words',
        'durationMs': 185000,
      },
      {'id': 77, 'name': '曲目'},
    ]);
  });

  test(
    'Meting v3 distinguishes empty searches from incompatible rows',
    () async {
      Object rows = [];
      final fixture = await _start((r) => _json(r, rows), metingV3: true);
      expect((await fixture.request()).data, []);
      rows = [
        {'title': 'bad', 'url': _media},
      ];
      expect((await fixture.request()).status, 502);
    },
  );

  test(
    'Meting v3 uses provider-specific units and preserves explicit durations',
    () async {
      final fixture = await _start((request) async {
        final query = request.uri.queryParameters;
        final isSearch = query['type'] == 'search';
        final seconds =
            isSearch && {'kugou', 'qishui'}.contains(query['server']);
        final data = {
          'id': '42',
          'title': '片段',
          'url': _media,
          'duration': seconds ? 2 : 2000,
          if (query['id'] == 'explicit') 'durationMs': 1500,
        };
        await _json(request, isSearch ? [data] : data);
      }, metingV3: true);
      for (final source in ['netease', 'tencent', 'kugou', 'qishui']) {
        final search = await fixture.request(source: source);
        expect((search.data as List).single['durationMs'], 2000);
        final audio = await fixture.request(source: source, type: 'url');
        expect(audio.data, {
          'url': _media,
          if (source != 'kugou') 'durationMs': 2000,
        });
        final explicit = await fixture.request(
          source: source,
          type: 'url',
          id: 'explicit',
        );
        expect(explicit.data, {'url': _media, 'durationMs': 1500});
      }
    },
  );

  test(
    'Meting v3 signs lrc, bounds text and never retries authentication failures',
    () async {
      var count = 0;
      var lyrics = _lyric;
      var status = 200;
      final fixture = await _start((request) async {
        count++;
        expect(request.uri.queryParameters['type'], 'lrc');
        final assertion = request.headers.value('x-openmusic-assertion')!;
        expect(
          request.headers.value('x-openmusic-signature'),
          _signature(assertion, request.uri),
        );
        request.response.statusCode = status;
        request.response.headers.contentType = ContentType.text;
        request.response.write(lyrics);
        await request.response.close();
      }, metingV3: true);
      expect((await fixture.request(type: 'lyrics')).data, {'lyrics': _lyric});
      lyrics = _media;
      expect((await fixture.request(type: 'lyrics')).status, 502);
      lyrics = 'a' * (1024 * 1024 + 1);
      expect((await fixture.request(type: 'lyrics')).status, 502);
      status = 401;
      lyrics = 'redacted upstream details';
      expect((await fixture.request(type: 'lyrics')).data, {'error': 401});
      expect(count, 4);
    },
  );

  test(
    'Meting v3 converts only a validated pic 302 without following it',
    () async {
      var location = _cover;
      var status = 302;
      final paths = <String>[];
      final fixture = await _start((request) async {
        paths.add(request.uri.path);
        request.response.statusCode = status;
        request.response.headers.set(HttpHeaders.locationHeader, location);
        await request.response.close();
      }, metingV3: true);
      expect((await fixture.request(type: 'pic')).data, {'url': _cover});
      for (final type in ['url', 'search', 'lyrics']) {
        expect((await fixture.request(type: type)).status, 502);
      }
      for (location in [
        '/other',
        'http://media.example/cover',
        'https://user@media.example/cover',
      ]) {
        expect((await fixture.request(type: 'pic')).status, 424);
      }
      status = 404;
      expect((await fixture.request(type: 'pic')).data, {'url': null});
      expect(paths, hasLength(8));
      expect(paths, everyElement('/api'));
    },
  );

  test(
    'untrusted, duplicate, missing and invalid frontend headers never call upstream',
    () async {
      var created = 0;
      var fetched = 0;
      final fixture = await _start(
        (request) async {
          fetched++;
          await _json(request, []);
        },
        clientFactory: () {
          created++;
          return HttpClient()..findProxy = (_) => 'DIRECT';
        },
      );
      final headers = <Map<String, List<String>>>[
        {},
        {
          'X-OpenM-Account': [_account],
        },
        {
          'X-OpenM-Key': [_frontKey],
        },
        {
          'X-OpenM-Key': ['z' * _frontKey.length],
          'X-OpenM-Account': [_account],
        },
        {
          'X-OpenM-Key': [_frontKey, _frontKey],
          'X-OpenM-Account': [_account],
        },
        {
          'X-OpenM-Key': [_frontKey],
          'X-OpenM-Account': [_account, _account],
        },
        {
          'X-OpenM-Key': [_frontKey],
          'X-OpenM-Account': ['invalid account'],
        },
        {
          'X-OpenM-Key': [_frontKey],
          'X-OpenM-Account': ['a' * 129],
        },
        {
          'Authorization': ['Bearer $_token'],
          'X-OpenMusic-Assertion': ['forged'],
        },
      ];
      for (final values in headers) {
        final reply = await fixture.request(
          authenticate: false,
          headers: values,
        );
        expect(reply.status, 401);
        expect(reply.data, {'error': 401});
      }
      expect(created, 0);
      expect(fetched, 0);
    },
  );

  test(
    'unsupported methods, paths, bodies and query fields are rejected before signing',
    () async {
      var fetched = 0;
      final fixture = await _start((request) async {
        fetched++;
        await _json(request, []);
      });
      expect((await fixture.request(method: 'POST')).status, 405);
      expect((await fixture.request(path: '/other')).status, 404);
      expect((await fixture.request(body: 'payload')).status, 400);
      for (final query in [
        'server=netease&type=search',
        'server=netease&type=search&id=42&id=43',
        'server=netease&type=search&id=42&account=spoofed',
        'server=local&type=search&id=42',
        'server=netease&type=login&id=42',
        'server=netease&type=search&id=',
        'server=netease&type=search&id=%00',
      ]) {
        expect((await fixture.request(query: query)).status, 400);
      }
      expect((await fixture.request(id: '歌' * 171)).status, 400);
      expect(fetched, 0);
    },
  );

  test(
    'search preserves canonical and legacy resource IDs and drops temporary URLs',
    () async {
      final fixture = await _start(
        (request) => _json(request, [
          {
            'id': 1,
            'title': 'A',
            'author': [
              {'name': '歌手'},
              '合唱',
              123,
            ],
            'artworkId': 'canonical-cover',
            'lyricId': 'canonical-lyric',
            'pic_id': 'legacy-cover',
            'lyric_id': 'legacy-lyric',
            'pic': _cover,
            'url': _media,
            'lyrics': _lyric,
          },
          {'id': 2, 'pic_id': 72, 'lyric_id': 73},
          {'id': 3, 'artworkId': _cover, 'lyricId': '//media.example/lyric'},
          null,
          'invalid-row',
        ]),
      );
      final reply = await fixture.request();
      expect(reply.status, 200);
      expect(reply.data, [
        {
          'id': 1,
          'title': 'A',
          'artist': ['歌手', '合唱'],
          'artworkId': 'canonical-cover',
          'lyricId': 'canonical-lyric',
        },
        {'id': 2, 'artworkId': '72', 'lyricId': '73'},
        {'id': 3},
      ]);
    },
  );

  test(
    'search filters transient and invalid IDs before selecting aliases',
    () async {
      final limit = '${'歌' * 170}ab';
      final tooLong = '歌' * 171;
      final fixture = await _start(
        (request) => _json(request, [
          {'id': _media, 'name': 'invalid'},
          {'songId': '//media.example/temp', 'name': 'invalid'},
          {'mid': 'x\n', 'name': 'invalid'},
          {'hash': tooLong, 'name': 'invalid'},
          {
            'id': 'file:///tmp/audio',
            'songId': '\tx',
            'mid': tooLong,
            'hash': ' valid ',
            'name': 'ok',
            'artworkId': _cover,
            'pic_id': 22,
            'lyricId': 'x\u0085y',
            'lyric_id': limit,
          },
          {
            'id': limit,
            'name': 'ok',
            'artworkId': tooLong,
            'lyricId': ' $_media ',
          },
        ]),
      );
      final reply = await fixture.request(id: 'https://example.org/keyword');
      expect(reply.status, 200);
      expect(reply.data, [
        {'id': 'valid', 'name': 'ok', 'artworkId': '22', 'lyricId': limit},
        {'id': limit, 'name': 'ok'},
      ]);
    },
  );

  test(
    'lyrics accepts inline aliases and treats absent lyrics as optional',
    () async {
      Object? payload;
      final fixture = await _start(
        (request) => _json(request, {'data': payload}),
      );
      for (final value in [
        _lyric,
        {'lrc': _lyric},
        {'lyrics': _lyric},
        {'lyric': _lyric},
        {'lrc': '', 'lyrics': null, 'lyric': _lyric},
      ]) {
        payload = value;
        final reply = await fixture.request(type: 'lyrics');
        expect(reply.status, 200);
        expect(reply.data, {'lyrics': _lyric});
      }
      for (final value in [
        null,
        '',
        '  ',
        {},
        {'lrc': null},
        {'url': _media},
      ]) {
        payload = value;
        final reply = await fixture.request(type: 'lyrics');
        expect(reply.status, 200);
        expect(reply.data, {'lyrics': ''});
      }
      for (final value in [
        _media,
        'http://user:password@media.example/audio.mp3',
        {'lyric': _media},
        {'lyrics': 123},
        <Object>[],
      ]) {
        payload = value;
        final reply = await fixture.request(type: 'lyrics');
        expect(reply.status, 502);
        expect(reply.data, {'error': 502});
      }
    },
  );

  test(
    'pictures accept url and pic without borrowing lyric fields; missing covers are optional',
    () async {
      Object? payload;
      final fixture = await _start((request) => _json(request, payload));
      for (final value in [
        _cover,
        {'url': _cover},
        {'pic': _cover},
        {'url': null, 'pic': _cover},
        {'url': '', 'pic': _cover, 'lrc': _lyric},
      ]) {
        payload = value;
        final reply = await fixture.request(type: 'pic');
        expect(reply.status, 200);
        expect(reply.data, {'url': _cover});
      }
      for (final value in [
        null,
        '',
        {},
        {'url': null},
        {'pic': ''},
        {'lrc': _lyric},
      ]) {
        payload = value;
        final reply = await fixture.request(type: 'pic');
        expect(reply.status, 200);
        expect(reply.data, {'url': null});
      }
      payload = {'pic': 123};
      expect((await fixture.request(type: 'pic')).status, 502);
    },
  );

  test(
    'audio and picture URLs apply the same HTTPS and credential checks',
    () async {
      Object? payload;
      final fixture = await _start((request) => _json(request, payload));
      for (final type in ['url', 'pic']) {
        for (final url in [
          'http://media.example/file',
          'https://user:password@media.example/file',
          'https://user@media.example/file',
          'https://media.example/file#fragment',
          '//media.example/file',
          '/file',
          'file:///file',
          'https:///file',
          'https://media.example/a b',
        ]) {
          payload = {'url': url};
          final reply = await fixture.request(type: type);
          expect(reply.status, 424, reason: '$type: $url');
          expect(reply.data, {'error': 424});
        }
      }
      for (final url in ['', null, 'https://media.example/audio/qishui/42']) {
        payload = {'url': url};
        expect((await fixture.request(type: 'url')).status, 424);
      }
    },
  );

  test(
    'upstream errors retain known statuses, hide bodies and never follow redirects',
    () async {
      var status = 200;
      final paths = <String>[];
      final fixture = await _start((request) async {
        paths.add(request.uri.path);
        if (request.uri.path != '/api') {
          await _json(request, []);
          return;
        }
        if (status == 302) {
          request.response.headers.set('location', '/redirected');
        }
        await _json(request, {'secret': 'must-be-dropped'}, status: status);
      });
      for (final code in [401, 403, 422, 424, 429, 503, 504, 404, 500, 302]) {
        status = code;
        final reply = await fixture.request();
        final expected = [404, 500, 302].contains(code) ? 502 : code;
        expect(reply.status, expected);
        expect(reply.data, {'error': expected});
        expect(reply.cacheControl, 'no-store, private');
      }
      expect(paths, everyElement('/api'));
    },
  );

  test(
    'malformed UTF-8, JSON, envelopes and oversized upstream bodies map to 502',
    () async {
      var mode = 0;
      final fixture = await _start((request) async {
        if (mode == 4) {
          await _json(request, {'success': false, 'data': []});
          return;
        }
        if (mode == 5) {
          await _json(request, {'unexpected': 'search must be a list'});
          return;
        }
        final bytes = switch (mode) {
          0 => utf8.encode('{broken-json'),
          1 => [255],
          _ => utf8.encode('x' * (1024 * 1024 + 1)),
        };
        if (mode == 2) {
          request.response.contentLength = bytes.length;
        }
        request.response.add(bytes);
        await request.response.close();
      });
      for (mode = 0; mode < 6; mode++) {
        final reply = await fixture.request();
        expect(reply.status, 502, reason: 'mode=$mode');
        expect(reply.data, {'error': 502});
      }
    },
  );

  test(
    'the timeout covers the response body and a later request can succeed',
    () async {
      final release = Completer<void>();
      var first = true;
      final fixture = await _start((request) async {
        if (first) {
          first = false;
          request.response.write('[');
          await request.response.flush();
          await release.future;
          request.response.write(']');
          await request.response.close();
        } else {
          await _json(request, []);
        }
      }, timeout: const Duration(milliseconds: 100));
      addTearDown(() {
        if (!release.isCompleted) {
          release.complete();
        }
      });
      final reply = await fixture.request();
      expect(reply.status, 504);
      expect(reply.data, {'error': 504});
      release.complete();
      expect((await fixture.request()).status, 200);
    },
  );

  test(
    'client creation failures are mapped without exposing details',
    () async {
      final fixture = await _start(
        (request) => _json(request, []),
        clientFactory: () => throw const SocketException('private diagnostic'),
      );
      final reply = await fixture.request();
      expect(reply.status, 502);
      expect(reply.data, {'error': 502});
    },
  );

  test(
    'at most eight upstream requests run at once and capacity recovers',
    () async {
      final release = Completer<void>();
      final started = Completer<void>();
      var count = 0;
      final fixture = await _start((request) async {
        count++;
        if (count == 8) {
          started.complete();
        }
        await release.future;
        await _json(request, []);
      }, timeout: const Duration(seconds: 5));
      addTearDown(() {
        if (!release.isCompleted) {
          release.complete();
        }
      });
      final active = List.generate(8, (_) => fixture.request());
      await started.future.timeout(const Duration(seconds: 3));
      final rejected = await fixture.request();
      expect(rejected.status, 429);
      expect(count, 8);
      release.complete();
      expect(
        (await Future.wait(active)).map((reply) => reply.status),
        everyElement(200),
      );
      expect((await fixture.request()).status, 200);
    },
  );
}
