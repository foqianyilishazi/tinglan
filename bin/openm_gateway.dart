import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

// Only a trusted, authenticating frontend on the same host may call this port.
const _types = {'search', 'url', 'lyrics', 'pic'};
const _sources = {'netease', 'tencent', 'qishui', 'kugou'};
const _limit = 1024 * 1024;
final _metingAccount = RegExp(r'^acct_[A-Za-z0-9_-]{16,64}$');
final _legacyAccount = RegExp(r'^[A-Za-z0-9_.:-]{1,128}$');
final _random = Random.secure();
final _emptyHash = sha256.convert(const <int>[]).toString();
final _urlPrefix = RegExp(r'^(?:[A-Za-z][A-Za-z0-9+.-]*:)?//');

String _encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

bool _validSecret(String value) =>
    value.isNotEmpty && !value.contains(RegExp(r'[^!-~]'));

String _required(String key) {
  final value = Platform.environment[key] ?? '';
  if (!_validSecret(value)) {
    throw StateError('缺少或无效的环境变量：$key');
  }
  return value;
}

bool _validEndpoint(Uri endpoint) =>
    endpoint.host.isNotEmpty &&
    endpoint.path == '/api' &&
    endpoint.userInfo.isEmpty &&
    !endpoint.hasQuery &&
    !endpoint.hasFragment &&
    (endpoint.scheme == 'https' ||
        (endpoint.scheme == 'http' && endpoint.host == '127.0.0.1'));

HttpClient _directClient() => HttpClient()..findProxy = (_) => 'DIRECT';

final class _Failure implements Exception {
  const _Failure(this.status);
  final int status;
}

/// A loopback-only adapter for an already authenticated, trusted frontend.
///
/// The frontend must supply the verified upstream account and shared key. This
/// handler does not authenticate devices or create upstream login sessions.
/// Tests may bind [serve] to an ephemeral loopback port and shorten [timeout].
final class OpenMGateway {
  OpenMGateway({
    required Uri endpoint,
    required String token,
    required String frontKey,
    this.metingV3 = false,
    this.timeout = const Duration(seconds: 10),
    HttpClient Function()? clientFactory,
  }) : _endpoint = endpoint,
       _token = token,
       _frontKey = frontKey,
       _clientFactory = clientFactory ?? _directClient {
    if (!_validEndpoint(endpoint)) {
      throw ArgumentError(
        'OPENM_METING_URL 必须是 HTTPS 或本机 127.0.0.1 HTTP 的 /api 地址',
      );
    }
    if (!_validSecret(token)) {
      throw ArgumentError('OPENM_METING_TOKEN 必须是非空可打印非空格 ASCII 字符');
    }
    if (!_validSecret(frontKey) || frontKey.length < 32 || frontKey == token) {
      throw ArgumentError('OPENM_FRONT_KEY 必须是至少 32 位的独立随机密钥');
    }
    if (timeout <= Duration.zero) {
      throw ArgumentError('timeout 必须大于零');
    }
  }

  final Uri _endpoint;
  final String _token;
  final String _frontKey;
  final HttpClient Function() _clientFactory;
  final bool metingV3;
  final Duration timeout;
  int _active = 0;

  String _account(HttpHeaders headers) {
    final keys = headers['x-openm-key'];
    final users = headers['x-openm-account'];
    if (keys == null ||
        keys.length != 1 ||
        keys.single.length != _frontKey.length ||
        users == null ||
        users.length != 1 ||
        !(metingV3 ? _metingAccount : _legacyAccount).hasMatch(users.single)) {
      throw const _Failure(401);
    }
    var diff = 0;
    for (var i = 0; i < _frontKey.length; i++) {
      diff |= _frontKey.codeUnitAt(i) ^ keys.single.codeUnitAt(i);
    }
    if (diff != 0) {
      throw const _Failure(401);
    }
    return users.single;
  }

  Uri _target(HttpRequest request) {
    if (request.method != 'GET') {
      throw const _Failure(405);
    }
    if (request.uri.path != '/api') {
      throw const _Failure(404);
    }
    if (request.contentLength > 0 || request.headers.chunkedTransferEncoding) {
      throw const _Failure(400);
    }
    final query = request.uri.queryParametersAll;
    if (query.values.any((v) => v.length != 1)) {
      throw const _Failure(400);
    }
    final server = query['server']?.single;
    final type = query['type']?.single;
    final id = query['id']?.single.trim() ?? '';
    final aggregate = server == null && type == 'search';
    if (query.length != (aggregate ? 2 : 3) ||
        (!aggregate && !_sources.contains(server)) ||
        !_types.contains(type) ||
        id.isEmpty ||
        utf8.encode(id).length > 512 ||
        id.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      throw const _Failure(400);
    }
    // Translate before signing: Meting authenticates the exact upstream query.
    final upstreamType = metingV3 && type == 'lyrics' ? 'lrc' : type;
    return _endpoint.replace(
      queryParameters: {'server': ?server, 'type': upstreamType, 'id': id},
    );
  }

  Future<List<int>> _aggregate(
    HttpClient client,
    Uri uri,
    String account,
  ) async {
    final failures = <int>[];
    final groups = await Future.wait(
      _sources.map((source) async {
        final target = uri.replace(
          queryParameters: {'server': source, ...uri.queryParameters},
        );
        try {
          final bytes = await _fetch(client, target, account).timeout(timeout);
          final rows = jsonDecode(utf8.decode(bytes)) as List;
          final seen = <String>{};
          return rows
              .cast<Map<String, dynamic>>()
              .where((row) => seen.add(row['id'].toString()))
              .take(100)
              .map((row) => row..['source'] = source)
              .iterator;
        } on _Failure catch (error) {
          failures.add(error.status);
        } on TimeoutException {
          failures.add(504);
        } on Exception {
          failures.add(502);
        }
        return null;
      }),
    );
    final results = <Map<String, dynamic>>[];
    // Interleave sources so the client's 100-song limit cannot hide a provider.
    final active = groups.nonNulls.toList();
    while (active.isNotEmpty && results.length < 100) {
      active.removeWhere((group) => !group.moveNext());
      for (final group in active) {
        results.add(group.current);
        if (results.length == 100) break;
      }
    }
    if (results.isEmpty && failures.isNotEmpty) {
      for (final status in [401, 403, 429, 504]) {
        if (failures.contains(status)) throw _Failure(status);
      }
      throw _Failure(failures.first);
    }
    return _responseBytes(results);
  }

  void _sign(HttpHeaders headers, Uri uri, {required String? account}) {
    // No account is allowed only on the CLI's fixed read-only pairing check.
    // A missing identity on /api must never become a system request.
    if (account == null &&
        (!metingV3 || uri != _endpoint.resolve('/admin/check'))) {
      throw const _Failure(401);
    }
    final assertion = _encode(
      utf8.encode(
        jsonEncode({
          'v': 1,
          if (metingV3) 'aud': uri.origin,
          'sub': account ?? 'openmusic:system',
          'purpose': account == null ? 'system' : 'account',
          'ts': DateTime.now().millisecondsSinceEpoch ~/ 1000,
          'nonce': _encode(List.generate(18, (_) => _random.nextInt(256))),
        }),
      ),
    );
    final target = uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
    final message = '$assertion\nGET\n$target\n$_emptyHash';
    final mac = Hmac(sha256, utf8.encode(_token)).convert(utf8.encode(message));
    headers
      ..set(HttpHeaders.authorizationHeader, 'Bearer $_token')
      ..set('X-OpenMusic-Assertion', assertion)
      ..set('X-OpenMusic-Signature', _encode(mac.bytes));
  }

  /// Server-side operator command only. Never mounted by [serve].
  Future<void> checkMeting() async {
    if (!metingV3) throw StateError('预检仅适用于 meting-v3');
    final client = _clientFactory();
    try {
      await _probe(client).timeout(timeout);
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _probe(HttpClient client) async {
    final uri = _endpoint.resolve('/admin/check');
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    _sign(request.headers, uri, account: null);
    final response = await request.close();
    if (response.statusCode != 200) throw _Failure(response.statusCode);
    final data = jsonDecode(await _readText(response, 64 * 1024));
    if (data is! Map || data['success'] != true) {
      throw const FormatException('未收到有效的授权确认');
    }
  }

  Future<List<int>> _fetch(HttpClient client, Uri uri, String account) async {
    final outgoing = await client.getUrl(uri);
    outgoing.followRedirects = false;
    _sign(outgoing.headers, uri, account: account);
    final upstream = await outgoing.close();
    final status = upstream.statusCode;
    final type = uri.queryParameters['type']!;
    if (metingV3 && type == 'pic') {
      // Do not follow the redirect or forward signed headers to a media host.
      if (status == 302) {
        final location = upstream.headers.value(HttpHeaders.locationHeader);
        return _responseBytes({'url': _httpsUrl(location)});
      }
      if (status == 404) return _responseBytes({'url': null});
    }
    if (status != 200) {
      const known = {401, 403, 422, 424, 429, 503, 504};
      throw _Failure(known.contains(status) ? status : 502);
    }
    final text = await _readText(upstream, _limit);
    if (type == 'lrc' &&
        upstream.headers.contentType?.mimeType == 'text/plain') {
      return _responseBytes(_filter(text, 'lyrics'));
    }
    final decoded = jsonDecode(text);
    if (decoded is Map && decoded['success'] == false) {
      throw const _Failure(502);
    }
    final data = decoded is Map && decoded.containsKey('data')
        ? decoded['data']
        : decoded;
    return _responseBytes(
      _filter(
        data,
        type == 'lrc' ? 'lyrics' : type,
        meting: metingV3 ? uri : null,
      ),
    );
  }

  Future<void> serve(HttpRequest request) async {
    final response = request.response;
    response.headers
      ..contentType = ContentType.json
      ..set(HttpHeaders.cacheControlHeader, 'no-store, private');
    response.persistentConnection = false;
    var status = 200;
    List<int>? body;
    try {
      if (request.connectionInfo?.remoteAddress.isLoopback != true) {
        throw const _Failure(403);
      }
      final account = _account(request.headers);
      final uri = _target(request);
      final aggregate = !uri.queryParameters.containsKey('server');
      final slots = aggregate ? _sources.length : 1;
      if (_active + slots > 8) {
        throw const _Failure(429);
      }
      final client = _clientFactory();
      _active += slots;
      try {
        body = aggregate
            ? await _aggregate(client, uri, account)
            : await _fetch(client, uri, account).timeout(timeout);
      } finally {
        client.close(force: true);
        _active -= slots;
      }
    } on _Failure catch (error) {
      status = error.status;
    } on TimeoutException {
      status = 504;
    } catch (_) {
      status = 502;
    }
    if (status != 200) {
      stderr.writeln('openm_gateway status=$status');
    }
    try {
      response.statusCode = status;
      response.add(body ?? utf8.encode('{"error":$status}'));
      await response.close();
    } on IOException {
      // The requesting device may have disconnected during a track change.
    }
  }
}

Future<String> _readText(HttpClientResponse response, int limit) async {
  if (response.contentLength > limit) throw const FormatException('响应过大');
  final body = BytesBuilder(copy: false);
  await for (final chunk in response) {
    if (body.length + chunk.length > limit) throw const FormatException('响应过大');
    body.add(chunk);
  }
  return utf8.decode(body.takeBytes());
}

List<int> _responseBytes(Object data) {
  final bytes = utf8.encode(jsonEncode(data));
  if (bytes.length > _limit) throw const _Failure(502);
  return bytes;
}

const _duration = {'durationMs', 'dt', 'interval', 'duration', 'time'};
const _fields = {'name', 'title', 'album', 'album_name', ..._duration};

Map<String, Object> _scalarFields(Map row, Set<String> names) => {
  for (final key in names)
    if (row[key] is String || row[key] is num) key: row[key] as Object,
};

// Keep in sync with resource_id in rust/src/sources.rs for direct gateways.
Object? _resourceId(Object? value) {
  if (value is num) return value;
  if (value is! String || value.contains(RegExp(r'[\x00-\x1f\x7f-\x9f]'))) {
    return null;
  }
  final id = value.trim();
  if (id.isEmpty ||
      utf8.encode(id).length > 512 ||
      id.startsWith('//') ||
      id.contains('://')) {
    return null;
  }
  return id;
}

// Some Meting rows (notably NetEase) have no id field. Only extract the ID
// from a matching API link; never persist or issue a request to that link.
Object? _linkId(Uri? api, Object? raw, String type) {
  if (api == null || raw is! String) return null;
  final link = Uri.tryParse(raw);
  if (link == null ||
      link.path != api.path ||
      link.hasFragment ||
      link.userInfo.isNotEmpty) {
    return null;
  }
  if (link.hasScheme || link.hasAuthority) {
    if (link.scheme != api.scheme ||
        link.host != api.host ||
        link.port != api.port) {
      return null;
    }
  }
  try {
    final query = link.queryParametersAll;
    if (query.values.any((values) => values.length != 1) ||
        query['server']?.single != api.queryParameters['server'] ||
        query['type']?.single != type) {
      return null;
    }
    return _resourceId(query['id']?.single);
  } on FormatException {
    return null;
  }
}

// Meting 3.4.13 providers use different units for search and playback.
// Do not infer the unit from magnitude: even a 2-second clip is valid.
void _normalizeDuration(Map<String, Object> result, Uri api) {
  final value = result.remove('duration');
  if (value == null ||
      result.keys.any(const {'durationMs', 'dt', 'interval'}.contains)) {
    return;
  }
  final server = api.queryParameters['server'];
  final search = api.queryParameters['type'] == 'search';
  // Kugou URL responses mix timeLength and duration without a unit. Let the
  // client use the normalized search duration until the player knows better.
  if (!search && server == 'kugou') return;
  final seconds = search && (server == 'qishui' || server == 'kugou');
  final ms = (double.tryParse(value.toString()) ?? 0) * (seconds ? 1000 : 1);
  if (ms >= 1 && ms <= 86400000) result['durationMs'] = ms.round();
}

Map<String, Object>? _song(Map row, Uri? meting) {
  final id =
      _resourceId(row['id']) ??
      _resourceId(row['songId']) ??
      _resourceId(row['mid']) ??
      _resourceId(row['hash']) ??
      _linkId(meting, row['url'], 'url');
  if (id == null) return null;
  final result = _scalarFields(row, _fields)..['id'] = id;
  if (meting != null) _normalizeDuration(result, meting);
  final artworkId =
      _resourceId(row['artworkId']) ??
      _resourceId(row['pic_id']) ??
      _linkId(meting, row['pic'], 'pic');
  final lyricId =
      _resourceId(row['lyricId']) ??
      _resourceId(row['lyric_id']) ??
      _linkId(meting, row['lrc'], 'lrc');
  if (artworkId != null) {
    result['artworkId'] = artworkId.toString();
  }
  if (lyricId != null) {
    result['lyricId'] = lyricId.toString();
  }
  final artist = row['artist'] ?? row['author'];
  if (artist is String) {
    result['artist'] = artist;
  }
  if (artist is List) {
    result['artist'] = artist
        .map((a) => a is Map ? a['name'] : a)
        .whereType<String>()
        .toList();
  }
  return result;
}

// These aliases match lib/core/gateway.dart. Never use an audio URL as lyrics.
String? _optionalText(Object? data, List<String> fields) {
  if (data == null) {
    return null;
  }
  if (data is String) {
    return data.trim().isEmpty ? null : data;
  }
  if (data is Map) {
    for (final field in fields) {
      final value = data[field];
      if (value == null) {
        continue;
      }
      if (value is! String) {
        throw const _Failure(502);
      }
      if (value.trim().isNotEmpty) {
        return value;
      }
    }
    return null;
  }
  throw const _Failure(502);
}

String _httpsUrl(Object? value) {
  final raw = value is String ? value.trim() : '';
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      raw.contains(RegExp(r'[\x00-\x20\x7f]'))) {
    throw const _Failure(424);
  }
  return raw;
}

Object _filter(Object? data, String type, {Uri? meting}) {
  if (type == 'lyrics') {
    final text = _optionalText(data, const ['lrc', 'lyrics', 'lyric']) ?? '';
    if (_urlPrefix.hasMatch(text.trim())) {
      throw const _Failure(502);
    }
    return {'lyrics': text};
  }
  if (type == 'pic') {
    final raw = _optionalText(data, const ['url', 'pic']);
    return {'url': raw == null ? null : _httpsUrl(raw)};
  }
  if (type == 'search' && data is List) {
    final rows = data
        .whereType<Map>()
        .map((row) => _song(row, meting))
        .nonNulls
        .toList();
    if (meting != null && data.isNotEmpty && rows.isEmpty) {
      throw const _Failure(502);
    }
    return rows;
  }
  if (type == 'url' && data is Map) {
    final raw = _httpsUrl(data['url']);
    if (Uri.parse(raw).path.startsWith('/audio/qishui')) {
      throw const _Failure(424);
    }
    final fields = _scalarFields(data, _duration);
    if (meting != null) _normalizeDuration(fields, meting);
    return {'url': raw, ...fields};
  }
  throw const _Failure(502);
}

Future<void> main(List<String> args) async {
  if (args.isNotEmpty && (args.length != 1 || args.first != '--check-meting')) {
    stderr.writeln('用法：openm-gateway [--check-meting]');
    exitCode = 64;
    return;
  }
  final endpoint = Uri.tryParse(_required('OPENM_METING_URL'));
  if (endpoint == null) {
    throw StateError('OPENM_METING_URL 无效');
  }
  final gateway = OpenMGateway(
    endpoint: endpoint,
    metingV3: switch (Platform.environment['OPENM_METING_PROTOCOL']) {
      null || 'openm-json' => false,
      'meting-v3' => true,
      _ => throw StateError('OPENM_METING_PROTOCOL 必须是 openm-json 或 meting-v3'),
    },
    token: _required('OPENM_METING_TOKEN'),
    frontKey: _required('OPENM_FRONT_KEY'),
  );
  if (args.isNotEmpty) {
    try {
      await gateway.checkMeting();
      stdout.writeln('METING_CHECK_OK：Meting 接受了预检请求。未验证用户会话或播放权限。');
    } catch (error) {
      // Never print response bodies, exception text or credentials.
      final reason = switch (error) {
        _Failure(status: 401 || 403) =>
          'HTTP ${error.status}，请核对 Token、服务器时钟和反向代理的签名头。',
        _Failure() => 'HTTP ${error.status}，请检查 /admin/check 的内部访问路径。',
        TimeoutException() => '请求超时，请检查上游地址和网络。',
        FormatException() => '未收到有效的授权确认，请核对 Meting 地址和版本。',
        StateError() => '请使用 meting-v3 模式。',
        _ => '连接失败，请检查地址、网络及 TLS 证书。',
      };
      stderr.writeln('METING_CHECK_FAILED：$reason');
      exitCode = 1;
    }
    return;
  }
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 8787);
  server.idleTimeout = const Duration(seconds: 15);
  await for (final request in server) {
    unawaited(gateway.serve(request));
  }
}
