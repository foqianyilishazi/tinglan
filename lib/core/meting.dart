import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'music_server.dart' show serverScope;
import 'native.dart';
import 'track.dart';

const _maxBytes = 1024 * 1024;
const _formatError = MusicError('没有收到有效的 Meting 数据，请检查接口地址');

// Missing or invalid tokens and additional server checks can all produce
// OPENMUSIC_AUTH_REQUIRED. Only the caller knows if it sent a credential.
class _AccessDenied implements Exception {
  const _AccessDenied([this.status]);
  final int? status;
}

String _normalizeToken(String input) {
  final value = input.trim();
  if (value.isEmpty) return '';
  final token = value.replaceFirst(
    RegExp(r'^Bearer +', caseSensitive: false),
    '',
  );
  if (token.toLowerCase() == 'bearer' || token.contains(RegExp(r'[^!-~]'))) {
    throw const MusicError('请填写完整的 API Token，不要重复添加 Bearer 或包含换行');
  }
  return token;
}

/// Direct, read-only access to a trusted Meting API. Authentication is kept
/// in this session and is never attached to images, streams or redirects.
final class MetingClient {
  MetingClient({
    required this.endpoint,
    String token = '',
    http.Client Function()? client,
  }) : _token = _normalizeToken(token),
       _client = client ?? http.Client.new {
    if (endpoint.scheme != 'https' ||
        endpoint.host.isEmpty ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.path != '/api' ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        endpoint.port < 1 ||
        endpoint.port > 65535) {
      throw const MusicError('请填写可信的 HTTPS /api 地址，不含账号、参数或片段');
    }
  }

  final Uri endpoint;
  String get accountScope => serverScope(endpoint, _token);
  String _token;
  final http.Client Function() _client;
  final _pending = <http.Client>{};
  bool _closed = false;

  void close() {
    _closed = true;
    _token = '';
    for (final client in _pending.toList()) {
      client.close();
    }
    _pending.clear();
  }

  Future<List<Track>> search(MusicSource? source, String keyword) async {
    if (keyword.trim().isEmpty) return [];
    final data = await _request(source, 'search', keyword.trim());
    if (data is! List) throw _formatError;
    return data
        .map(
          (row) => Track.fromMap(
            row as Map<String, Object?>,
            source: source ?? sourceFromName(row['source']),
          ),
        )
        .toList(growable: false);
  }

  Future<Playable> resolve(Track track) async {
    final data = await _request(track.source, 'url', track.id);
    if (data is! Map || data['url'] == null) {
      throw const MusicError('这首歌暂无可用的播放地址', issue: PlaybackIssue.unavailable);
    }
    final uri = _media(data['url']);
    if (uri.path.toLowerCase().startsWith('/audio/qishui')) {
      throw const MusicError('该汽水音频需要额外授权，无法直接播放');
    }
    return (
      uri: uri,
      duration: trackDuration(data['durationMs']) ?? track.duration,
    );
  }

  Future<Uri?> picture(Track track) async {
    final data = await _request(
      track.source,
      'pic',
      track.artworkId ?? track.id,
    );
    final value = data is Map ? data['url'] ?? data['pic'] : data;
    return value == null || value == '' ? null : _media(value);
  }

  Uri _media(Object? raw) {
    final uri = raw is String ? Uri.tryParse(raw) : null;
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri.port < 1 ||
        uri.port > 65535 ||
        (uri.origin == endpoint.origin && uri.path == endpoint.path) ||
        raw.toString().contains(RegExp(r'[\x00-\x20\x7f\\]'))) {
      throw const MusicError('服务未提供可直接读取的 HTTPS 媒体地址');
    }
    return uri;
  }

  Future<String?> lyrics(Track track) async {
    final data = await _request(track.source, 'lrc', track.lyricId ?? track.id);
    final raw = data is Map
        ? data['lrc'] ?? data['lyrics'] ?? data['lyric']
        : data;
    if (raw == null || raw == '') return null;
    if (raw is! String ||
        RegExp(r'^(?:[A-Za-z][A-Za-z0-9+.-]*:)?//').hasMatch(raw.trimLeft())) {
      throw const MusicError('未收到有效的歌词文本');
    }
    return raw.trim().isEmpty ? null : raw;
  }

  Future<Object?> _request(MusicSource? source, String type, String id) async {
    if (_closed) throw const MusicError('音乐服务已断开');
    if ((source == null
            ? type != 'search'
            : !MusicSource.metingSources.contains(source)) ||
        id.isEmpty ||
        utf8.encode(id).length > 512 ||
        id.contains(RegExp(r'[\x00-\x1f\x7f-\x9f]'))) {
      throw const MusicError('请检查音源、关键词或歌曲编号');
    }
    final request = http.Request(
      'GET',
      endpoint.replace(
        queryParameters: {
          if (source != null) 'server': source.name,
          'type': type,
          'id': id,
        },
      ),
    )..followRedirects = false;
    if (_token.isNotEmpty) request.headers['Authorization'] = 'Bearer $_token';
    final client = _client();
    _pending.add(client);
    try {
      final result = await _fetch(
        client,
        request,
        source,
        type,
      ).timeout(const Duration(seconds: 12));
      if (_closed) throw const MusicError('音乐服务已断开');
      return result;
    } on _AccessDenied catch (denied) {
      final status = denied.status == null ? '' : '（HTTP ${denied.status}）';
      final hint = _token.isEmpty
          ? '本次未填写 API Token，请填写后重试。'
          : '请求已携带 API Token，请核对令牌是否有效，以及服务是否允许仅用 Token 访问。';
      throw MusicError('Meting 拒绝访问$status。$hint', issue: PlaybackIssue.access);
    } on TimeoutException {
      throw const MusicError(
        'Meting 连接超时，请重试',
        retryable: true,
        issue: PlaybackIssue.timeout,
      );
    } on FormatException {
      throw _formatError;
    } on http.ClientException {
      throw const MusicError(
        '无法连接 Meting，请检查地址和网络',
        retryable: true,
        issue: PlaybackIssue.connection,
      );
    } on IOException {
      throw const MusicError('连接失败，请检查网络和证书');
    } finally {
      if (_pending.remove(client)) client.close();
    }
  }
}

Future<Object?> _fetch(
  http.Client client,
  http.Request request,
  MusicSource? source,
  String type,
) async {
  final response = await client.send(request);
  final status = response.statusCode;
  if (type == 'pic') {
    if (status == 404) return null;
    if (status == 302) {
      final redirect = response.headers['location'];
      if (redirect == null || redirect.isEmpty) throw _formatError;
      return redirect;
    }
  }
  if (status != 200 && status != 401 && status != 403 && status != 503) {
    throw MusicError(
      switch (status) {
        422 => '请在官方平台完成音源账号验证',
        429 => '请求过于频繁，请稍后重试',
        _ => 'Meting 请求失败（$status）',
      },
      issue: status == 422
          ? PlaybackIssue.access
          : PlaybackIssue.httpStatus(status),
      retryable: const {500, 502, 503, 504}.contains(status),
    );
  }
  final body = BytesBuilder(copy: false);
  if ((response.contentLength ?? 0) > _maxBytes) throw _formatError;
  await for (final chunk in response.stream) {
    if (body.length + chunk.length > _maxBytes) throw _formatError;
    body.add(chunk);
  }
  final bytes = body.takeBytes();
  if (status != 200) {
    try {
      final error = jsonDecode(utf8.decode(bytes));
      if (error is Map) _checkCode(error['code'], status: status);
    } on FormatException {
      // A reverse proxy may return HTML. Never display a raw error body.
    }
    if (status == 503) {
      throw const MusicError(
        '音源暂不可用，请稍后重试',
        retryable: true,
        issue: PlaybackIssue.server,
      );
    }
    throw _AccessDenied(status);
  }
  final mime = response.headers['content-type']
      ?.split(';')
      .first
      .trim()
      .toLowerCase();
  if (mime == 'text/html') throw _formatError;
  if (type == 'search') {
    final api = request.url;
    return Isolate.run(() => _songs(bytes, api, source));
  }
  final text = utf8.decode(bytes);
  if (type == 'lrc' &&
      mime != 'application/json' &&
      !text.trimLeft().startsWith('{') &&
      !text.trimLeft().startsWith('"')) {
    if (text.trimLeft().startsWith('<')) throw _formatError;
    return text;
  }
  final data = _unpack(text);
  if (type != 'url' || data is! Map) return data;
  if (source == null) throw _formatError;
  _normalizeDuration(data, source, search: false);
  return nativeRequest({'op': 'url', 'server': source.name, 'data': data});
}

void _checkCode(Object? code, {int? status}) {
  switch (code) {
    case 'OPENMUSIC_AUTH_REQUIRED':
      throw _AccessDenied(status);
    case 'OPENMUSIC_AUTH_BUSY':
      throw const MusicError('Meting 授权服务繁忙，请稍后重试');
    case 'MUSIC_URL_UNAVAILABLE':
      throw const MusicError('这首歌暂无可用的播放地址', issue: PlaybackIssue.unavailable);
    case 'MUSIC_ACCOUNT_UNAVAILABLE' || 'MUSIC_ACCOUNT_INVALID':
      throw const MusicError('该音源暂无可用账号，请切换音源');
    case 'MUSIC_VERIFICATION_REQUIRED':
      throw const MusicError('请在官方平台完成音源账号验证', issue: PlaybackIssue.access);
  }
}

Object? _unpack(String text) {
  final data = jsonDecode(text);
  if (data is! Map) return data;
  _checkCode(data['code']);
  if (data['success'] == false || data['error'] != null) {
    throw const MusicError('Meting 未能完成请求，请检查音源或访问权限');
  }
  return data.containsKey('data') ? data['data'] : data;
}

Object? _songs(Uint8List bytes, Uri api, MusicSource? source) {
  final data = _unpack(utf8.decode(bytes));
  if (data is! List) throw _formatError;
  for (final row in data.whereType<Map>()) {
    // Last-resort aliases. Rust still validates IDs, deduplicates and strips
    // every URL before returning a track that could enter the library.
    final url = _resource(row['url'], api, 'url');
    final actual =
        source ?? sourceFromName(row['source'] ?? row['server'] ?? url?.server);
    if (!MusicSource.metingSources.contains(actual)) continue;
    if (source == null) row['source'] = actual.name;
    if (url?.server == actual.name) row['hash'] ??= url?.id;
    final pic = _resource(row['pic'], api, 'pic');
    if (pic?.server == actual.name) row['pic_id'] ??= pic?.id;
    final lrc = _resource(row['lrc'], api, 'lrc');
    if (lrc?.server == actual.name) row['lyric_id'] ??= lrc?.id;
    _normalizeDuration(row, actual, search: true);
  }
  return nativeRequest({
    'op': 'search',
    if (source != null) 'server': source.name,
    'data': data,
  });
}

({String? server, String? id})? _resource(Object? value, Uri api, String type) {
  if (value is! String) return null;
  final link = Uri.tryParse(value);
  if (link == null ||
      link.hasFragment ||
      link.userInfo.isNotEmpty ||
      link.path != api.path ||
      link.hasAuthority != link.hasScheme ||
      (link.hasScheme &&
          (link.scheme != 'https' ||
              link.host.isEmpty ||
              link.origin != api.origin))) {
    return null;
  }
  try {
    final query = link.queryParametersAll;
    if (query.values.any((values) => values.length != 1) ||
        query['type']?.single != type) {
      return null;
    }
    return (server: query['server']?.single, id: query['id']?.single);
  } on FormatException {
    return null;
  }
}

// Only 3.4.13 search results for Kugou and Qishui report seconds. Kugou's
// untyped stream duration is ambiguous, so keep the search duration instead.
void _normalizeDuration(Map row, MusicSource source, {required bool search}) {
  final value = row.remove('duration');
  if (value == null ||
      row['interval'] != null ||
      row['dt'] != null ||
      (!search && source == MusicSource.kugou)) {
    return;
  }
  final seconds =
      search && (source == MusicSource.kugou || source == MusicSource.qishui);
  row[seconds ? 'interval' : 'dt'] = value;
}
