import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';

import '../../core/track.dart';

typedef StreamHeaders = Map<String, String> Function(Track, Uri);

/// just_audio supplies a track-specific loopback URI to the OS. Keep the
/// remote URL and credentials in Dart, and never follow a remote redirect.
class ProtectedAudio extends StreamAudioSource {
  ProtectedAudio(
    Uri uri,
    Map<String, String> headers, {
    http.Client Function()? client,
  }) : _uri = uri,
       _headers = headers,
       _client = client ?? http.Client.new;

  Uri? _uri;
  Map<String, String> _headers;
  final http.Client Function() _client;
  final _pending = <http.Client>{};
  // The native decoder only sees a loopback failure. Keep the safe reason
  // and retry policy together, never the original transport exception.
  MusicError? _failure;
  MusicError? get failure => _failure;
  PlaybackIssue? get issue => _failure?.issue;

  static PlaybackIssue classify(Object? cause) => switch (cause) {
    TimeoutException() => PlaybackIssue.timeout,
    SocketException() || http.ClientException() => PlaybackIssue.connection,
    MusicError(:final issue) => issue ?? PlaybackIssue.unknown,
    _ => PlaybackIssue.unknown,
  };

  static bool canRetry(Object cause) => switch (cause) {
    TimeoutException() || SocketException() || http.ClientException() => true,
    MusicError(:final issue, :final retryable) =>
      retryable &&
          issue != PlaybackIssue.access &&
          issue != PlaybackIssue.account,
    _ => false,
  };

  MusicError _redact(Object cause, String message) {
    if (_uri == null) return const MusicError('播放会话已结束');
    return _failure = MusicError(
      message,
      issue: classify(cause),
      retryable: canRetry(cause),
    );
  }

  // just_audio may keep an old source registered until the player is disposed.
  void close() {
    _headers = const {};
    _uri = null;
    for (final client in _pending.toList()) {
      client.close();
    }
    _pending.clear();
  }

  void _finish(http.Client client) {
    if (_pending.remove(client)) client.close();
  }

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final uri = _uri;
    if (uri == null || uri.scheme != 'https') throw const MusicError('播放会话已结束');
    final client = _client();
    _pending.add(client);
    try {
      final request = http.Request('GET', uri)
        ..followRedirects = false
        ..headers.addAll(_headers)
        ..headers['Accept-Encoding'] = 'identity';
      if (start != null) {
        request.headers['Range'] = 'bytes=$start-${end == null ? '' : end - 1}';
      }
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 20));
      final type =
          response.headers['content-type']
              ?.split(';')
              .first
              .trim()
              .toLowerCase() ??
          'application/octet-stream';
      if (_uri == null ||
          ![200, 206].contains(response.statusCode) ||
          type.startsWith('text/') ||
          type.contains('json') ||
          type.contains('xml')) {
        throw MusicError(
          '服务未返回可播放的音频',
          retryable: const {
            408,
            500,
            502,
            503,
            504,
          }.contains(response.statusCode),
          issue:
              PlaybackIssue.httpStatus(response.statusCode) ??
              PlaybackIssue.unavailable,
        );
      }
      int? offset, total;
      var length = response.contentLength;
      if (response.statusCode == 206) {
        final range = RegExp(
          r'^bytes (\d+)-(\d+)/(\d+|\*)$',
        ).firstMatch(response.headers['content-range'] ?? '');
        if (range == null) throw const MusicError('音频分段信息不完整');
        offset = int.parse(range[1]!);
        final last = int.parse(range[2]!);
        total = int.tryParse(range[3]!);
        final size = last - offset + 1;
        if (offset != (start ?? 0) ||
            size <= 0 ||
            (length != null && length != size) ||
            (end != null && last >= end) ||
            (total != null && last >= total)) {
          throw const MusicError('音频分段与请求不匹配');
        }
        length = size;
      }
      _failure = null;
      return StreamAudioResponse(
        sourceLength: total,
        contentLength: length,
        offset: offset,
        rangeRequestsSupported:
            offset != null ||
            (start == null && response.headers['accept-ranges'] == 'bytes'),
        contentType: type,
        stream: _read(response.stream, client),
      );
    } catch (e) {
      _finish(client);
      // Do not let just_audio log transport exceptions containing signed URLs.
      throw _redact(e, '无法读取音乐服务的音频');
    }
  }

  Stream<List<int>> _read(Stream<List<int>> stream, http.Client client) async* {
    try {
      await for (final bytes in stream.timeout(const Duration(seconds: 30))) {
        if (_uri == null) break;
        yield bytes;
      }
    } catch (e) {
      if (_uri != null) throw _redact(e, '音频连接中断');
    } finally {
      _finish(client);
    }
  }
}
