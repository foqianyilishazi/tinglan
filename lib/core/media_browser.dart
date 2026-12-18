import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'music_server.dart';
import 'service.dart';
import 'track.dart';

/// Jellyfin and Emby share the item format, not the authentication scheme.
/// Credentials are never included in resource URLs or library metadata.
final class MediaBrowserClient extends LibraryServer {
  MediaBrowserClient({
    required ServiceKind kind,
    required Uri base,
    required String username,
    required String password,
    http.Client Function()? client,
  }) : _emby = kind == ServiceKind.emby,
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
  String? _token;
  String? _scope;
  @override
  String get accountScope => _scope ?? (throw const MusicError('请先连接音乐服务器'));
  MusicSource get _source => _emby ? MusicSource.emby : MusicSource.jellyfin;

  @override
  void close() {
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
    final device = '$info, DeviceId="$_device"';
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
      throw MusicError('${_source.label} 未返回有效的用户会话');
    }
    _userId = userId;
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
    throw MusicError('未收到有效的 ${_source.label} 数据，请检查服务地址');
  }

  Future<http.Response> _get(
    Uri uri, {
    bool optional = false,
    bool image = false,
  }) {
    if (_token == null) throw const MusicError('请先登录音乐服务');
    final request = http.Request('GET', uri)
      ..headers.addAll(_headers)
      ..headers['Accept'] = image ? 'image/*' : 'application/json';
    return _http.send(
      request,
      ok: optional ? const {200, 204, 404} : const {200},
    );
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
  }) async {
    final itemsPath = _emby ? 'Users/$_userId/Items' : 'Items';
    final path = playlistId == null ? itemsPath : 'Playlists/$playlistId/Items';
    final uri = _uri(path, {
      if (!_emby || playlistId != null) 'UserId': '$_userId',
      'StartIndex': '$offset',
      'Limit': '$limit',
      if (playlistId == null) ...{
        'Recursive': 'true',
        'IncludeItemTypes': type,
        if (type == 'Playlist') 'Fields': 'ChildCount',
        if (term.isNotEmpty)
          'SearchTerm': term
        else
          'SortBy': random ? 'Random' : 'SortName',
      },
    });
    final data = _decode(await _get(uri));
    final items = data['Items'];
    if (items is! List) throw const MusicError('音乐服务未返回列表数据');
    final total = int.tryParse('${data['TotalRecordCount']}');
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

  // Playlist tracks are ordered entries, not a set of library IDs.
  Stream<List> _playlistPages([String? id]) async* {
    var offset = 0;
    final starts = <String>{};
    while (true) {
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
      if (!page.hasMore) break;
      offset += page.rows.length;
    }
  }

  @override
  Future<List<ServerPlaylist>> playlists() async {
    final lists = <ServerPlaylist>[];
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
        final count = int.tryParse('${row['ChildCount']}');
        lists.add(
          ServerPlaylist(
            id: id,
            name: name,
            songCount: count != null && count >= 0 ? count : null,
          ),
        );
      }
    }
    return lists;
  }

  @override
  Future<List<Track>> playlistSongs(String id) async {
    if (_id(id) == null) throw const MusicError('无效的播放列表编号');
    final songs = <Track>[];
    await for (final items in _playlistPages(id)) {
      songs.addAll(_songs(items, keepRepeats: true));
    }
    return songs;
  }

  List<Track> _songs(List items, {bool keepRepeats = false}) {
    final seen = <String>{};
    final songs = <Track>[];
    for (final row in items.whereType<Map>()) {
      if (row['Type'] != null && row['Type'] != 'Audio') continue;
      final id = _id(row['Id']);
      final name = _text(row['Name']);
      if (id == null || name == null || (!keepRepeats && !seen.add(id))) {
        continue;
      }
      final tags = row['ImageTags'];
      final primary = tags is Map && tags['Primary'] != null;
      final artists = row['Artists'];
      final names = artists is List
          ? artists.map(_text).whereType<String>().join(' / ')
          : '';
      final duration = _milliseconds(row['RunTimeTicks']);
      songs.add(
        Track(
          id: '$_scope:$id',
          title: name,
          artist: names.isNotEmpty
              ? names
              : _text(row['AlbumArtist']) ?? '未知歌手',
          album: _text(row['Album']) ?? '',
          trackNumber: positiveTrackNumber(row['IndexNumber']),
          discNumber: positiveTrackNumber(row['ParentIndexNumber']),
          duration: trackDuration(duration),
          source: _source,
          artworkId: primary ? id : _id(row['AlbumId']) ?? id,
        ),
      );
    }
    return songs;
  }

  @override
  bool owns(Track track) =>
      _scope != null &&
      track.source == _source &&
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
    if (!owns(track)) return null;
    final id = _id(track.artworkId) ?? _itemId(track);
    final response = await _get(
      _uri('Items/$id/Images/Primary', {'MaxWidth': '600'}),
      optional: true,
      image: true,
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
    if (_emby || !owns(track)) return null;
    final response = await _get(
      _uri('Audio/${_itemId(track)}/Lyrics'),
      optional: true,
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
}

String? _text(Object? raw) =>
    raw is String && raw.trim().isNotEmpty ? raw.trim() : null;

String? _id(Object? raw) {
  final value = raw is int ? raw.toString() : raw;
  return value is String && RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value)
      ? value
      : null;
}

int? _milliseconds(Object? ticks) =>
    ticks is int && ticks >= 0 ? ticks ~/ 10000 : null;
