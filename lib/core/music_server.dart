import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'track.dart';

/// An authenticated music library, kept only for the selected session.
abstract class MusicServer {
  /// Stable digest of the authenticated identity, available after ping().
  String get accountScope;
  void close() {}
  Future<void> ping();
  Future<List<Track>> randomSongs();
  Future<List<Track>> search(String keyword);
  bool owns(Track track);
  Future<Playable> resolve(Track track);
  Map<String, String> streamHeaders(Track track) => const {};
  Future<Uint8List?> artwork(Track track) async => null;
  Future<String?> lyrics(Track track) async => null;
}

/// Read-only server metadata, separate from editable, integer-ID local lists.
class ServerPlaylist {
  const ServerPlaylist({
    required this.id,
    required this.name,
    this.owner,
    this.songCount,
  });

  final String id;
  final String name;
  final String? owner;
  final int? songCount;
}

/// Catalog-backed servers share paging and read-only playlists. Directory
/// servers use their own listing API instead of pretending to have an index.
abstract class LibraryServer extends MusicServer {
  Future<({List<Track> songs, int nextOffset, bool hasMore})> songPage({
    int offset = 0,
    int limit = 100,
    String query = '',
  });
  Future<List<ServerPlaylist>> playlists();
  Future<List<Track>> playlistSongs(String id);
}

String serverScope(Uri base, String username) => sha256
    .convert(utf8.encode(jsonEncode([base.toString(), username])))
    .toString();

/// Bounded metadata/cover requests. Streaming audio has its own transport.
class ServerHttp {
  ServerHttp(this.base, {http.Client Function()? client})
    : _client = client ?? http.Client.new {
    if (!safeServerUri(base) || base.hasQuery) {
      throw const MusicError('请填写不含账号、参数或片段的 HTTPS 服务地址');
    }
  }
  final Uri base;
  final http.Client Function() _client;
  final _pending = <http.Client>{};
  bool _closed = false;
  bool get closed => _closed;

  // A WebDAV scan or a multi-library search may issue more requests after
  // the user leaves. Stop both the active reads and any subsequent work.
  void close() {
    _closed = true;
    for (final client in _pending.toList()) {
      client.close();
    }
    _pending.clear();
  }

  Future<http.Response> send(
    http.Request request, {
    Set<int> ok = const {200},
    int limit = 2097152,
  }) async {
    if (_closed) throw const MusicError('音乐服务已断开');
    if (!safeServerUri(request.url) || request.url.origin != base.origin) {
      throw const MusicError('请求地址不属于所选服务');
    }
    request.followRedirects = false;
    final client = _client();
    _pending.add(client);
    try {
      final response = await _read(
        client,
        request,
        ok,
        limit,
      ).timeout(const Duration(seconds: 15));
      if (_closed) throw const MusicError('音乐服务已断开');
      return response;
    } on MusicError {
      rethrow;
    } on TimeoutException {
      throw const MusicError('连接音乐服务超时，请重试', retryable: true);
    } on SocketException {
      throw const MusicError('无法连接音乐服务，请检查网络和地址', retryable: true);
    } on HandshakeException {
      throw const MusicError('无法验证音乐服务的 HTTPS 证书');
    } on Exception {
      throw const MusicError('无法连接音乐服务，请检查网络和地址');
    } finally {
      if (_pending.remove(client)) client.close();
    }
  }

  Future<http.Response> _read(
    http.Client client,
    http.Request request,
    Set<int> ok,
    int limit,
  ) async {
    final response = await client.send(request);
    final status = response.statusCode;
    if (!ok.contains(status)) {
      throw MusicError(switch (status) {
        401 => '身份验证失败，请检查访问凭据',
        403 => '当前账号没有访问权限',
        404 => '找不到音乐服务，请检查地址和路径',
        429 => '请求过于频繁，请稍后重试',
        >= 300 && < 400 => '服务要求跳转，请直接填写最终的 HTTPS 地址',
        _ => '音乐服务请求失败（HTTP $status）',
      }, retryable: const {500, 502, 503, 504}.contains(status));
    }
    final bytes = BytesBuilder(copy: false);
    if ((response.contentLength ?? 0) > limit) throw const MusicError('服务响应过大');
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > limit) throw const MusicError('服务响应过大');
      bytes.add(chunk);
    }
    return http.Response.bytes(
      bytes.takeBytes(),
      status,
      headers: response.headers,
    );
  }
}

bool safeServerUri(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host.isNotEmpty &&
    !uri.hasFragment &&
    uri.userInfo.isEmpty &&
    !uri.authority.contains('@') &&
    uri.port > 0 &&
    uri.port <= 65535;
