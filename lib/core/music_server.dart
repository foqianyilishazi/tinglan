import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:http/http.dart' as http;

import 'track.dart';

/// An authenticated music library, kept only for the selected session.
abstract class MusicServer {
  MusicSource get source;

  /// Stable digest of the authenticated identity, available after ping().
  String get accountScope;
  bool get closed => false;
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

typedef ServerSongPage = ({List<Track> songs, int nextOffset, bool hasMore});
typedef ServerArtist = ({
  String id,
  String name,
  String? coverArt,
  int? albumCount,
});
typedef ServerAlbum = ({
  String id,
  String name,
  String? artist,
  String? coverArt,
  int? songCount,
  int? year,
});
typedef ServerAlbumPage = ({
  List<ServerAlbum> albums,
  int nextOffset,
  bool hasMore,
});

/// Catalog-backed servers share paging and read-only playlists. Directory
/// servers use their own listing API instead of pretending to have an index.
abstract class LibraryServer extends MusicServer {
  bool get playlistsAvailable => true;
  Future<ServerSongPage> songPage({
    int offset = 0,
    int limit = 100,
    String query = '',
  });
  Future<List<ServerPlaylist>> playlists();
  Future<List<Track>> playlistSongs(String id);
}

/// Optional artist/album/newest-album browsing supported by catalog servers.
abstract interface class CatalogServer implements LibraryServer {
  bool get catalogAvailable;
  ServerCatalog get catalog;
  Future<List<ServerArtist>> artists();
  Future<ServerAlbumPage> albumPage({
    int offset = 0,
    int limit = 100,
    bool newest = false,
  });
  Future<List<ServerAlbum>> artistAlbums(String id);
  Future<List<Track>> albumSongs(String id);
}

/// Optional server-side favorites/stars synced with the remote account.
abstract interface class StarredServer implements MusicServer {
  bool get starsAvailable;

  /// When favorites change ratings, explain the side effect before writing.
  String? get ratingNotice;
  ValueListenable<int> get starsRevision;
  bool isStarred(Track song);
  Future<List<Track>> starredSongs();
  Future<void> setStarred(Track song, bool value);
}

/// Optional remote playlist mutations scoped to editable playlists owned by
/// the authenticated account.
abstract interface class WritablePlaylistServer implements LibraryServer {
  /// Editing existing lists and creating new ones are independent privileges.
  bool get canEditPlaylists;
  bool get canCreatePlaylist;
  bool get requiresPlaylistSong;
  ValueListenable<int> get playlistsRevision;
  bool canEdit(ServerPlaylist list);
  Future<void> createPlaylist(String name, {Track? song});
  Future<void> renamePlaylist(ServerPlaylist list, String name);
  Future<void> deletePlaylist(ServerPlaylist list);
  Future<void> addToPlaylist(ServerPlaylist list, Track song);
  Future<void> removeFromPlaylist(
    ServerPlaylist list,
    List<Track> original,
    int index,
  );
}

extension PlaylistActions on WritablePlaylistServer {
  bool get canAddToPlaylists =>
      !closed && playlistsAvailable && (canCreatePlaylist || canEditPlaylists);
}

/// Artist and album IDs can be indistinguishable from song IDs. The separate
/// namespace keeps these transient artwork requests out of playback and writes.
final class CatalogCover extends Track {
  CatalogCover(CatalogServer server, String id, String name, String? artwork)
    : super(
        id: 'cover:${server.accountScope}:$id',
        source: server.source,
        title: name,
        artist: name,
        artworkId: artwork,
      );
}

extension ServerArtwork on MusicServer {
  bool ownsArtwork(Track track) => track is CatalogCover
      ? this is CatalogServer &&
            !closed &&
            track.source == source &&
            track.artworkId != null &&
            track.id.startsWith('cover:$accountScope:')
      : owns(track);
}

/// Directory-backed servers (e.g. WebDAV) that can produce bounded, cancellable
/// track batches for optional local metadata indexing without `songPage`.
abstract interface class IndexableServer implements MusicServer {
  Future<void> scanIndex({
    required bool Function() cancelled,
    required void Function(List<Track> songs) onBatch,
  });
}

/// A session owns the artist index and only the album pages already visited.
/// Song lists are intentionally fetched on demand, not once per album.
class ServerCatalog {
  ServerCatalog(this._client);
  final CatalogServer _client;
  List<ServerArtist>? _artists;
  final _byName = _ServerAlbumPages();
  final _newest = _ServerAlbumPages();
  Future<void>? _artistRequest;

  List<ServerArtist> get artists => _artists ?? const [];
  List<ServerAlbum> get albums => _byName.albums;
  bool get hasMore => _byName.hasMore;
  List<ServerAlbum> get newestAlbums => _newest.albums;
  bool get hasMoreNewest => _newest.hasMore;

  Future<void> loadArtists({bool refresh = false}) {
    if (_client.closed) throw const MusicError('音乐服务已断开');
    if (!refresh && _artists != null && _artistRequest == null) {
      return Future.value();
    }
    return _artistRequest ??= _client
        .artists()
        .then<void>((value) {
          _artists = value;
        })
        .whenComplete(() => _artistRequest = null);
  }

  Future<void> loadAlbums({
    bool refresh = false,
    bool next = false,
    bool newest = false,
  }) {
    if (_client.closed) throw const MusicError('音乐服务已断开');
    final pages = newest ? _newest : _byName;
    if (!refresh &&
        pages.request == null &&
        (!pages.hasMore || (!next && pages.offset != 0))) {
      return Future.value();
    }
    return pages.request ??= _client
        .albumPage(offset: refresh ? 0 : pages.offset, newest: newest)
        .then((page) {
          if (refresh) {
            pages.ids.clear();
            pages.albums.clear();
          }
          final before = pages.albums.length;
          pages.albums.addAll(page.albums.where((a) => pages.ids.add(a.id)));
          if (page.hasMore && pages.albums.length == before) {
            throw const MusicError('服务器重复返回同一页，请刷新专辑');
          }
          pages.offset = page.nextOffset;
          pages.hasMore = page.hasMore;
        })
        .whenComplete(() => pages.request = null);
  }
}

class _ServerAlbumPages {
  final albums = <ServerAlbum>[];
  final ids = <String>{};
  int offset = 0;
  bool hasMore = true;
  Future<void>? request;
}

const notWritableServerPlaylist = MusicError('只能编辑当前账号拥有的可写播放列表');

final _serverControlChars = RegExp(r'[\x00-\x1f\x7f-\x9f]');

String validateServerPlaylistName(String value) {
  final name = value.trim();
  if (name.isEmpty ||
      name.runes.length > 128 ||
      _serverControlChars.hasMatch(name)) {
    throw const MusicError('请输入 1 到 128 个字符的播放列表名称');
  }
  return name;
}

bool isSafeServerText(String value) => !_serverControlChars.hasMatch(value);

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
      throw const MusicError(
        '连接音乐服务超时，请重试',
        retryable: true,
        issue: PlaybackIssue.timeout,
      );
    } on SocketException {
      throw const MusicError(
        '无法连接音乐服务，请检查网络和地址',
        retryable: true,
        issue: PlaybackIssue.connection,
      );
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
      throw MusicError(
        switch (status) {
          401 => '身份验证失败，请检查访问凭据',
          403 => '当前账号没有访问权限',
          404 => '找不到音乐服务，请检查地址和路径',
          429 => '请求过于频繁，请稍后重试',
          >= 300 && < 400 => '服务要求跳转，请直接填写最终的 HTTPS 地址',
          _ => '音乐服务请求失败（HTTP $status）',
        },
        issue: PlaybackIssue.httpStatus(status),
        retryable: const {500, 502, 503, 504}.contains(status),
      );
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
