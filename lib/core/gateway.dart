import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'artwork_cache.dart';
import 'downloads.dart';
import 'online_history.dart';
import 'native.dart';
import 'meting.dart';
import 'music_server.dart';
import 'playlist_order.dart';
import 'track.dart';

Uri? _https(Object? value) {
  final uri = value is String ? Uri.tryParse(value) : null;
  return uri != null &&
          uri.scheme == 'https' &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty &&
          !uri.hasFragment
      ? uri
      : null;
}

Uri? gatewayUri(String address) {
  final uri = _https(address.trim());
  return uri != null && !uri.hasQuery ? uri : null;
}

String? _resourceText(Object? result, List<String> fields) {
  if (result is String) return result.trim().isEmpty ? null : result;
  if (result is Map) {
    for (final field in fields) {
      final value = result[field];
      if (value is String && value.trim().isNotEmpty) return value;
    }
  }
  return null;
}

class Gateway {
  Gateway(
    this.address, {
    http.Client Function()? client,
    String? Function(Track)? cachedPath,
    this.meting,
    String? historyScope,
    this.artworkCache,
    this.server,
    MusicSource? serverSource,
    this.aggregateMeting = false,
    this.loadPlaylistOrder,
    this.savePlaylistOrder,
    this.discardPlaylistOrder,
  }) : serverSource = server?.source ?? serverSource ?? MusicSource.subsonic,
       _historyScope = historyScope,
       _client = client ?? http.Client.new,
       assert(meting == null || server == null),
       _cachedPath = cachedPath;

  final ArtworkCache? artworkCache;
  OnlineHistory? history;
  final String? _historyScope;
  String? get historyScope => _closed ? null : history?.scope ?? _historyScope;
  final MetingClient? meting;
  final MusicServer? server;
  final MusicSource serverSource;
  final bool aggregateMeting;
  final PlaylistOrder Function(String scope, String id)? loadPlaylistOrder;
  final void Function(String, String, PlaylistOrder)? savePlaylistOrder;
  final void Function(String scope, String id)? discardPlaylistOrder;
  // Cache only for the current login. Persistence starts after authentication.
  final _playlistOrders = <String, PlaylistOrder>{};
  String? _playlistScope;
  final String Function() address;
  final http.Client Function() _client;
  final String? Function(Track)? _cachedPath;
  // At most twelve compressed covers, each limited to 2 MiB. No signed URLs
  // are persisted. A gateway change gets a separate cache key.
  final _artwork = <String, Future<Uint8List?>>{};
  final _lyricRequests = <(String, String?), Future<String?>>{};
  final _pending = <http.Client>{};
  final _closing = StreamController<void>.broadcast(sync: true);
  Stream<void> get closing => _closing.stream;
  bool get closed => _closed;
  bool _closed = false;
  bool get configured => !_closed && gatewayUri(address()) != null;

  void configurePlaylistScope(String scope) {
    if (_closed || _playlistScope == scope) return;
    _playlistScope = scope;
    _playlistOrders.clear();
  }

  PlaylistOrder playlistOrder(String id) {
    if (_closed) return PlaylistOrder.original;
    final scope = _playlistScope;
    return _playlistOrders[id] ??= scope == null
        ? PlaylistOrder.original
        : loadPlaylistOrder?.call(scope, id) ?? PlaylistOrder.original;
  }

  void setPlaylistOrder(String id, PlaylistOrder order) {
    if (_closed) return;
    _playlistOrders[id] = order;
    final scope = _playlistScope;
    if (scope != null) savePlaylistOrder?.call(scope, id, order);
  }

  void removePlaylistOrder(String id) {
    if (_closed) return;
    _playlistOrders.remove(id);
    final scope = _playlistScope;
    if (scope != null) discardPlaylistOrder?.call(scope, id);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _closing.add(null);
    unawaited(_closing.close());
    history = null;
    _playlistOrders.clear();
    server?.close();
    meting?.close();
    _artwork.clear();
    _lyricRequests.clear();
    for (final client in _pending.toList()) {
      client.close();
    }
    _pending.clear();
  }

  bool canAccess(Track track) =>
      configured &&
      (server?.owns(track) ?? MusicSource.metingSources.contains(track.source));

  bool canAccessArtwork(Track track) => track is CatalogCover
      ? configured && (server?.ownsArtwork(track) ?? false)
      : canAccess(track);

  void _requireSource(Track track) {
    if (!canAccess(track)) {
      throw const MusicError('请先连接这首歌所属的音乐服务', issue: PlaybackIssue.account);
    }
  }

  Future<List<Track>> search(MusicSource source, String keyword) async {
    if (_closed) throw const MusicError('音乐服务已断开');
    if (keyword.trim().isEmpty) return [];
    if (source == serverSource) {
      if (server == null) throw const MusicError('请先连接音乐服务器');
      return server!.search(keyword.trim());
    }
    if (server != null || !MusicSource.metingSources.contains(source)) {
      throw const MusicError('该服务不支持这个音源');
    }
    if (meting != null) {
      return meting!.search(aggregateMeting ? null : source, keyword.trim());
    }
    final result = await _request(
      source,
      'search',
      keyword.trim(),
      aggregate: aggregateMeting,
    );
    if (result is! List) throw const MusicError('网关没有返回有效的歌曲列表');
    return result
        .whereType<Map>()
        .map(
          (row) => Track.fromMap(
            row.cast<String, Object?>(),
            source: aggregateMeting
                ? sourceFromName(row['source'] ?? row['server'])
                : source,
          ),
        )
        .where((track) => MusicSource.metingSources.contains(track.source))
        .toList(growable: false);
  }

  Future<Playable> resolve(Track track) async {
    if (track is CatalogCover) throw const MusicError('请选择歌曲播放');
    // A queue item may still carry the old path after removal or relocation.
    final cached = track.source == MusicSource.local || _cachedPath == null
        ? track.path
        : _cachedPath(track);
    if (cached != null && await File(cached).exists()) {
      return (uri: Uri.file(cached), duration: track.duration);
    }
    if (track.source == MusicSource.local) {
      throw const MusicError('文件不存在，请重新导入', issue: PlaybackIssue.missing);
    }
    return _online(track);
  }

  Future<Playable> _online(Track track) async {
    _requireSource(track);
    if (server != null) return server!.resolve(track);
    if (meting != null) return meting!.resolve(track);
    final result = await _request(track.source, 'url', track.id);
    if (result is Map) {
      final uri = _https(result['url']);
      if (uri != null) {
        return (
          uri: uri,
          duration: trackDuration(result['durationMs']) ?? track.duration,
        );
      }
    }
    throw const MusicError(
      '没有可播放的 HTTPS 音频，请确认曲目授权',
      issue: PlaybackIssue.unavailable,
    );
  }

  /// Never attach server credentials to local files or another origin.
  Map<String, String> streamHeaders(Track track, Uri uri) {
    final session = server;
    if (session == null || uri.isScheme('file')) return const {};
    _requireSource(track);
    if (!safeServerUri(uri) || uri.origin != Uri.parse(address()).origin) {
      throw const MusicError('音频地址不属于当前音乐服务');
    }
    return session.streamHeaders(track);
  }

  Future<void> download(
    Track track,
    String destination, {
    void Function(int received, int? total)? onProgress,
    DownloadToken? token,
  }) async {
    bool cancelled() => _closed || (token?.cancelled ?? false);
    if (track.source == MusicSource.local) throw const MusicError('本地歌曲无需下载');
    if (cancelled()) throw const MusicError('下载已取消');
    final playable = await _online(track);
    if (cancelled()) throw const MusicError('下载已取消');
    final client = _client();
    _pending.add(client);
    token?.onCancel(client.close);
    Directory? staging;
    IOSink? sink;
    const limit = 512 * 1024 * 1024;
    try {
      staging = await File(destination).parent.createTemp('.download-');
      if (cancelled()) throw const MusicError('下载已取消');
      final temp = File('${staging.path}/audio');
      final request = http.Request('GET', playable.uri)
        ..headers.addAll(streamHeaders(track, playable.uri))
        ..followRedirects = false;
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 30));
      if (cancelled()) throw const MusicError('下载已取消');
      if (response.statusCode != 200) throw const MusicError('音频下载失败，请稍后重试');
      final mime =
          response.headers['content-type']
              ?.split(';')
              .first
              .trim()
              .toLowerCase() ??
          '';
      if (mime.startsWith('text/') ||
          mime.contains('json') ||
          mime.contains('xml')) {
        throw const MusicError('网关未返回音频文件');
      }
      final expected = response.contentLength;
      if (expected != null && expected > limit) {
        throw const MusicError('音频文件过大，未保存');
      }
      onProgress?.call(0, expected);
      sink = temp.openWrite();
      var size = 0;
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 30),
      )) {
        if (cancelled()) throw const MusicError('下载已取消');
        size += chunk.length;
        if (size > limit) throw const MusicError('音频文件过大，未保存');
        token?.checkBytes(size);
        sink.add(chunk);
        // Await storage pressure rather than accumulating the entire song in RAM.
        await sink.flush();
        onProgress?.call(size, expected);
      }
      await sink.close();
      sink = null;
      if (cancelled()) throw const MusicError('下载已取消');
      if (size == 0 || (expected != null && size != expected)) {
        throw const MusicError('音频下载不完整，请重试');
      }
      await temp.rename(destination);
    } on TimeoutException {
      if (cancelled()) throw const MusicError('下载已取消');
      throw const MusicError('下载超时，请重试');
    } on http.ClientException {
      if (cancelled()) throw const MusicError('下载已取消');
      throw const MusicError('下载连接失败，请检查网络');
    } on IOException {
      if (cancelled()) throw const MusicError('下载已取消');
      throw const MusicError('下载失败，请检查网络和存储空间');
    } finally {
      if (_pending.remove(client)) client.close();
      try {
        await sink?.close();
      } on IOException {
        /* Preserve the original failure. */
      }
      if (staging != null && await staging.exists()) {
        await staging.delete(recursive: true);
      }
    }
  }

  /// The player and desktop panels may ask for the same lyrics at once.
  /// Share in-flight work but do not retain a failed or stale result.
  Future<String?> sharedLyrics(Track track) {
    final key = (track.key, track.lyricId);
    return _lyricRequests[key] ??= lyrics(track).whenComplete(() {
      _lyricRequests.remove(key);
    });
  }

  Future<String?> lyrics(Track track) async {
    if (track.source == MusicSource.local) return null;
    _requireSource(track);
    if (server != null) return server!.lyrics(track);
    if (meting != null) return meting!.lyrics(track);
    final result = await _request(
      track.source,
      'lyrics',
      track.lyricId ?? track.id,
    );
    final raw = _resourceText(result, const ['lrc', 'lyrics', 'lyric']);
    if (raw != null &&
        RegExp(r'^(?:[A-Za-z][A-Za-z0-9+.-]*:)?//').hasMatch(raw.trimLeft())) {
      throw const MusicError('网关未返回歌词文本');
    }
    return raw;
  }

  Future<Uri?> picture(Track track) async {
    if (!canAccess(track) || server != null) return null;
    if (meting != null) return meting!.picture(track);
    final result = await _request(
      track.source,
      'pic',
      track.artworkId ?? track.id,
    );
    final raw = _resourceText(result, const ['url', 'pic']);
    if (raw == null) return null;
    final uri = _https(raw.trim());
    if (uri == null) throw const MusicError('封面地址需要有效的 HTTPS 链接');
    return uri;
  }

  Future<Uint8List?> artwork(Track track) {
    if (!canAccessArtwork(track)) return Future.value();
    final key = '${address()}|${track.key}|${track.artworkId}';
    final cached = _artwork.remove(key);
    if (cached != null) {
      _artwork[key] = cached;
      return cached;
    }
    if (_artwork.length >= 12) _artwork.remove(_artwork.keys.first);
    late final Future<Uint8List?> pending;
    final cache = artworkCache;
    final scope = historyScope;
    final request = cache == null || scope == null
        ? _loadArtwork(track)
        : cache.load(scope, track, () => _loadArtwork(track));
    pending = request
        .then((bytes) {
          if (bytes == null && identical(_artwork[key], pending)) {
            _artwork.remove(key);
          }
          return canAccessArtwork(track) ? bytes : null;
        })
        .catchError((Object error, StackTrace stack) {
          if (identical(_artwork[key], pending)) _artwork.remove(key);
          Error.throwWithStackTrace(error, stack);
        });
    _artwork[key] = pending;
    return pending;
  }

  Future<Uint8List?> _loadArtwork(Track track) async {
    if (_closed) return null;
    if (server != null) return server!.artwork(track);
    final uri = await picture(track);
    if (uri == null || _closed) return null;
    final client = _client();
    _pending.add(client);
    try {
      return await _fetch(
        client,
        uri,
        limit: 2 * 1024 * 1024,
      ).timeout(const Duration(seconds: 12));
    } on TimeoutException {
      throw const MusicError('封面加载超时');
    } on http.ClientException {
      throw const MusicError('封面暂不可用');
    } on IOException {
      throw const MusicError('封面暂不可用');
    } finally {
      if (_pending.remove(client)) client.close();
    }
  }

  Future<Object?> _request(
    MusicSource source,
    String type,
    String id, {
    bool aggregate = false,
  }) async {
    if (_closed) throw const MusicError('音乐服务已断开');
    final uri = gatewayUri(address());
    if (uri == null) throw const MusicError('请先在「我的」设置授权网关');
    final client = _client();
    _pending.add(client);
    try {
      final query = <String, String>{'type': type, 'id': id};
      if (!aggregate) query['server'] = source.name;
      final bytes = await _fetch(
        client,
        uri.replace(queryParameters: query),
      ).timeout(const Duration(seconds: 12));
      final result = await Isolate.run(
        () => _decode(bytes, aggregate ? null : source.name, type),
      );
      if (_closed || gatewayUri(address()) != uri) {
        throw const MusicError('网关已切换，请重新尝试');
      }
      return result;
    } on TimeoutException {
      throw const MusicError(
        '网关响应超时，请重试',
        retryable: true,
        issue: PlaybackIssue.timeout,
      );
    } on FormatException {
      throw const MusicError('网关返回的数据格式不正确');
    } on http.ClientException {
      throw const MusicError(
        '无法连接网关，请检查网络或地址',
        retryable: true,
        issue: PlaybackIssue.connection,
      );
    } on IOException {
      throw const MusicError('网络连接失败，请检查网关和证书');
    } finally {
      if (_pending.remove(client)) client.close();
    }
  }
}

Future<Uint8List> _fetch(
  http.Client client,
  Uri uri, {
  int limit = 1024 * 1024,
}) async {
  final request = http.Request('GET', uri)..followRedirects = false;
  final response = await client.send(request);
  if ([401, 403].contains(response.statusCode)) {
    throw const MusicError('网关未授权，请检查服务端配置', issue: PlaybackIssue.access);
  }
  if (response.statusCode != 200) {
    throw MusicError(
      switch (response.statusCode) {
        422 => '音源账号需要验证，请在官方平台完成验证',
        424 => '该曲目没有可直接播放的 HTTPS 地址',
        429 => '请求过于频繁，请稍后再试',
        502 => '音源响应异常，请稍后再试',
        503 => '音源暂不可用，请稍后再试',
        504 => '音源响应超时，请重试',
        _ => '网关请求失败（${response.statusCode}）',
      },
      issue: switch (response.statusCode) {
        422 => PlaybackIssue.access,
        424 => PlaybackIssue.unavailable,
        final code => PlaybackIssue.httpStatus(code),
      },
      retryable: const {500, 502, 503, 504}.contains(response.statusCode),
    );
  }
  final body = BytesBuilder(copy: false);
  await for (final chunk in response.stream) {
    if (body.length + chunk.length > limit) {
      throw const MusicError('响应过大，未加载');
    }
    body.add(chunk);
  }
  return body.takeBytes();
}

Object? _decode(Uint8List bytes, String? server, String type) {
  final data = jsonDecode(utf8.decode(bytes));
  if (data is Map && data['success'] == false) {
    throw const MusicError('网关请求失败，请稍后重试');
  }
  if (type == 'lyrics' || type == 'pic') {
    if (data is Map && data.containsKey('data')) return data['data'];
    return data;
  }
  return nativeRequest({'op': type, 'server': ?server, 'data': data});
}
