import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'editable_library.dart';
import 'music_server.dart';
import 'server_lyrics.dart';
import 'track.dart';

typedef _Page = ({List rows, int? total, bool hasMore});

/// Direct Plex Media Server access. No plex.tv password or cloud discovery.
class PlexClient extends EditableLibrary {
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
  final _albumSizes = <String, int>{};
  var _newestOffsets = <String, int>{};
  var _searchSizes = <String, int>{};
  String? _searchTerm;
  Object? _machineIdentifier;

  @override
  MusicSource get source => MusicSource.plex;

  @override
  void close() {
    super.close();
    _http.close();
  }

  late final _scope = serverScope(_root, _token);
  @override
  String get accountScope => _scope;
  static final _number = RegExp(r'^[0-9]{1,20}$');
  static final _machine = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
  static const _plugin = 'com.plexapp.plugins.library';
  static const _invalid = MusicError('未收到有效的 Plex 曲库数据，请填写媒体服务器地址');
  static const _incomplete = MusicError('Plex 未返回完整列表，请刷新后重试');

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

  http.Request _request(
    String method,
    String path, [
    Map<String, String>? query,
  ]) {
    // The leading './' also keeps Plex's :/rate route relative to a proxy root.
    final uri = _root.resolve('./$path').replace(queryParameters: query);
    return http.Request(method, uri)
      ..headers.addAll(_headers)
      ..headers['Accept'] = 'application/json';
  }

  Future<Map> _get(String path, [Map<String, String>? query]) async {
    final request = _request('GET', path, query);
    for (final key in const [
      'X-Plex-Container-Start',
      'X-Plex-Container-Size',
    ]) {
      final value = query?[key];
      if (value != null) request.headers[key] = value;
    }
    return _container((await _http.send(request)).bodyBytes);
  }

  Map _container(Uint8List bytes) {
    try {
      final doc = jsonDecode(utf8.decode(bytes));
      final result = doc is Map ? doc['MediaContainer'] : null;
      if (result is Map && result['error'] == null && result['Error'] == null) {
        return result;
      }
    } on FormatException {
      throw _invalid;
    }
    throw _invalid;
  }

  Future<void> _change(
    String method,
    String path, [
    Map<String, String>? query,
  ]) async {
    const uncertain = MusicError('无法确认 Plex 是否已保存修改，请先刷新确认');
    try {
      final response = await _http.send(
        _request(method, path, query),
        ok: const {200, 201, 204},
      );
      // Writes can return an empty response or a MediaContainer. A login page
      // with HTTP 200 must not advance the session's revision.
      if (response.bodyBytes.isNotEmpty) _container(response.bodyBytes);
    } on MusicError catch (error) {
      if (error.retryable || error == _invalid) throw uncertain;
      rethrow;
    }
  }

  @override
  Future<void> ping() async {
    final container = await _get('library/sections');
    _machineIdentifier = container['machineIdentifier'];
    _libraries.clear();
    _librarySizes.clear();
    _albumSizes.clear();
    _newestOffsets.clear();
    _searchSizes.clear();
    for (final item in _maps(container['Directory'])) {
      final id = item['key'].toString();
      if (item['type'] == 'artist' && _number.hasMatch(id)) {
        _libraries.add(id);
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

  Future<_Page> _page(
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
    // size is the page length, not the number of rows in the section.
    final size = _count(data['size']);
    final rows = data['Metadata'] ?? (size == 0 ? const [] : null);
    if (rows is! List ||
        rows.length > limit ||
        (data['size'] != null && size != rows.length)) {
      throw _invalid;
    }
    if (data['offset'] != null && _count(data['offset']) != offset) {
      throw const MusicError('Plex 返回的分页位置不正确，请刷新后重试');
    }
    final total = _count(data['totalSize']);
    if (data['totalSize'] != null && total == null) throw _invalid;
    if (total != null &&
        (rows.isEmpty ? offset < total : offset + rows.length > total)) {
      throw _incomplete;
    }
    return (
      rows: rows,
      total: total,
      hasMore:
          rows.isNotEmpty &&
          (total == null ? rows.length == limit : offset + rows.length < total),
    );
  }

  // Translate a single UI offset into per-section offsets. Counts belong to
  // one query only. Skips include malformed and duplicate rows, as on PMS.
  Future<({List rows, int nextOffset, bool hasMore})> _sectionPage(
    int offset,
    int limit,
    Map<String, String> params,
    Map<String, int> sizes,
  ) async {
    if (offset < 0 || limit <= 0) throw const MusicError('无效的曲库分页参数');
    if (_libraries.isEmpty) await ping();
    if (offset == 0) sizes.clear();
    var skip = offset;
    var hasMore = false;
    final rows = [];
    for (final section in _libraries) {
      final size = sizes[section];
      if (size != null && skip >= size) {
        skip -= size;
        continue;
      }
      final page = await _page(
        'library/sections/$section/all',
        skip,
        limit - rows.length,
        params,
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
      rows.addAll(page.rows);
      if (page.hasMore || rows.length >= limit) {
        hasMore = page.hasMore || section != _libraries.last;
        break;
      }
      skip = 0;
    }
    return (rows: rows, nextOffset: offset + rows.length, hasMore: hasMore);
  }

  @override
  Future<ServerSongPage> songPage({
    int offset = 0,
    int limit = 100,
    String query = '',
  }) async {
    final term = query.trim();
    if (term.isNotEmpty && _searchTerm != term) {
      _searchTerm = term;
      _searchSizes = {};
    }
    final page = await _sectionPage(offset, limit, {
      'type': '10',
      'sort': 'titleSort:asc',
      if (term.isNotEmpty) 'title': term,
    }, term.isEmpty ? _librarySizes : _searchSizes);
    final found = {for (final track in _tracks(page.rows)) track.id: track};
    return (
      songs: found.values.toList(),
      nextOffset: page.nextOffset,
      hasMore: page.hasMore,
    );
  }

  Stream<_Page> _pages(
    String path, {
    Map<String, String> params = const {},
    bool occurrences = false,
  }) async* {
    var offset = 0;
    int? total;
    final starts = <String>{};
    for (var i = 0; i < 10000; i++) {
      final page = await _page(path, offset, 100, params);
      total ??= page.total;
      if (page.total != null && page.total != total) throw _incomplete;
      final field = occurrences ? 'playlistItemID' : 'ratingKey';
      final first = page.rows.whereType<Map>().firstOrNull;
      final key =
          first?[field]?.toString() ??
          (page.hasMore && total == null
              ? jsonEncode([
                  for (final row in page.rows.whereType<Map>())
                    row['ratingKey'],
                ])
              : null);
      if (key != null && !starts.add(key)) {
        throw const MusicError('Plex 重复返回同一页，请刷新后重试');
      }
      yield page;
      offset += page.rows.length;
      if (!page.hasMore) {
        if (total != null && total != offset) throw _incomplete;
        return;
      }
    }
    throw const MusicError('Plex 列表分页过多');
  }

  Stream<List> _allSections(Map<String, String> params) async* {
    if (_libraries.isEmpty) await ping();
    for (final section in _libraries) {
      await for (final page in _pages(
        'library/sections/$section/all',
        params: params,
      )) {
        yield page.rows;
      }
    }
  }

  @override
  Future<List<ServerArtist>> artists() async {
    final result = <String, ServerArtist>{};
    await for (final rows in _allSections(const {
      'type': '8',
      'sort': 'titleSort:asc',
    })) {
      for (final row in rows.whereType<Map>()) {
        final id = row['ratingKey'].toString();
        final name = _text(row['title']);
        if (row['type'] != 'artist' || !_number.hasMatch(id) || name == null) {
          continue;
        }
        result[id] = (
          id: id,
          name: name,
          coverArt: id,
          albumCount: _count(row['childCount']),
        );
      }
    }
    return result.values.toList();
  }

  Iterable<ServerAlbum> _albums(List rows) sync* {
    for (final row in rows.whereType<Map>()) {
      final id = row['ratingKey'].toString();
      final name = _text(row['title']);
      if (row['type'] != 'album' || !_number.hasMatch(id) || name == null) {
        continue;
      }
      yield (
        id: id,
        name: name,
        artist: _text(row['parentTitle']),
        coverArt: id,
        songCount: _count(row['leafCount'] ?? row['childCount']),
        year: positiveTrackNumber(row['year']),
      );
    }
  }

  @override
  Future<ServerAlbumPage> albumPage({
    int offset = 0,
    int limit = 100,
    bool newest = false,
  }) async {
    if (offset < 0 || limit < 1 || limit > 500) {
      throw const MusicError('无效的专辑分页参数');
    }
    final page = newest
        ? await _newestPage(offset, limit)
        : await _sectionPage(offset, limit, const {
            'type': '9',
            'sort': 'titleSort:asc',
          }, _albumSizes);
    final found = {for (final album in _albums(page.rows)) album.id: album};
    return (
      albums: found.values.toList(),
      nextOffset: page.nextOffset,
      hasMore: page.hasMore,
    );
  }

  // Merge by addedAt, not section order: a small second library can contain
  // the newest album. Keep only the consumed raw offsets between UI pages.
  Future<({List rows, int nextOffset, bool hasMore})> _newestPage(
    int offset,
    int limit,
  ) async {
    if (_libraries.isEmpty) await ping();
    var read = _newestOffsets.values.fold(0, (a, b) => a + b);
    final positions = <String, int>{};
    if (read == offset) {
      positions.addAll(_newestOffsets);
    } else {
      read = 0;
    }
    final queues = {
      for (final section in _libraries) section: Queue<Object?>(),
    };
    final more = _libraries.toSet();
    final rows = [];
    while (rows.length < limit) {
      String? best;
      var timestamp = -1;
      for (final entry in queues.entries) {
        final section = entry.key;
        final queue = entry.value;
        if (queue.isEmpty && more.contains(section)) {
          final page = await _page(
            'library/sections/$section/all',
            positions[section] ?? 0,
            limit,
            const {'type': '9', 'sort': 'addedAt:desc'},
          );
          queue.addAll(page.rows);
          if (!page.hasMore) more.remove(section);
        }
        if (queue.isEmpty) continue;
        final row = queue.first;
        final added = row is Map ? _count(row['addedAt']) ?? 0 : 0;
        if (added > timestamp) {
          timestamp = added;
          best = section;
        }
      }
      if (best == null) break;
      final row = queues[best]!.removeFirst();
      positions[best] = (positions[best] ?? 0) + 1;
      if (read++ >= offset) rows.add(row);
    }
    _newestOffsets = positions;
    return (
      rows: rows,
      nextOffset: offset + rows.length,
      hasMore: more.isNotEmpty || queues.values.any((q) => q.isNotEmpty),
    );
  }

  @override
  Future<List<ServerAlbum>> artistAlbums(String id) async {
    if (!_number.hasMatch(id)) throw const MusicError('无效的艺术家编号');
    final result = <String, ServerAlbum>{};
    await for (final page in _pages('library/metadata/$id/children')) {
      for (final album in _albums(page.rows)) {
        result[album.id] = album;
      }
    }
    return result.values.toList();
  }

  @override
  Future<List<Track>> albumSongs(String id) async {
    if (!_number.hasMatch(id)) throw const MusicError('无效的专辑编号');
    final result = <String, Track>{};
    await for (final page in _pages('library/metadata/$id/children')) {
      for (final track in _tracks(page.rows, albumId: id)) {
        result[track.id] = track;
      }
    }
    return result.values.toList();
  }

  @override
  String get ratingNotice => 'Plex 收藏会将歌曲的个人评分改为 10 分，取消收藏会清除评分，不会恢复原评分。';

  @override
  Future<List<Track>> readStars() async {
    final found = <String, Track>{};
    await for (final rows in _allSections(const {
      'type': '10',
      'userRating': '10',
      'sort': 'titleSort:asc',
    })) {
      for (final track in _tracks(rows)) {
        if (track.starred) found[track.id] = track;
      }
    }
    return found.values.toList();
  }

  @override
  Future<void> writeStar(String id, bool value) => _change('PUT', ':/rate', {
    'identifier': _plugin,
    'key': id,
    'rating': value ? '10' : '-1',
  });

  @override
  Future<List<PlaylistAccess>> readPlaylists() async {
    final lists = <PlaylistAccess>[];
    final seen = <String>{};
    await for (final page in _pages(
      'playlists',
      params: const {'playlistType': 'audio'},
    )) {
      for (final item in page.rows.whereType<Map>()) {
        if (item['playlistType'] != 'audio') continue;
        final id = item['ratingKey'].toString();
        final name = _text(item['title']);
        if (!_number.hasMatch(id) || name == null) continue;
        if (!seen.add(id)) throw _incomplete;
        final list = ServerPlaylist(
          id: id,
          name: name,
          owner: _text(item['owner']),
          songCount: _count(item['leafCount']),
        );
        lists.add((list: list, editable: _writable(item)));
      }
    }
    return lists;
  }

  // The ordinary /playlists listing is scoped to the authenticated user.
  // Never request shared lists, infer ownership from a display name or edit
  // a playlist that doesn't explicitly identify itself as non-smart.
  bool _writable(Map row) {
    if (row['playlistType'] != 'audio' ||
        (row['type'] != null && row['type'] != 'playlist') ||
        _flag(row['smart']) != false) {
      return false;
    }
    for (final key in const [
      'shared',
      'isSmart',
      'radio',
      'isShared',
      'readOnly',
      'readonly',
      'isReadOnly',
    ]) {
      if (row.containsKey(key) && _flag(row[key]) != false) return false;
    }
    for (final key in const [
      'owned',
      'isOwned',
      'isOwner',
      'editable',
      'isEditable',
      'writable',
      'canWrite',
      'canEdit',
      'canDelete',
    ]) {
      if (row.containsKey(key) && _flag(row[key]) != true) return false;
    }
    for (final key in const [
      'owner',
      'ownerID',
      'ownerId',
      'accountID',
      'accountId',
      'userID',
      'userId',
      'sharedBy',
    ]) {
      if (row[key] != null) return false;
    }
    return true;
  }

  bool? _flag(Object? value) => switch (value) {
    true || 1 || '1' || 'true' => true,
    false || 0 || '0' || 'false' => false,
    _ => null,
  };

  @override
  bool get requiresPlaylistSong => true;

  /// Instance only. The server owner is not necessarily the token holder.
  Future<String?> machineIdentifier() async {
    if (closed || _libraries.isEmpty) return null;
    if (_machineIdentifier == null) {
      final identity = await _get('identity');
      _machineIdentifier = identity['machineIdentifier'];
    }
    final machine = _machineIdentifier;
    return machine is String && _machine.hasMatch(machine) ? machine : null;
  }

  Future<String> _songUri(String id) async {
    final machine = await machineIdentifier();
    if (machine == null || !_number.hasMatch(id)) {
      throw const MusicError('未获取到有效的 Plex 服务器或歌曲编号');
    }
    return 'server://$machine/$_plugin/library/metadata/$id';
  }

  @override
  Future<void> createList(String name, String? songId) async {
    if (songId == null) throw const MusicError('请从歌曲菜单创建 Plex 播放列表');
    await _change('POST', 'playlists', {
      'type': 'audio',
      'title': name,
      'smart': '0',
      'uri': await _songUri(songId),
    });
  }

  @override
  Future<void> renameList(ServerPlaylist list, String name) =>
      _change('PUT', 'playlists/${list.id}', {'title': name});

  @override
  Future<void> deleteList(ServerPlaylist list) =>
      _change('DELETE', 'playlists/${list.id}');

  @override
  Future<void> appendSong(ServerPlaylist list, String songId) async {
    final uri = await _songUri(songId);
    if (!canEdit(list)) throw notWritableServerPlaylist;
    await _change('PUT', 'playlists/${list.id}/items', {'uri': uri});
  }

  @override
  Future<List<Track>> readForRemoval(ServerPlaylist list) async {
    final data = await _get('playlists/${list.id}');
    final rows = data['Metadata'];
    final row = rows is List ? rows.singleOrNull : null;
    if (row is! Map ||
        row['ratingKey'].toString() != list.id ||
        !_writable(row)) {
      throw notWritableServerPlaylist;
    }
    final count = _count(row['leafCount']);
    if (row['leafCount'] != null && count == null) throw _incomplete;
    return _readPlaylist(list.id, forRemoval: true, expectedCount: count);
  }

  @override
  Future<void> removeEntry(ServerPlaylist list, Track entry) async {
    final id = entry.playlistEntryId;
    if (id == null || !_number.hasMatch(id)) {
      throw const MusicError('无效的播放列表条目编号');
    }
    await _change('DELETE', 'playlists/${list.id}/items/$id');
  }

  @override
  Future<List<Track>> playlistSongs(String id) => _readPlaylist(id);

  Future<List<Track>> _readPlaylist(
    String id, {
    bool forRemoval = false,
    int? expectedCount,
  }) async {
    if (!_number.hasMatch(id)) throw const MusicError('无效的播放列表编号');
    final songs = <Track>[];
    final entries = <String>{};
    var start = 0;
    await for (final page in _pages('playlists/$id/items', occurrences: true)) {
      expectedCount ??= page.total;
      final items = page.rows;
      final tracks = _tracks(items, playlistStart: start).toList();
      if (forRemoval &&
          (items.length != tracks.length ||
              tracks.any(
                (s) =>
                    s.playlistEntryId == null ||
                    !entries.add(s.playlistEntryId!),
              ))) {
        throw const MusicError('Plex 未提供完整且唯一的歌单条目编号');
      }
      songs.addAll(tracks);
      start += items.length;
    }
    // A short page alone is not proof that a proxy returned every occurrence.
    if (forRemoval && expectedCount != songs.length) throw _incomplete;
    return songs;
  }

  static final _format = RegExp(r'^[a-zA-Z0-9]{1,12}$');

  Iterable<Track> _tracks(
    List items, {
    int? playlistStart,
    String? albumId,
  }) sync* {
    for (final (index, item) in items.indexed) {
      if (item is! Map) continue;
      final id = item['ratingKey'].toString();
      final title = _text(item['title']);
      if (item['type'] != 'track' || !_number.hasMatch(id) || title == null) {
        continue;
      }
      final parent = item['parentRatingKey'].toString();
      final media = _maps(item['Media']).firstOrNull;
      final part = _maps(media?['Part']).firstOrNull;
      final audio = _maps(
        part?['Stream'],
      ).where((s) => '${s['streamType']}' == '2').firstOrNull;
      final format = _text(
        media?['audioCodec'] ??
            audio?['codec'] ??
            media?['container'] ??
            part?['container'],
      );
      final bitrate = _count(media?['bitrate'] ?? audio?['bitrate']);
      final entry = item['playlistItemID'].toString();
      yield Track(
        id: '$_scope:$id',
        title: title,
        source: source,
        artist:
            _text(item['originalTitle']) ??
            _text(item['grandparentTitle']) ??
            '未知歌手',
        album: _text(item['parentTitle']) ?? '',
        fileFormat: format != null && _format.hasMatch(format)
            ? format.toLowerCase()
            : null,
        bitrateKbps: bitrate != null && bitrate > 0 && bitrate <= 100000
            ? bitrate
            : null,
        starred: double.tryParse('${item['userRating']}') == 10,
        playlistIndex: playlistStart == null ? null : playlistStart + index,
        playlistEntryId:
            playlistStart != null &&
                _number.hasMatch(entry) &&
                !entry.startsWith('0')
            ? entry
            : null,
        trackNumber: positiveTrackNumber(item['index']),
        discNumber: positiveTrackNumber(item['parentIndex']),
        duration: trackDuration(item['duration']),
        artworkId: _number.hasMatch(parent) ? parent : albumId ?? id,
      );
    }
  }

  Iterable<Map> _maps(Object? value) =>
      value is List ? value.whereType<Map>() : const [];

  String? _text(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;

  int? _count(Object? value) {
    final count = int.tryParse('$value');
    return count != null && count >= 0 ? count : null;
  }

  @override
  bool owns(Track track) =>
      !closed &&
      track.source == source &&
      track.id.startsWith('$_scope:') &&
      _number.hasMatch(track.id.substring(_scope.length + 1));

  @override
  Map<String, String> streamHeaders(Track track) =>
      owns(track) ? _headers : const {};

  Future<Map> _detail(Track track) async {
    if (!owns(track)) throw const MusicError('请先连接对应的 Plex 媒体库');
    final id = track.id.substring(_scope.length + 1);
    final data = await _get('library/metadata/$id');
    for (final row in _maps(data['Metadata'])) {
      if (row['ratingKey'].toString() == id && row['type'] == 'track') {
        return row;
      }
    }
    throw _invalid;
  }

  Iterable<Map> _parts(Map row) =>
      _maps(row['Media']).expand((media) => _maps(media['Part']));

  @override
  Future<Playable> resolve(Track track) async {
    final row = await _detail(track);
    for (final part in _parts(row)) {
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
    throw const MusicError('Plex 未提供可直接播放的音频文件');
  }

  static final _lyricPath = RegExp(
    r'^/library/streams/([0-9]{1,20})(?:\.(?:lrc|txt|srt|vtt))?$',
  );

  @override
  Future<String?> lyrics(Track track) async {
    if (!owns(track)) return null;
    final row = await _detail(track);
    for (final part in _parts(row)) {
      for (final stream in _maps(part['Stream'])) {
        final key = stream['key'];
        if ('${stream['streamType']}' != '4' || key is! String) continue;
        final match = _lyricPath.firstMatch(key);
        if (match == null ||
            (stream['id'] != null && '${stream['id']}' != match[1])) {
          continue;
        }
        final req = http.Request('GET', _root.resolve(key.substring(1)))
          ..headers.addAll(_headers);
        final response = await _http.send(
          req,
          ok: const {200, 404},
          limit: 512 * 1024,
        );
        return response.statusCode == 200
            ? serverLyrics(response.bodyBytes)
            : null;
      }
    }
    return null;
  }

  @override
  Future<Uint8List?> artwork(Track track) async {
    if (!ownsArtwork(track)) return null;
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
