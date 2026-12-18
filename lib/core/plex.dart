import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'music_server.dart';
import 'track.dart';

/// Direct Plex Media Server access. No plex.tv password or cloud discovery.
class PlexClient extends LibraryServer {
  PlexClient({
    required Uri base,
    required String token,
    http.Client Function()? client,
  }) : _http = ServerHttp(base, client: client),
       _root = base.replace(
         path: "${base.path.replaceFirst(RegExp(r'/+$'), '')}/",
       ),
       _token = token.trim() {
    if (_token.isEmpty || _token.contains(RegExp(r'[^!-~]'))) {
      throw const MusicError('请填写有效的 X-Plex-Token，不是 Plex 账户密码');
    }
  }
  final ServerHttp _http;
  final Uri _root;
  final String _token;
  final _libraries = <String>{};
  final _librarySizes = <String, int>{};
  var _searchSizes = <String, int>{};
  String? _searchTerm;
  @override
  void close() => _http.close();

  late final _scope = serverScope(_root, _token);
  @override
  String get accountScope => _scope;
  static final _number = RegExp(r'^[0-9]{1,20}$');
  static const _invalid = MusicError('未收到有效的 Plex 曲库数据，请填写媒体服务器地址');

  late final Map<String, String> _headers = Map.unmodifiable({
    'X-Plex-Token': _token,
    'X-Plex-Product': 'OpenM',
    'X-Plex-Version': '0.1.0',
    'X-Plex-Client-Identifier': _identifier(),
  });

  static String _identifier() {
    final random = Random.secure();
    return base64UrlEncode(List.generate(18, (_) => random.nextInt(256)));
  }

  Future<Map> _get(String path, [Map<String, String>? query]) async {
    final uri = _root.resolve(path).replace(queryParameters: query);
    final request = http.Request('GET', uri)
      ..headers.addAll(_headers)
      ..headers['Accept'] = 'application/json';
    for (final key in const [
      'X-Plex-Container-Start',
      'X-Plex-Container-Size',
    ]) {
      final value = query?[key];
      if (value != null) request.headers[key] = value;
    }
    final response = await _http.send(request);
    try {
      final doc = jsonDecode(utf8.decode(response.bodyBytes));
      if (doc is Map && doc['MediaContainer'] is Map) {
        return doc['MediaContainer'] as Map;
      }
    } on FormatException {
      throw _invalid;
    }
    throw _invalid;
  }

  @override
  Future<void> ping() async {
    final container = await _get('library/sections');
    final items = container['Directory'];
    _libraries.clear();
    _librarySizes.clear();
    _searchSizes.clear();
    if (items is List) {
      for (final item in items.whereType<Map>()) {
        final id = item['key'].toString();
        if (item['type'] == 'artist' && _number.hasMatch(id)) {
          _libraries.add(id);
        }
      }
    }
    if (_libraries.isEmpty) throw const MusicError('此 Plex 账户没有可访问的音乐库');
  }

  @override
  Future<List<Track>> randomSongs() async {
    if (_libraries.isEmpty) await ping();
    final sections = _libraries.toList()..shuffle();
    final found = <String, Track>{};
    for (final section in sections) {
      final page = await _page('library/sections/$section/all', 0, 30, {
        'type': '10',
        'sort': 'random',
      });
      for (final track in _tracks(page.rows)) {
        found[track.id] = track;
        if (found.length >= 30) return found.values.toList();
      }
    }
    return found.values.toList();
  }

  @override
  Future<List<Track>> search(String keyword) async {
    final query = keyword.trim();
    return query.isEmpty ? [] : (await songPage(query: query)).songs;
  }

  Future<({List rows, int? total, bool hasMore})> _page(
    String path,
    int offset,
    int limit,
    Map<String, String> params,
  ) async {
    final data = await _get(path, {
      ...params,
      'X-Plex-Container-Start': '$offset',
      'X-Plex-Container-Size': '$limit',
    });
    final rows = data['Metadata'] ?? (data['size'] == 0 ? const [] : null);
    if (rows is! List) throw _invalid;
    final start = int.tryParse('${data['offset']}');
    if (rows.isNotEmpty && start != null && start != offset) {
      throw const MusicError('Plex 返回的分页位置不正确，请刷新后重试');
    }
    // size is the page length, not the number of rows in the section.
    final total = int.tryParse('${data['totalSize']}');
    if (rows.isEmpty && total != null && offset < total) {
      throw const MusicError('Plex 未返回完整列表，请刷新后重试');
    }
    return (
      rows: rows,
      total: total,
      hasMore:
          rows.isNotEmpty &&
          (total == null ? rows.length == limit : offset + rows.length < total),
    );
  }

  @override
  Future<({List<Track> songs, int nextOffset, bool hasMore})> songPage({
    int offset = 0,
    int limit = 100,
    String query = '',
  }) async {
    if (offset < 0 || limit <= 0) throw const MusicError('无效的曲库分页参数');
    if (_libraries.isEmpty) await ping();
    // Translate a single UI offset into per-section offsets. Keep only counts
    // for the library and the active search; refreshing starts a new snapshot.
    final term = query.trim();
    if (term.isNotEmpty && _searchTerm != term) {
      _searchTerm = term;
      _searchSizes = {};
    }
    final sizes = term.isEmpty ? _librarySizes : _searchSizes;
    if (offset == 0) sizes.clear();
    var skip = offset;
    var read = 0;
    var hasMore = false;
    final found = <String, Track>{};
    for (final section in _libraries) {
      final size = sizes[section];
      if (size != null && skip >= size) {
        skip -= size;
        continue;
      }
      final page = await _page(
        'library/sections/$section/all',
        skip,
        limit - read,
        {
          'type': '10',
          'sort': 'titleSort:asc',
          if (term.isNotEmpty) 'title': term,
        },
      );
      final total = page.total;
      if (total != null) {
        sizes[section] = total;
        if (skip >= total) {
          skip -= total;
          continue;
        }
      } else if (!page.hasMore) {
        sizes[section] = skip + page.rows.length;
      }
      for (final track in _tracks(page.rows)) {
        found[track.id] = track;
      }
      read += page.rows.length;
      if (page.hasMore || read >= limit) {
        hasMore = page.hasMore || section != _libraries.last;
        break;
      }
      skip = 0;
    }
    return (
      songs: found.values.toList(),
      nextOffset: offset + read,
      hasMore: hasMore,
    );
  }

  Stream<List> _playlistPages([String? id]) async* {
    var offset = 0;
    final starts = <String>{};
    while (true) {
      final page = await _page(
        id == null ? 'playlists' : 'playlists/$id/items',
        offset,
        100,
        {if (id == null) 'playlistType': 'audio'},
      );
      final first = page.rows.whereType<Map>().firstOrNull;
      final entry = first?[id == null ? 'ratingKey' : 'playlistItemID'];
      final key =
          entry?.toString() ??
          (page.total == null && page.hasMore
              ? jsonEncode([
                  for (final row in page.rows.whereType<Map>())
                    row['ratingKey'],
                ])
              : null);
      if (key != null && !starts.add(key)) {
        throw const MusicError('Plex 重复返回同一页播放列表');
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
      for (final item in items.whereType<Map>()) {
        if (item['playlistType'] != 'audio') continue;
        final id = item['ratingKey'].toString();
        final name = _text(item['title']);
        if (!_number.hasMatch(id) || name == null || !seen.add(id)) continue;
        final count = int.tryParse('${item['leafCount']}');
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
    if (!_number.hasMatch(id)) throw const MusicError('无效的播放列表编号');
    final songs = <Track>[];
    await for (final items in _playlistPages(id)) {
      songs.addAll(_tracks(items));
    }
    return songs;
  }

  Iterable<Track> _tracks(List items) sync* {
    for (final item in items.whereType<Map>()) {
      final id = item['ratingKey'].toString();
      final title = _text(item['title']);
      if (item['type'] != 'track' || !_number.hasMatch(id) || title == null) {
        continue;
      }
      final albumId = item['parentRatingKey'].toString();
      yield Track(
        id: '$_scope:$id',
        title: title,
        source: MusicSource.plex,
        artist:
            _text(item['originalTitle']) ??
            _text(item['grandparentTitle']) ??
            '未知歌手',
        album: _text(item['parentTitle']) ?? '',
        trackNumber: positiveTrackNumber(item['index']),
        discNumber: positiveTrackNumber(item['parentIndex']),
        duration: trackDuration(item['duration']),
        artworkId: _number.hasMatch(albumId) ? albumId : id,
      );
    }
  }

  String? _text(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;

  @override
  bool owns(Track track) =>
      !_http.closed &&
      track.source == MusicSource.plex &&
      track.id.startsWith('$_scope:') &&
      _number.hasMatch(track.id.substring(_scope.length + 1));

  @override
  Map<String, String> streamHeaders(Track track) =>
      owns(track) ? _headers : const {};

  @override
  Future<Playable> resolve(Track track) async {
    if (!owns(track)) throw const MusicError('请先连接对应的 Plex 媒体库');
    final id = track.id.substring(_scope.length + 1);
    final data = await _get('library/metadata/$id');
    final rows = data['Metadata'];
    if (rows is! List) throw _invalid;
    for (final row in rows.whereType<Map>()) {
      if (row['ratingKey'].toString() != id || row['type'] != 'track') continue;
      final media = row['Media'];
      if (media is! List) continue;
      for (final variant in media.whereType<Map>()) {
        final parts = variant['Part'];
        if (parts is! List) continue;
        for (final part in parts.whereType<Map>()) {
          // Only the PMS part route. Never follow a supplied origin, query,
          // filesystem path or a path capable of escaping the configured root.
          final key = _text(part['key']);
          if (key == null ||
              !RegExp(
                r'^/library/parts/[0-9]+/[0-9]+/[a-zA-Z0-9_.-]+$',
              ).hasMatch(key) ||
              key.endsWith('/..') ||
              key.endsWith('/.')) {
            continue;
          }
          return (
            uri: _root.resolve(key.substring(1)),
            duration: trackDuration(row['duration']) ?? track.duration,
          );
        }
      }
    }
    throw const MusicError('Plex 未提供可直接播放的音频文件');
  }

  @override
  Future<Uint8List?> artwork(Track track) async {
    if (!owns(track)) return null;
    final id = track.artworkId ?? track.id.substring(_scope.length + 1);
    if (!_number.hasMatch(id)) return null;
    final req = http.Request('GET', _root.resolve('library/metadata/$id/thumb'))
      ..headers.addAll(_headers);
    final response = await _http.send(req, ok: const {200, 404});
    if (response.statusCode != 200 ||
        !(response.headers['content-type'] ?? '').startsWith('image/')) {
      return null;
    }
    return response.bodyBytes;
  }
}
