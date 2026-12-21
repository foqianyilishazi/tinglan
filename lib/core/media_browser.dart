import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'editable_library.dart';
import 'music_server.dart';
import 'server_lyrics.dart';
import 'service.dart';
import 'track.dart';

/// Jellyfin and Emby share the item format, not the authentication scheme.
/// Credentials are never included in resource URLs or library metadata.
final class MediaBrowserClient extends EditableLibrary {
  MediaBrowserClient({
    required ServiceKind kind,
    required Uri base,
    required String username,
    required String password,
    bool isolatedDevice = false,
    http.Client Function()? client,
  }) : _emby = kind == ServiceKind.emby,
       _sessionDevice = isolatedDevice ? _deviceId() : _device,
       _http = ServerHttp(base, client: client),
       _name = username.trim(),
       _password = password {
    if (!_emby && kind != ServiceKind.jellyfin) {
      throw const MusicError('请选择 Jellyfin 或 Emby');
    }
    if (_name.isEmpty) throw const MusicError('请填写音乐服务器用户名');
    final parts = base.pathSegments.toList();
    while (parts.isNotEmpty && parts.last.isEmpty) {
      parts.removeLast();
    }
    if (parts.lastOrNull?.toLowerCase() == 'web' ||
        parts.lastOrNull?.toLowerCase() == 'index.html') {
      throw const MusicError('请填写服务器根地址，而不是 Web 播放器地址');
    }
    if (_emby && parts.lastOrNull?.toLowerCase() != 'emby') {
      parts.add('emby');
    }
    _root = base.replace(pathSegments: parts);
  }

  final bool _emby;
  final ServerHttp _http;
  final String _name;
  String _password;
  late final Uri _root;
  String? _userId;
  // A comparison login must not replace the playing device's session.
  final String _sessionDevice;
  String? _serverId;
  ({String instance, String account})? get authenticatedIdentity {
    final instance = _serverId;
    final account = _userId;
    if (instance == null || account == null || _token == null || closed) {
      return null;
    }
    return (instance: instance, account: account);
  }

  String? _token;
  String? _scope;
  @override
  String get accountScope => _scope ?? (throw const MusicError('请先连接音乐服务器'));
  @override
  MusicSource get source => _emby ? MusicSource.emby : MusicSource.jellyfin;

  @override
  void close() {
    if (closed) return;
    super.close();
    _userId = null;
    _serverId = null;
    _http.close();
    _token = null;
    _scope = null;
    _password = '';
  }

  // Stable across repeated tests within this app run; no hardware identifier.
  static final String _device = _deviceId();
  static String _deviceId() {
    final random = Random.secure();
    return base64Url.encode(List.generate(18, (_) => random.nextInt(256)));
  }

  Uri _uri(String path, [Map<String, String>? query]) => _root.replace(
    pathSegments: [..._root.pathSegments, ...path.split('/')],
    queryParameters: query,
  );

  Map<String, String> get _headers {
    const info = 'Client="OpenM", Device="OpenM", Version="0.1.0"';
    final device = '$info, DeviceId="$_sessionDevice"';
    final token = _token;
    if (_emby) {
      return {'X-Emby-Authorization': 'Emby $device', 'X-Emby-Token': ?token};
    }
    final credential = token == null ? '' : ', Token="$token"';
    return {'Authorization': 'MediaBrowser $device$credential'};
  }

  @override
  Future<void> ping() async {
    if (_token != null) return;
    final login = http.Request('POST', _uri('Users/AuthenticateByName'))
      ..headers.addAll(_headers)
      ..headers['Accept'] = 'application/json'
      ..headers['Content-Type'] = 'application/json; charset=utf-8'
      ..bodyBytes = utf8.encode(
        jsonEncode({'Username': _name, 'Pw': _password}),
      );
    final result = _decode(await _http.send(login));
    final user = result['User'];
    final userId = user is Map ? _id(user['Id']) : null;
    final token = result['AccessToken'];
    if (userId == null ||
        token is! String ||
        !RegExp(r'^[a-zA-Z0-9._~+/=-]{1,4096}$').hasMatch(token)) {
      throw MusicError('${source.label} 未返回有效的用户会话');
    }
    _userId = userId;
    // Only trust IDs from this successful authentication, never public info.
    final server = result['ServerId'];
    final userServer = user is Map ? user['ServerId'] : null;
    final instance = server ?? userServer;
    if (instance is String &&
        (userServer == null || userServer == instance) &&
        _validIdentityId(instance) &&
        _validIdentityId(userId)) {
      _serverId = instance;
    }
    _scope = serverScope(_root, userId);
    _token = token;
    _password = '';
  }

  Map _decode(http.Response response) {
    try {
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (data is Map) return data;
    } on FormatException {
      // A reverse proxy or Web login page can reply with HTML and HTTP 200.
    }
    throw MusicError('未收到有效的 ${source.label} 数据，请检查服务地址');
  }

  Future<http.Response> _send(
    Uri uri, {
    String method = 'GET',
    String accept = 'application/json',
    Map? body,
    Set<int> ok = const {200},
  }) {
    if (closed) throw const MusicError('音乐服务已断开');
    if (_token == null) throw const MusicError('请先登录音乐服务');
    final request = http.Request(method, uri)
      ..headers.addAll(_headers)
      ..headers['Accept'] = accept;
    if (body != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    return _http.send(request, ok: ok);
  }

  Future<void> _change(
    String path, {
    Map<String, String>? query,
    Map? body,
    bool delete = false,
  }) async {
    final reply = await _send(
      _uri(path, query),
      method: delete ? 'DELETE' : 'POST',
      body: body,
      ok: const {200, 201, 204},
    );
    // Some proxies serve their login form with status 200.
    if (reply.bodyBytes.isNotEmpty) _decode(reply);
  }

  @override
  Future<List<Track>> randomSongs() async {
    final page = await _page(0, 30, random: true);
    return _songs(page.rows).take(30).toList();
  }

  @override
  Future<List<Track>> search(String keyword) async {
    final term = keyword.trim();
    if (term.isEmpty) return [];
    return (await songPage(query: term)).songs;
  }

  @override
  Future<({List<Track> songs, int nextOffset, bool hasMore})> songPage({
    int offset = 0,
    int limit = 100,
    String query = '',
  }) async {
    if (offset < 0 || limit <= 0) throw const MusicError('无效的曲库分页参数');
    final page = await _page(offset, limit, term: query.trim());
    return (
      songs: _songs(page.rows),
      nextOffset: offset + page.rows.length,
      hasMore: page.hasMore,
    );
  }

  Future<({List rows, bool hasMore, int? total})> _page(
    int offset,
    int limit, {
    String term = '',
    bool random = false,
    String type = 'Audio',
    String? playlistId,
    bool albumArtists = false,
    Map<String, String> filters = const {},
  }) async {
    final itemsPath = _emby ? 'Users/$_userId/Items' : 'Items';
    final path = albumArtists
        ? 'Artists/AlbumArtists'
        : playlistId == null
        ? itemsPath
        : 'Playlists/$playlistId/Items';
    final uri = _uri(path, {
      if (!_emby || playlistId != null || albumArtists) 'UserId': '$_userId',
      'Fields': switch (type) {
        'Playlist' when playlistId == null => 'ChildCount,CanDelete',
        'MusicAlbum' || 'MusicArtist' => 'ChildCount',
        _ => 'MediaSources',
      },
      'StartIndex': '$offset',
      'Limit': '$limit',
      if (playlistId == null) ...{
        'Recursive': 'true',
        if (!albumArtists) 'IncludeItemTypes': type,
        if (term.isNotEmpty)
          'SearchTerm': term
        else
          'SortBy': random ? 'Random' : 'SortName',
      },
      ...filters,
    });
    final response = await _send(
      uri,
      ok: albumArtists ? const {200, 404} : const {200},
    );
    if (response.statusCode == 404) {
      return _page(offset, limit, type: type, filters: filters);
    }
    final data = _decode(response);
    final items = data['Items'];
    if (items is! List) throw const MusicError('音乐服务未返回列表数据');
    final total = int.tryParse('${data['TotalRecordCount']}');
    if (data['StartIndex'] != null &&
        int.tryParse('${data['StartIndex']}') != offset) {
      throw const MusicError('音乐服务返回了错误的分页位置');
    }
    if (items.isEmpty && total != null && offset < total) {
      throw const MusicError('音乐服务未返回完整列表，请刷新后重试');
    }
    return (
      rows: items,
      total: total,
      hasMore:
          items.isNotEmpty &&
          (total != null && total > 0
              ? offset + items.length < total
              : items.length == limit),
    );
  }

  // Drain only explicitly opened collections, never the entire album tree.
  Stream<List> _pages(
    String type, {
    Map<String, String> filters = const {},
  }) async* {
    var offset = 0;
    final seen = <String>{};
    for (var i = 0; i < 1000; i++) {
      final page = await _page(
        offset,
        100,
        type: type,
        albumArtists: type == 'MusicArtist',
        filters: filters,
      );
      if (page.rows.isNotEmpty) {
        final before = seen.length;
        final rows = [
          for (final row in page.rows.whereType<Map>())
            if (_id(row['Id']) case final String id when seen.add(id)) row,
        ];
        if (seen.length == before) throw const MusicError('服务器重复返回同一页或缺少条目编号');
        yield rows;
      }
      if (!page.hasMore) return;
      offset += page.rows.length;
    }
    throw const MusicError('音乐服务分页过多，请检查服务');
  }

  @override
  Future<List<ServerArtist>> artists() async {
    final result = <ServerArtist>[];
    await for (final page in _pages('MusicArtist')) {
      for (final row in page.whereType<Map>()) {
        final name = _text(row['Name']);
        if (name == null ||
            (row['Type'] != null && row['Type'] != 'MusicArtist')) {
          continue;
        }
        final id = _id(row['Id'])!;
        result.add((
          id: id,
          name: name,
          coverArt: id,
          albumCount: _count(row['AlbumCount'] ?? row['ChildCount']),
        ));
      }
    }
    return result;
  }

  List<ServerAlbum> _albums(List rows) {
    final albums = <ServerAlbum>[];
    for (final row in rows.whereType<Map>()) {
      final id = _id(row['Id']);
      final name = _text(row['Name']);
      if (id == null ||
          name == null ||
          (row['Type'] != null && row['Type'] != 'MusicAlbum')) {
        continue;
      }
      albums.add((
        id: id,
        name: name,
        artist: _text(row['AlbumArtist']) ?? _artists(row),
        coverArt: id,
        songCount: _count(row['ChildCount']),
        year: positiveTrackNumber(row['ProductionYear']),
      ));
    }
    return albums;
  }

  @override
  Future<ServerAlbumPage> albumPage({
    int offset = 0,
    int limit = 100,
    bool newest = false,
  }) async {
    if (offset < 0 || limit < 1) throw const MusicError('无效的曲库分页参数');
    final page = await _page(
      offset,
      limit,
      type: 'MusicAlbum',
      filters: {
        if (newest) ...{'SortBy': 'DateCreated', 'SortOrder': 'Descending'},
      },
    );
    return (
      albums: _albums(page.rows),
      nextOffset: offset + page.rows.length,
      hasMore: page.hasMore,
    );
  }

  @override
  Future<List<ServerAlbum>> artistAlbums(String id) async {
    if (_id(id) == null) throw const MusicError('无效的艺术家编号');
    final albums = <ServerAlbum>[];
    for (final key in ['ArtistIds', 'AlbumArtistIds']) {
      await for (final page in _pages('MusicAlbum', filters: {key: id})) {
        albums.addAll(_albums(page));
      }
      if (albums.isNotEmpty) break;
    }
    return albums;
  }

  @override
  Future<List<Track>> albumSongs(String id) async {
    if (_id(id) == null) throw const MusicError('无效的专辑编号');
    final result = <Track>[];
    await for (final page in _pages(
      'Audio',
      filters: {
        'ParentId': id,
        'SortBy': 'ParentIndexNumber,IndexNumber',
        'SortOrder': 'Ascending',
      },
    )) {
      result.addAll(_songs(page));
    }
    return result;
  }

  @override
  Future<List<Track>> readStars() async {
    final result = <Track>[];
    await for (final page in _pages(
      'Audio',
      filters: const {'Filters': 'IsFavorite', 'IsFavorite': 'true'},
    )) {
      final songs = _songs(page, favorites: true);
      if (page.length != songs.length) {
        throw const MusicError('服务器返回的收藏歌曲格式不正确');
      }
      result.addAll(songs);
    }
    return result;
  }

  @override
  Future<void> writeStar(String id, bool value) => _change(
    _emby ? 'Users/$_userId/FavoriteItems/$id' : 'UserFavoriteItems/$id',
    query: _emby ? null : {'UserId': '$_userId'},
    delete: !value,
  );

  // Playlist tracks are ordered entries, not a set of library IDs.
  Stream<List> _playlistPages([String? id]) async* {
    var offset = 0;
    final starts = <String>{};
    for (var i = 0; i < 1000; i++) {
      final page = await _page(offset, 100, type: 'Playlist', playlistId: id);
      final first = page.rows.whereType<Map>().firstOrNull;
      final entry = _id(first?[id == null ? 'Id' : 'PlaylistItemId']);
      final key =
          entry ??
          ((page.total ?? 0) <= 0 && page.hasMore
              ? jsonEncode([
                  for (final row in page.rows.whereType<Map>()) row['Id'],
                ])
              : null);
      if (key != null && !starts.add(key)) {
        throw const MusicError('服务器重复返回同一页播放列表');
      }
      yield page.rows;
      if (!page.hasMore) return;
      offset += page.rows.length;
    }
    throw const MusicError('音乐服务播放列表分页过多');
  }

  @override
  Future<List<PlaylistAccess>> readPlaylists() async {
    final lists = <PlaylistAccess>[];
    final seen = <String>{};
    await for (final items in _playlistPages()) {
      for (final row in items.whereType<Map>()) {
        if (row['Type'] != null && row['Type'] != 'Playlist') continue;
        if (row['MediaType'] == 'Video' || row['MediaType'] == 'Photo') {
          continue;
        }
        final id = _id(row['Id']);
        final name = _text(row['Name']);
        if (id == null || name == null || !seen.add(id)) continue;
        final list = ServerPlaylist(
          id: id,
          name: name,
          owner: _text(row['OwnerName']),
          songCount: _count(row['ChildCount']),
        );
        lists.add((list: list, editable: _writable(row)));
      }
    }
    return lists;
  }

  bool _writable(Map row) {
    if (row['Type'] != 'Playlist' ||
        row['CanEdit'] == false ||
        row['CanDelete'] == false ||
        row['IsReadOnly'] == true ||
        row['MediaType'] == 'Video' ||
        row['MediaType'] == 'Photo') {
      return false;
    }
    final owner = row['OwnerUserId'] ?? row['OwnerId'];
    if (owner != null && _id(owner) != _userId) return false;
    return owner != null || row['CanEdit'] == true || row['CanDelete'] == true;
  }

  @override
  Future<void> createList(String name, String? songId) => _change(
    'Playlists',
    query: {
      'Name': name,
      'UserId': '$_userId',
      'MediaType': 'Audio',
      'Ids': ?songId,
    },
    body: _emby
        ? null
        : {
            'Name': name,
            'UserId': _userId,
            'MediaType': 'Audio',
            'Ids': [?songId],
            'IsPublic': false,
          },
  );

  @override
  Future<void> renameList(ServerPlaylist list, String name) async {
    if (!_emby) {
      // Jellyfin's partial playlist DTO leaves tracks and sharing untouched.
      return _change('Playlists/${list.id}', body: {'Name': name});
    }
    final dto = _decode(
      await _send(
        _uri('Users/$_userId/Items/${list.id}', {'Fields': 'CanDelete'}),
      ),
    );
    if (!canEdit(list) || _id(dto['Id']) != list.id || !_writable(dto)) {
      throw notWritableServerPlaylist;
    }
    await _change('Items/${list.id}', body: {...dto, 'Name': name});
  }

  @override
  Future<void> deleteList(ServerPlaylist list) =>
      _change('Items/${list.id}', delete: true);

  @override
  Future<void> appendSong(ServerPlaylist list, String songId) => _change(
    'Playlists/${list.id}/Items',
    query: {'Ids': songId, 'UserId': '$_userId'},
  );

  @override
  Future<List<Track>> readForRemoval(ServerPlaylist list) async {
    final page = await _page(0, 1, type: 'Playlist', filters: {'Ids': list.id});
    final row = page.rows.singleOrNull;
    if (row is! Map || _id(row['Id']) != list.id || !_writable(row)) {
      throw notWritableServerPlaylist;
    }
    final tracks = <Track>[];
    final entries = <String>{};
    await for (final items in _playlistPages(list.id)) {
      final songs = _songs(items, playlistStart: tracks.length);
      if (songs.length != items.length ||
          songs.any(
            (s) =>
                s.playlistEntryId == null || !entries.add(s.playlistEntryId!),
          )) {
        throw const MusicError('服务器未提供完整且唯一的歌单条目编号');
      }
      tracks.addAll(songs);
    }
    return tracks;
  }

  @override
  Future<void> removeEntry(ServerPlaylist list, Track entry) async {
    final id = _id(entry.playlistEntryId);
    if (id == null) throw const MusicError('服务器未提供可移除的歌单条目编号');
    await _change(
      'Playlists/${list.id}/Items',
      query: {'EntryIds': id},
      delete: true,
    );
  }

  @override
  Future<List<Track>> playlistSongs(String id) async {
    if (_id(id) == null) throw const MusicError('无效的播放列表编号');
    final songs = <Track>[];
    await for (final items in _playlistPages(id)) {
      songs.addAll(_songs(items, playlistStart: songs.length));
    }
    return songs;
  }

  List<Track> _songs(List items, {int? playlistStart, bool favorites = false}) {
    final seen = <String>{};
    final songs = <Track>[];
    for (final row in items.whereType<Map>()) {
      if (row['Type'] != null && row['Type'] != 'Audio') continue;
      final id = _id(row['Id']);
      final name = _text(row['Name']);
      if (id == null ||
          name == null ||
          (playlistStart == null && !seen.add(id))) {
        continue;
      }
      final tags = row['ImageTags'];
      final primary = tags is Map && tags['Primary'] != null;
      final data = row['UserData'];
      final sources = row['MediaSources'];
      final media = sources is List
          ? sources.whereType<Map>().firstOrNull
          : null;
      final format = _text(media?['Container'] ?? row['Container']);
      final rate = positiveTrackNumber(media?['Bitrate'] ?? row['Bitrate']);
      final duration = _milliseconds(row['RunTimeTicks']);
      songs.add(
        Track(
          id: '$_scope:$id',
          title: name,
          artist: _artists(row) ?? _text(row['AlbumArtist']) ?? '未知歌手',
          fileFormat:
              format != null && RegExp(r'^[a-zA-Z0-9]{1,12}$').hasMatch(format)
              ? format.toLowerCase()
              : null,
          bitrateKbps: rate != null && rate <= 100000000
              ? (rate / 1000).round()
              : null,
          starred: favorites || (data is Map && data['IsFavorite'] == true),
          playlistIndex: playlistStart == null
              ? null
              : playlistStart + songs.length,
          playlistEntryId: playlistStart == null
              ? null
              : _id(row['PlaylistItemId'] ?? row['EntryId']),
          album: _text(row['Album']) ?? '',
          trackNumber: positiveTrackNumber(row['IndexNumber']),
          discNumber: positiveTrackNumber(row['ParentIndexNumber']),
          duration: trackDuration(duration),
          source: source,
          artworkId: primary ? id : _id(row['AlbumId']) ?? id,
        ),
      );
    }
    return songs;
  }

  @override
  bool owns(Track track) =>
      _scope != null &&
      track.source == source &&
      track.id.startsWith('$_scope:') &&
      _id(track.id.substring(_scope!.length + 1)) != null;

  String _itemId(Track track) {
    if (!owns(track)) throw const MusicError('请先连接这首歌所属的音乐服务器');
    return track.id.substring(_scope!.length + 1);
  }

  @override
  Future<Playable> resolve(Track track) async => (
    uri: _uri('Audio/${_itemId(track)}/stream', {'Static': 'true'}),
    duration: track.duration,
  );

  @override
  Map<String, String> streamHeaders(Track track) {
    _itemId(track);
    return _headers;
  }

  @override
  Future<Uint8List?> artwork(Track track) async {
    if (_scope == null || !ownsArtwork(track)) return null;
    final id = track.artworkId == null ? _itemId(track) : _id(track.artworkId);
    if (id == null) return null;
    final response = await _send(
      _uri('Items/$id/Images/Primary', {'MaxWidth': '600'}),
      ok: const {200, 204, 404},
      accept: 'image/*',
    );
    if (response.statusCode != 200 || response.bodyBytes.isEmpty) return null;
    final type = response.headers['content-type']?.toLowerCase();
    if (type != null &&
        !type.startsWith('image/') &&
        !type.startsWith('application/octet-stream')) {
      return null;
    }
    return response.bodyBytes;
  }

  @override
  Future<String?> lyrics(Track track) async {
    if (!owns(track)) return null;
    if (_emby) return _embyLyrics(_itemId(track));
    final response = await _send(
      _uri('Audio/${_itemId(track)}/Lyrics'),
      ok: const {200, 204, 404},
    );
    if (response.statusCode != 200 || response.bodyBytes.isEmpty) return null;
    final data = _decode(response);
    final tracks = data['Tracks'];
    final main = tracks is List
        ? tracks
              .whereType<Map>()
              .where((row) => row['Type'] == 'Main')
              .firstOrNull
        : null;
    final lines = main?['Lines'] ?? main?['Lyrics'] ?? data['Lyrics'];
    if (lines is! List) return null;
    final result = <String>[];
    for (final line in lines.whereType<Map>()) {
      final text = _text(line['Text']);
      if (text == null) continue;
      final start = _milliseconds(line['Start']);
      if (start == null) {
        result.add(text);
      } else {
        final minutes = (start ~/ 60000).toString().padLeft(2, '0');
        final seconds = (start ~/ 1000 % 60).toString().padLeft(2, '0');
        final millis = (start % 1000).toString().padLeft(3, '0');
        result.add('[$minutes:$seconds.$millis]$text');
      }
    }
    return result.isEmpty ? null : result.join('\n');
  }

  Future<String?> _embyLyrics(String id) async {
    final response = await _send(
      _uri('Users/$_userId/Items/$id', {'Fields': 'MediaSources,MediaStreams'}),
      ok: const {200, 204, 404},
    );
    if (response.statusCode != 200 || response.bodyBytes.isEmpty) return null;
    final item = _decode(response);
    if (_id(item['Id']) != id) return null;
    final sources = item['MediaSources'];
    if (sources is! List) return null;
    for (final media in sources.whereType<Map>()) {
      final sourceId = _id(media['Id']);
      final streams = media['MediaStreams'] ?? item['MediaStreams'];
      if (sourceId == null || streams is! List) continue;
      for (final stream in streams.whereType<Map>()) {
        if (stream['Type'] != 'Subtitle') continue;
        final index = _count(stream['Index']);
        final format = switch (_text(stream['Codec'])?.toLowerCase()) {
          'lrc' => 'lrc',
          'srt' || 'subrip' => 'srt',
          'webvtt' || 'vtt' || 'ass' || 'ssa' || 'mov_text' => 'vtt',
          'txt' || 'text' => 'txt',
          _ => null,
        };
        if (index == null || format == null) continue;
        // Never follow Path/DeliveryUrl from the DTO with the session token.
        final data = await _send(
          _uri('Items/$id/$sourceId/Subtitles/$index/Stream.$format'),
          accept: '*/*',
          ok: const {200, 204, 404},
        );
        if (data.statusCode != 200) continue;
        final text = serverLyrics(data.bodyBytes);
        if (text != null) return text;
      }
    }
    return null;
  }
}

int? _count(Object? value) {
  final n = int.tryParse('$value');
  return n != null && n >= 0 ? n : null;
}

String? _artists(Map row) {
  final names = row['Artists'];
  return names is List
      ? _text(names.map(_text).whereType<String>().join(' / '))
      : null;
}

String? _text(Object? raw) =>
    raw is String && raw.trim().isNotEmpty ? raw.trim() : null;

bool _validIdentityId(String value) =>
    _id(value) != null &&
    !RegExp(
      r'^(0+|[0-]+|null|undefined|unknown)$',
      caseSensitive: false,
    ).hasMatch(value);

String? _id(Object? raw) {
  final value = raw is int ? raw.toString() : raw;
  return value is String && RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value)
      ? value
      : null;
}

int? _milliseconds(Object? ticks) =>
    ticks is int && ticks >= 0 ? ticks ~/ 10000 : null;
