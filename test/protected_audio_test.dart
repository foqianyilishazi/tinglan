import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:openm/core/music_server.dart';
import 'package:openm/core/track.dart';
import 'package:openm/playback/src/protected_audio.dart';

final _uri = Uri.parse('https://music.example:8443/library/song.mp3');
const _headers = {'Authorization': 'Basic fixture-only'};
final _redacted = isA<MusicError>().having(
  (e) => e.message,
  'sanitized error',
  allOf(isNot(contains('fixture-only')), isNot(contains('music.example'))),
);

/// Record the actual requests, including cancellation while awaiting headers.
class _Client extends http.BaseClient {
  _Client(this.response);
  final FutureOr<http.StreamedResponse> Function() response;
  final requests = <http.BaseRequest>[];
  int closes = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    return response();
  }

  @override
  void close() => closes++;
}

http.StreamedResponse _partial(String range, {int? length}) =>
    http.StreamedResponse(
      Stream.fromIterable([
        [2],
        [3, 4],
      ]),
      206,
      contentLength: length,
      headers: {
        'content-range': range,
        'content-type': 'Audio/MPEG; charset=binary',
      },
    );

void main() {
  test('仅保留 HTTP 分类，成功分段清除旧错误', () async {
    var status = 200;
    final audio = ProtectedAudio(
      _uri,
      _headers,
      client: () =>
          _Client(() => http.StreamedResponse(const Stream.empty(), status)),
    );
    for (final entry in const {
      401: PlaybackIssue.access,
      403: PlaybackIssue.access,
      404: PlaybackIssue.unavailable,
      408: PlaybackIssue.timeout,
      410: PlaybackIssue.unavailable,
      429: PlaybackIssue.server,
      500: PlaybackIssue.server,
      501: PlaybackIssue.server,
      502: PlaybackIssue.server,
      503: PlaybackIssue.server,
      504: PlaybackIssue.timeout,
    }.entries) {
      status = entry.key;
      await expectLater(
        audio.request(),
        throwsA(
          _redacted
              .having((e) => e.issue, 'issue', entry.value)
              .having(
                (e) => e.retryable,
                'retryable',
                const {408, 500, 502, 503, 504}.contains(status),
              ),
        ),
      );
      expect(audio.issue, entry.value);
    }
    status = 200;
    await (await audio.request()).stream.drain<void>();
    expect(audio.issue, isNull);
    audio.close();
  });

  test(
    'authenticated seeks convert end-exclusive ranges and preserve bytes',
    () async {
      final client = _Client(() => _partial('bytes 2-4/10'));
      final source = ProtectedAudio(_uri, _headers, client: () => client);
      final result = await source.request(2, 5);
      final request = client.requests.single;
      expect(request.url, _uri);
      expect(request.method, 'GET');
      expect(request.headers['authorization'], _headers['Authorization']);
      expect(request.headers['accept-encoding'], 'identity');
      expect(request.headers['range'], 'bytes=2-4');
      expect(request.followRedirects, isFalse);
      expect(result.offset, 2);
      expect(result.contentLength, 3);
      expect(result.sourceLength, 10);
      expect(result.contentType, 'audio/mpeg');
      expect(result.rangeRequestsSupported, isTrue);
      expect(client.closes, 0);
      expect(await result.stream.expand((v) => v).toList(), [2, 3, 4]);
      source.close();
      expect(client.closes, 1);
    },
  );

  test(
    'open-ended seeks and cancelling a stream release the request',
    () async {
      final client = _Client(() => _partial('bytes 2-4/*', length: 3));
      final source = ProtectedAudio(_uri, _headers, client: () => client);
      final result = await source.request(2);
      expect(client.requests.single.headers['range'], 'bytes=2-');
      expect(result.sourceLength, isNull);
      expect(await result.stream.first, [2]);
      expect(client.closes, 1);
    },
  );

  test('a server ignoring Range does not report a partial response', () async {
    final client = _Client(
      () =>
          http.StreamedResponse(Stream.value([1, 2, 3]), 200, contentLength: 3),
    );
    final source = ProtectedAudio(_uri, _headers, client: () => client);
    final result = await source.request(1);
    expect(result.offset, isNull);
    expect(result.rangeRequestsSupported, isFalse);
    expect(result.contentLength, 3);
    expect(await result.stream.single, [1, 2, 3]);
    expect(client.closes, 1);
  });

  test(
    'closing a session invalidates pending, late and future requests',
    () async {
      final response = Completer<http.StreamedResponse>();
      final client = _Client(() => response.future);
      final source = ProtectedAudio(_uri, _headers, client: () => client);
      final pending = source.request(2, 5);
      source.close();
      expect(client.closes, 1);
      response.complete(_partial('bytes 2-4/10'));
      await expectLater(pending, throwsA(_redacted));
      await expectLater(source.request(), throwsA(_redacted));
      source.close();
      expect(client.requests, hasLength(1));
      expect(client.closes, 1);
    },
  );

  test(
    'refuses malformed ranges, redirects and login responses without retry',
    () async {
      for (final response in [
        _partial('malformed'),
        _partial('bytes 3-4/10'),
        _partial('bytes 2-5/10'),
        _partial('bytes 2-4/4'),
        _partial('bytes 2-4/10', length: 4),
        http.StreamedResponse(
          const Stream.empty(),
          302,
          headers: {'location': 'https://other.example/fixture-only'},
        ),
        http.StreamedResponse(const Stream.empty(), 401),
        for (final type in ['text/html', 'application/json', 'application/xml'])
          http.StreamedResponse(
            const Stream.empty(),
            200,
            headers: {'content-type': type},
          ),
      ]) {
        final client = _Client(() => response);
        final source = ProtectedAudio(_uri, _headers, client: () => client);
        await expectLater(source.request(2, 5), throwsA(_redacted));
        expect(client.requests.single.followRedirects, isFalse);
        expect(client.closes, 1);
      }
    },
  );

  test(
    'transport and stream exceptions never expose URLs or credentials',
    () async {
      final error = http.ClientException('fixture-only', _uri);
      final failed = _Client(() => throw error);
      final source = ProtectedAudio(_uri, _headers, client: () => failed);
      final connection = _redacted
          .having((e) => e.issue, 'issue', PlaybackIssue.connection)
          .having((e) => e.retryable, 'retryable', isTrue);
      await expectLater(source.request(), throwsA(connection));
      expect(failed.closes, 1);
      expect(source.issue, PlaybackIssue.connection);

      final broken = _Client(
        () => http.StreamedResponse(Stream.error(error), 200),
      );
      final audio = ProtectedAudio(_uri, _headers, client: () => broken);
      final response = await audio.request();
      await expectLater(response.stream.drain<void>(), throwsA(connection));
      expect(broken.closes, 1);
      expect(audio.issue, PlaybackIssue.connection);
    },
  );

  test(
    'cleartext audio and cross-origin metadata never send a credential',
    () async {
      final client = _Client(
        () => throw StateError('unexpected network request'),
      );
      final cleartext = _uri.replace(scheme: 'http');
      final audio = ProtectedAudio(cleartext, _headers, client: () => client);
      await expectLater(audio.request(), throwsA(_redacted));
      final server = ServerHttp(_uri, client: () => client);
      for (final url in [
        cleartext,
        _uri.replace(port: 443),
        _uri.replace(host: 'other.example'),
        _uri.replace(userInfo: 'fixture-only'),
        _uri.replace(fragment: 'fixture-only'),
      ]) {
        final request = http.Request('GET', url)..headers.addAll(_headers);
        await expectLater(server.send(request), throwsA(_redacted));
      }
      expect(client.requests, isEmpty);
    },
  );

  test(
    'metadata size limits are checked before and during streaming',
    () async {
      for (final length in [null, 4]) {
        final client = _Client(
          () => http.StreamedResponse(
            Stream.fromIterable([
              [1, 2],
              [3, 4],
            ]),
            200,
            contentLength: length,
          ),
        );
        final server = ServerHttp(_uri, client: () => client);
        await expectLater(
          server.send(http.Request('GET', _uri), limit: 3),
          throwsA(
            isA<MusicError>().having(
              (e) => e.message,
              'reason',
              contains('过大'),
            ),
          ),
        );
        expect(client.requests.single.followRedirects, isFalse);
        expect(client.closes, 1);
      }
    },
  );
}
