import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'editable_library.dart';
import 'music_server.dart';
import 'playlist_order.dart';
import 'server_lyrics.dart';
import 'track.dart';

const _auth = 'SYNO.API.Auth';
const _info = 'SYNO.AudioStation.Info';
const _song = 'SYNO.AudioStation.Song';
const _search = 'SYNO.AudioStation.Search';
const _album = 'SYNO.AudioStation.Album';
const _artist = 'SYNO.AudioStation.Artist';
const _playlist = 'SYNO.AudioStation.Playlist';
const _stream = 'SYNO.AudioStation.Stream';
const _cover = 'SYNO.AudioStation.Cover';
const _lyrics = 'SYNO.AudioStation.Lyrics';
const _versions = {
  _auth: 6,
  _info: 4,
  _song: 3,
  _search: 1,
  _album: 3,
  _artist: 3,
  _playlist: 3,
  _stream: 2,
  _cover: 1,
  _lyrics: 2,
};
const _required = {_auth, _song, _stream, _search};
const _invalid = MusicError('未收到有效的 Audio Station 数据，请核对 DSM 地址');

typedef _Page = ({List rows, int nextOffset, bool hasMore, int? total});

/// One DSM AudioStation session. Only the session's cookie and anti-CSRF
/// header are passed to the player; URLs contain no credentials.
class AudioStationClient extends EditableLibrary {
  AudioStationClient({
    required Uri base,
    required String username,
    required String password,
    String otp = '',
    http.Client Function()? client,
  }) : _http = ServerHttp(base, client: client),
       _root = _webApi(base),
       _username = username.trim(),
       _login = {
         'account': username.trim(),
         'passwd': password,
         if (otp.trim().isNotEmpty) 'otp_code': otp.trim(),
       } {
    if (username.trim().isEmpty || password.isEmpty) {
      throw const MusicError('请填写 DSM 用户名和密码');
    }
    accountScope = serverScope(_root, username.trim());
  }

  final ServerHttp _http;
  final Uri _root;
  final String _username;
  @override
  MusicSource get source => MusicSource.audioStation;
  @override
  late final String accountScope;
  String get _prefix => '$accountScope:';
  final Map<String, String> _login;
  final _endpoints = <String, ({String path, int version})>{};
  Map<String, String> _headers = const {};
  List<Track>? _first;
  bool _playlistEdit = false;

  @override
  bool get catalogAvailable =>
      _headers.isNotEmpty &&
      _endpoints.containsKey(_album) &&
      _endpoints.containsKey(_artist);
  @override
  bool get playlistsAvailable =>
      _headers.isNotEmpty && _endpoints.containsKey(_playlist);
  @override
  bool get canEditPlaylists => playlistsAvailable && _playlistEdit;
  @override
  bool get canCreatePlaylist => canEditPlaylists;
  @override
  bool get starsAvailable =>
      _headers.isNotEmpty && (_endpoints[_song]?.version ?? 0) >= 3;
  @override
  String get ratingNotice =>
      'Audio Station 收藏会将歌曲的个人评分改为 5 星，取消收藏会清除评分（设为 0），不会恢复原评分。';

  @override
  void close() {
    if (closed) return;
    super.close();
    _http.close();
    _login.clear();
    _endpoints.clear();
    _headers = const {};
    _first = null;
  }

  static Uri _webApi(Uri base) {
    final segments = base.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.lastOrNull != 'webapi') segments.add('webapi');
    return base.replace(pathSegments: [...segments, '']);
  }

  static Map _decode(http.Response response) {
    Object? body;
    try {
      body = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw _invalid;
    }
    if (body is! Map) throw _invalid;
    return body;
  }

  static Map _data(Map body, {bool auth = false}) {
    if (body['success'] == true && body['data'] is Map) {
      return body['data'] as Map;
    }
    final error = body['error'];
    if (error is! Map) throw _invalid;
    final code = error['code'].toString();
    if (auth) {
      throw MusicError(switch (code) {
        '400' => 'DSM 用户名或密码错误',
        '401' => 'DSM 账号已停用',
        '402' => '该账号没有 Audio Station 权限',
        '403' || '406' => '此账号需要双重验证，请填写动态验证码',
        '404' => '动态验证码无效，请使用新的验证码',
        '407' => '该网络地址已被 DSM 暂时限制',
        '408' || '409' => 'DSM 密码已过期',
        _ => 'DSM 登录失败，请检查账号和登录方式',
      });
    }
    throw MusicError(switch (code) {
      '105' => '该账号没有 Audio Station 权限',
      '106' || '107' || '119' => 'DSM 会话已过期，请重新连接',
      '102' || '103' || '104' => '请确认 NAS 已启用兼容的 Audio Station 套件',
      _ => 'Audio Station 请求失败，请检查套件和账号权限',
    });
  }

  Future<void> _discover() async {
    final query = {
      'api': 'SYNO.API.Info',
      'method': 'query',
      'version': '1',
      'query': _versions.keys.join(','),
    };
    final uri = _root.resolve('entry.cgi').replace(queryParameters: query);
    final result = await _http.send(
      http.Request('GET', uri),
      ok: const {200, 404},
    );
    var body = result.statusCode == 404 ? null : _decode(result);
    // Older DSM releases may serve entry.cgi but expose API.Info only
    // through query.cgi. Only retry this credential-free discovery step.
    final error = body?['error'];
    if (body == null ||
        (body['success'] == false &&
            error is Map &&
            const {'102', '103', '104'}.contains(error['code'].toString()))) {
      body = _decode(
        await _http.send(
          http.Request(
            'GET',
            _root.resolve('query.cgi').replace(queryParameters: query),
          ),
        ),
      );
    }
    final info = _data(body);
    _endpoints.clear();
    for (final api in _versions.keys) {
      final details = info[api];
      if (details is! Map) continue;
      final path = details['path'];
      final min = int.tryParse('${details['minVersion'] ?? 1}');
      final max = int.tryParse('${details['maxVersion'] ?? 1}');
      if (min == null || max == null || min < 1 || max < min) continue;
      // Keep the existing v2 read protocol for NASes without privilege info.
      final preferred = api == _playlist && min <= 2 && info[_info] is! Map
          ? 2
          : _versions[api]!;
      final version = preferred.clamp(1, max);
      // Only send passwords to DSM's known login scripts. Do not resolve
      // arbitrary paths supplied by discovery, even on the same host.
      final expected = api == _auth
          ? 'auth.cgi'
          : 'AudioStation/${api.split('.').last.toLowerCase()}.cgi';
      if (path != 'entry.cgi' && path != expected) {
        if (!_required.contains(api)) continue;
        throw _invalid;
      }
      if (version < min || (api == _auth && version < 3)) {
        continue;
      }
      _endpoints[api] = (path: path as String, version: version);
    }
    if (!_required.every(_endpoints.containsKey)) {
      throw const MusicError('未发现可用的 Audio Station 接口，请检查 DSM 地址及套件版本');
    }
  }

  Uri _url(String api, String method, [Map<String, String> args = const {}]) {
    final endpoint = _endpoints[api];
    if (endpoint == null) throw const MusicError('请先连接 Audio Station');
    return _root
        .resolve(endpoint.path)
        .replace(
          queryParameters: {
            'api': api,
            'version': endpoint.version.toString(),
            'method': method,
            ...args,
          },
        );
  }

  @override
  Future<void> ping() async {
    if (_headers.isEmpty) {
      if (_login.isEmpty) throw const MusicError('请重新填写登录信息');
      await _discover();
      final request = http.Request('POST', _url(_auth, 'login'))
        ..bodyFields = {
          ..._login,
          'session': 'AudioStation',
          'format': 'sid',
          if (_endpoints[_auth]!.version >= 6) 'enable_syno_token': 'yes',
        };
      _login.clear();
      final data = _data(_decode(await _http.send(request)), auth: true);
      final sid = data['sid'];
      final csrf = data['synotoken'];
      final safe = RegExp(r'^[a-zA-Z0-9_.=+/~-]{1,2048}$');
      if (sid is! String ||
          !safe.hasMatch(sid) ||
          (csrf != null &&
              csrf != '' &&
              (csrf is! String || !safe.hasMatch(csrf)))) {
        throw _invalid;
      }
      _headers = Map.unmodifiable({
        'Cookie': 'id=$sid',
        if (csrf is String && csrf.isNotEmpty) 'X-SYNO-TOKEN': csrf,
      });
    }
    _playlistEdit = false;
    if (_endpoints[_playlist]?.version == 3 && _endpoints.containsKey(_info)) {
      try {
        final info = await _get(_info, 'getinfo', const {});
        final privileges = info['privilege'];
        _playlistEdit =
            privileges is Map && privileges['playlist_edit'] == true;
      } on MusicError {
        // An unavailable optional privilege endpoint leaves lists read-only.
        if (closed) rethrow;
      }
    }
    // DSM authentication alone does not imply access to the music library.
    _first = await _random();
  }

  @override
  Future<List<Track>> randomSongs() async {
    final first = _first;
    _first = null;
    return first ?? await _random();
  }

  @override
  Future<List<Track>> search(String keyword) async {
    final query = keyword.trim();
    if (query.isEmpty) return [];
    return (await songPage(query: query)).songs;
  }

  static String? _text(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;
  static final _validId = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');

  static int? _count(Object? value) {
    if (value is int && value >= 0) return value;
    if (value is String && _digits.hasMatch(value)) return int.tryParse(value);
    return null;
  }

  static final _digits = RegExp(r'^[0-9]+$');

  Future<Map> _get(String api, String method, Map<String, String> args) async {
    if (_headers.isEmpty) throw const MusicError('请先连接 Audio Station');
    final request = http.Request('GET', _url(api, method, args))
      ..headers.addAll(_headers);
    return _data(_decode(await _http.send(request)));
  }

  Future<List<Track>> _random() async => _tracks(
    (await _page(_song, limit: 30, filters: const {'sort_by': 'random'})).rows,
  );

  @override
  Future<ServerSongPage> songPage({
    int offset = 0,
    int limit = 100,
    String query = '',
  }) async {
    final term = query.trim();
    final page = await _page(
      term.isEmpty ? _song : _search,
      filters: {if (term.isNotEmpty) 'keyword': term},
      offset: offset,
      limit: limit,
    );
    return (
      songs: _tracks(page.rows),
      nextOffset: page.nextOffset,
      hasMore: page.hasMore,
    );
  }

  // DSM counts raw rows, including duplicates and unplayable entries. The
  // playlist detail endpoint nests its own pagination under "additional".
  Future<_Page> _page(
    String api, {
    int offset = 0,
    int limit = 100,
    Map<String, String> filters = const {},
    bool forRemoval = false,
    String? playlistId,
  }) async {
    if (offset < 0 || limit <= 0) throw const MusicError('无效的曲库分页参数');
    final field = switch (api) {
      _album => 'albums',
      _artist => 'artists',
      _playlist when playlistId == null => 'playlists',
      _ => 'songs',
    };
    final nested = playlistId != null && _endpoints[_playlist]?.version == 3;
    var data = await _get(api, playlistId == null ? 'list' : 'getinfo', {
      'library': 'all',
      if (!nested) ...{'offset': '$offset', 'limit': '$limit'},
      if (api != _playlist) ...{
        'sort_by': field == 'songs' ? 'title' : 'name',
        'sort_direction': 'ASC',
        if (field == 'songs')
          'additional': starsAvailable
              ? 'song_tag,song_audio,song_rating'
              : 'song_tag,song_audio',
      },
      if (playlistId != null) ...{
        'id': playlistId,
        if (nested) ...{'songs_offset': '$offset', 'songs_limit': '$limit'},
        'additional': nested && starsAvailable
            ? 'songs_song_tag,songs_song_audio,songs_song_rating'
            : 'songs_song_tag,songs_song_audio',
        'sort_direction': 'ASC',
      },
      ...filters,
    });
    if (playlistId != null) {
      final lists = data['playlists'];
      if (lists is! List || lists.length != 1) throw _invalid;
      final list = lists.single;
      if (list is! Map ||
          list['id'] != playlistId ||
          list['additional'] is! Map) {
        throw _invalid;
      }
      if (forRemoval && !_writable(list)) throw notWritableServerPlaylist;
      data = list['additional'] as Map;
    }
    final rows = data[field];
    if (rows is! List) throw _invalid;
    final start = data[playlistId == null ? 'offset' : 'songs_offset'];
    if ((start != null || forRemoval) && _count(start) != offset) {
      throw _invalid;
    }
    final count = switch (api) {
      _search => data['songTotal'] ?? data['songs_total'] ?? data['total'],
      _playlist when playlistId != null =>
        data['songs_total'] ?? (forRemoval ? null : data['total']),
      _ => data['total'],
    };
    final total = _count(count);
    if (total == null && (count != null || forRemoval)) throw _invalid;
    final next = offset + rows.length;
    if (rows.isEmpty && total != null && total > offset) throw _invalid;
    if (rows.isNotEmpty && total != null && next > total) throw _invalid;
    return (
      rows: rows,
      total: total,
      nextOffset: next,
      hasMore: total != null ? next < total : rows.length >= limit,
    );
  }

  // Unlike songPage, these requests drain all pages without another tap.
  // Bound work if a broken NAS ignores offsets or supplies a bogus total.
  Stream<_Page> _pages(
    String api, {
    Map<String, String> filters = const {},
    String? playlistId,
    bool forRemoval = false,
  }) async* {
    var offset = 0;
    int? total;
    for (var i = 0; i < 1000; i++) {
      final page = await _page(
        api,
        offset: offset,
        filters: filters,
        playlistId: playlistId,
        forRemoval: forRemoval,
      );
      if (forRemoval && total != null && page.total != total) throw _invalid;
      total = page.total;
      yield page;
      if (!page.hasMore) return;
      offset = page.nextOffset;
    }
    throw const MusicError('Audio Station 分页过多，请检查服务');
  }

  void _requireCatalog() {
    if (!catalogAvailable) {
      throw const MusicError('此版本的 Audio Station 不支持专辑和艺术家浏览');
    }
  }

  @override
  Future<List<ServerArtist>> artists() async {
    _requireCatalog();
    final artists = <ServerArtist>[];
    final seen = <String>{};
    await for (final page in _pages(_artist)) {
      final before = artists.length;
      for (final row in page.rows.whereType<Map>()) {
        final name = _text(row['name']);
        if (name == null) continue;
        final key = _CatalogKey(artist: name);
        if (!key.valid || !seen.add(name)) continue;
        final id = key.id;
        artists.add((
          id: id,
          name: name,
          coverArt: _endpoints.containsKey(_cover) ? id : null,
          albumCount: _count(row['album_count'] ?? row['albums_total']),
        ));
      }
      if (page.rows.isNotEmpty && artists.length == before) throw _invalid;
    }
    return artists;
  }

  List<ServerAlbum> _albums(List rows, Set<String> seen) {
    final albums = <ServerAlbum>[];
    for (final row in rows.whereType<Map>()) {
      final name = _text(row['name']);
      if (name == null) continue;
      final artist = _text(row['artist']);
      final albumArtist = _text(row['album_artist']);
      final key = _CatalogKey(
        album: name,
        artist: artist ?? '',
        albumArtist: albumArtist ?? '',
      );
      if (!key.valid) continue;
      final id = key.id;
      if (!seen.add(id)) continue;
      final year = _count(row['year']);
      albums.add((
        id: id,
        name: name,
        artist: _text(row['display_artist']) ?? albumArtist ?? artist,
        coverArt: _endpoints.containsKey(_cover) ? id : null,
        songCount: _count(row['song_count'] ?? row['songs_total']),
        year: year == 0 ? null : year,
      ));
    }
    if (rows.isNotEmpty && albums.isEmpty) throw _invalid;
    return albums;
  }

  @override
  Future<ServerAlbumPage> albumPage({
    int offset = 0,
    int limit = 100,
    bool newest = false,
  }) async {
    _requireCatalog();
    if (limit > 500) throw const MusicError('无效的专辑分页参数');
    final page = await _page(
      _album,
      offset: offset,
      limit: limit,
      filters: newest
          ? const {'sort_by': 'time', 'sort_direction': 'DESC'}
          : const {},
    );
    return (
      albums: _albums(page.rows, {}),
      nextOffset: page.nextOffset,
      hasMore: page.hasMore,
    );
  }

  @override
  Future<List<ServerAlbum>> artistAlbums(String id) async {
    _requireCatalog();
    final key = _CatalogKey.parse(id);
    if (key == null || key.album != null) throw const MusicError('无效的艺术家编号');
    final albums = <ServerAlbum>[];
    final seen = <String>{};
    await for (final page in _pages(_album, filters: {'artist': key.artist})) {
      albums.addAll(_albums(page.rows, seen));
    }
    return albums;
  }

  @override
  Future<List<Track>> albumSongs(String id) async {
    _requireCatalog();
    final key = _CatalogKey.parse(id);
    if (key == null || key.album == null) throw const MusicError('无效的专辑编号');
    final songs = await _filteredSongs({
      'album': key.album!,
      if (key.artist.isNotEmpty) 'artist': key.artist,
      if (key.albumArtist.isNotEmpty) 'album_artist': key.albumArtist,
      'sort_by': 'track',
    });
    return PlaylistOrder.track.apply(songs);
  }

  Future<List<Track>> _filteredSongs(Map<String, String> filters) async {
    final songs = <Track>[];
    final seen = <String>{};
    await for (final page in _pages(_song, filters: filters)) {
      final before = songs.length;
      songs.addAll(_tracks(page.rows).where((song) => seen.add(song.id)));
      if (page.rows.isNotEmpty && songs.length == before) throw _invalid;
    }
    return songs;
  }

  @override
  Future<List<Track>> readStars() async {
    final songs = await _filteredSongs(const {'rating': '5'});
    // Some releases silently ignore unsupported filter parameters. Never
    // promote an unconfirmed rating to a favorite in the session cache.
    return songs.where((song) => song.starred).toList();
  }

  // A successful DSM write may have no data object. Never retry a write,
  // even if the session expires or the reply is lost after the mutation.
  Future<void> _change(
    String api,
    String method,
    Map<String, String> fields,
  ) async {
    if (_headers.isEmpty) throw const MusicError('请先连接 Audio Station');
    final request = http.Request('POST', _url(api, method))
      ..headers.addAll(_headers)
      ..bodyFields = fields;
    final body = _decode(await _http.send(request));
    if (body['success'] != true) _data(body);
    if (body['error'] != null) throw _invalid;
  }

  @override
  Future<void> writeStar(String id, bool value) =>
      _change(_song, 'setrating', {'id': id, 'rating': value ? '5' : '0'});

  static final _personalList = RegExp(r'^playlist_personal_normal/[0-9]+$');

  bool _writable(Map row) {
    final id = row['id'];
    // Some DSM versions omit owner on the authenticated personal library.
    // Require positive personal scope and reject any contradictory metadata.
    if (!canEditPlaylists ||
        id is! String ||
        !_personalList.hasMatch(id) ||
        (row.containsKey('owner') && row['owner'] != _username) ||
        (row.containsKey('library') && row['library'] != 'personal') ||
        (row['owner'] != _username && row['library'] != 'personal') ||
        (row.containsKey('type') && row['type'] != 'normal')) {
      return false;
    }
    for (final key in const [
      'readonly',
      'readOnly',
      'read_only',
      'is_readonly',
      'is_read_only',
      'isReadOnly',
      'smart',
      'shared',
      'is_predefined',
      'is_smart',
      'is_shared',
    ]) {
      if (row.containsKey(key) &&
          !const {false, 0, 'false', '0'}.contains(row[key])) {
        return false;
      }
    }
    for (final key in const ['can_edit', 'canEdit', 'editable', 'writable']) {
      if (row.containsKey(key) &&
          !const {true, 1, 'true', '1'}.contains(row[key])) {
        return false;
      }
    }
    return true;
  }

  @override
  Future<void> createList(String name, String? songId) => _change(
    _playlist,
    'create',
    {'name': name, 'library': 'personal', 'songs': ?songId},
  );

  @override
  Future<void> renameList(ServerPlaylist list, String name) =>
      _change(_playlist, 'rename', {'id': list.id, 'new_name': name});

  @override
  Future<void> deleteList(ServerPlaylist list) =>
      _change(_playlist, 'delete', {'id': list.id});

  @override
  Future<void> appendSong(ServerPlaylist list, String songId) => _change(
    _playlist,
    'updatesongs',
    {'id': list.id, 'offset': '-1', 'limit': '0', 'songs': songId},
  );

  @override
  Future<void> removeEntry(ServerPlaylist list, Track entry) async {
    final index = entry.playlistIndex;
    if (index == null || index < 0) throw _invalid;
    await _change(_playlist, 'updatesongs', {
      'id': list.id,
      'offset': '$index',
      'limit': '1',
      'songs': '',
    });
  }

  @override
  Future<List<PlaylistAccess>> readPlaylists() async {
    final lists = <PlaylistAccess>[];
    final seen = <String>{};
    await for (final page in _pages(_playlist)) {
      final rows = page.rows;
      final before = lists.length;
      for (final row in rows.whereType<Map>()) {
        final id = _text(row['id']);
        final name = _text(row['name']);
        if (id == null ||
            id != row['id'] ||
            name == null ||
            !isSafeServerText(id)) {
          continue;
        }
        if (!seen.add(id)) throw _invalid;
        final extra = row['additional'];
        final count =
            row['songs_total'] ??
            row['song_count'] ??
            (extra is Map ? extra['songs_total'] : null);
        lists.add((
          list: ServerPlaylist(
            id: id,
            name: name,
            owner: _text(row['owner']),
            songCount: _count(count),
          ),
          editable: _writable(row),
        ));
      }
      if (rows.isNotEmpty && lists.length == before) throw _invalid;
    }
    return lists;
  }

  @override
  Future<List<Track>> playlistSongs(String id) => _readPlaylist(id);

  @override
  Future<List<Track>> readForRemoval(ServerPlaylist list) =>
      _readPlaylist(list.id, forRemoval: true);

  Future<List<Track>> _readPlaylist(
    String id, {
    bool forRemoval = false,
  }) async {
    if (!_endpoints.containsKey(_playlist) ||
        _text(id) == null ||
        !isSafeServerText(id)) {
      throw const MusicError('此播放列表不可用');
    }
    final songs = <Track>[];
    await for (final page in _pages(
      _playlist,
      playlistId: id,
      forRemoval: forRemoval,
    )) {
      // Never compact positions around a corrupt row. A partial view may be
      // played but must not authorize a positional edit, even on a later page.
      final entries = _tracks(
        page.rows,
        playlistStart: page.nextOffset - page.rows.length,
      );
      if (forRemoval && entries.length != page.rows.length) {
        throw const MusicError('未能获取完整播放列表，请刷新后重新选择');
      }
      songs.addAll(entries);
    }
    return songs;
  }

  List<Track> _tracks(List rows, {int? playlistStart}) {
    final seen = <String>{};
    final songs = <Track>[];
    for (final (index, row) in rows.indexed) {
      if (row is! Map) continue;
      final id = _text(row['id']);
      final title = _text(row['title']);
      if (id == null ||
          title == null ||
          id != row['id'] ||
          !_validId.hasMatch(id) ||
          (playlistStart == null && !seen.add(id))) {
        continue;
      }
      final extra = row['additional'];
      final tag = extra is Map ? extra['song_tag'] : null;
      final audioData = extra is Map ? extra['song_audio'] : null;
      final audio = audioData is Map ? audioData : const {};
      final tags = tag is Map ? tag : const {};
      final seconds = num.tryParse('${audio['duration']}');
      final rating = extra is Map ? extra['song_rating'] : null;
      final score =
          (rating is Map ? rating['rating'] : rating) ??
          row['rating'] ??
          tags['rating'];
      songs.add(
        Track(
          source: source,
          id: '$_prefix$id',
          title: title,
          artist:
              _text(tags['artist']) ?? _text(tags['album_artist']) ?? '未知歌手',
          album: _text(tags['album']) ?? '',
          trackNumber: positiveTrackNumber(tags['track']),
          discNumber: positiveTrackNumber(tags['disc']),
          fileFormat: _format(audio, row['path']),
          bitrateKbps: _bitrate(audio['bitrate']),
          starred: _count(score) == 5,
          playlistIndex: playlistStart == null ? null : playlistStart + index,
          duration: seconds != null && seconds > 0 && seconds <= 86400
              ? trackDuration(seconds * 1000)
              : null,
        ),
      );
    }
    if (rows.isNotEmpty && songs.isEmpty) throw _invalid;
    return songs;
  }

  static String? _format(Map audio, Object? path) {
    // Never keep DSM file paths or URL parameters in the index.
    for (final field in [audio['container'], audio['codec']]) {
      final value = _text(field)?.toLowerCase();
      if (value != null && RegExp(r'^[a-z0-9]{2,8}$').hasMatch(value)) {
        return value;
      }
    }
    if (path is! String || path.contains('?') || path.contains('#')) {
      return null;
    }
    return RegExp(r'\.([a-zA-Z0-9]{2,5})$').firstMatch(path)?[1]?.toLowerCase();
  }

  static int? _bitrate(Object? value) {
    final rate = _count(value);
    if (rate == null || rate == 0 || rate > 100000000) return null;
    return rate >= 10000 ? (rate / 1000).round() : rate;
  }

  String? _scopedId(Track track) {
    if (closed || track.source != source || !track.id.startsWith(_prefix)) {
      return null;
    }
    return track.id.substring(_prefix.length);
  }

  String? _songId(Track track) {
    final id = _scopedId(track);
    return id != null && _validId.hasMatch(id) ? id : null;
  }

  @override
  bool owns(Track track) => _songId(track) != null;

  String _id(Track track) {
    final id = _songId(track);
    if (id == null || _headers.isEmpty) {
      throw const MusicError('请选择对应 Audio Station 中的歌曲');
    }
    return id;
  }

  @override
  Future<Playable> resolve(Track track) async {
    final id = _id(track);
    return (uri: _url(_stream, 'stream', {'id': id}), duration: track.duration);
  }

  @override
  Map<String, String> streamHeaders(Track track) {
    _id(track);
    return _headers;
  }

  @override
  Future<Uint8List?> artwork(Track track) async {
    if (!_endpoints.containsKey(_cover) || !ownsArtwork(track)) return null;
    final key = track is CatalogCover
        ? _CatalogKey.parse(track.artworkId!)
        : null;
    if (track is CatalogCover && key == null) return null;
    final url = _url(_cover, key == null ? 'getsongcover' : 'getcover', {
      'library': 'all',
      if (key == null)
        'id': _id(track)
      else ...{
        'type': key.album == null ? 'artist' : 'album',
        'artist_name': key.artist,
        if (key.album != null) ...{
          'album_name': key.album!,
          'album_artist_name': key.albumArtist,
        },
      },
    });
    final response = await _http.send(
      http.Request('GET', url)..headers.addAll(_headers),
      ok: const {200, 404},
    );
    if (response.statusCode != 200 ||
        !(response.headers['content-type'] ?? '').startsWith('image/')) {
      return null;
    }
    return response.bodyBytes;
  }

  @override
  Future<String?> lyrics(Track track) async {
    final id = _songId(track);
    if (id == null || !_endpoints.containsKey(_lyrics)) return null;
    final data = await _get(_lyrics, 'getlyrics', {'id': id});
    final text = _text(data['lyrics']);
    return text == null ? null : serverLyrics(utf8.encode(text));
  }
}

// DSM indexes albums by name, artist and album artist rather than a song ID.
// Encode the fields separately: delimiters and non-ASCII names must round-trip.
class _CatalogKey {
  const _CatalogKey({required this.artist, this.album, this.albumArtist = ''});
  final String? album;
  final String artist;
  final String albumArtist;

  bool get valid =>
      (album ?? artist).trim().isNotEmpty &&
      [
        artist,
        albumArtist,
        ?album,
      ].every((s) => s.length <= 512 && isSafeServerText(s));

  String get id => album == null
      ? 'artist/${Uri.encodeComponent(artist)}'
      : 'album/${[album!, artist, albumArtist].map(Uri.encodeComponent).join('/')}';

  static _CatalogKey? parse(String id) {
    if (id.length > 20000 || !id.contains('/')) return null;
    try {
      final key = switch (id.split('/')) {
        ['artist', final name] => _CatalogKey(
          artist: Uri.decodeComponent(name),
        ),
        ['album', final album, final artist, final albumArtist] => _CatalogKey(
          album: Uri.decodeComponent(album),
          artist: Uri.decodeComponent(artist),
          albumArtist: Uri.decodeComponent(albumArtist),
        ),
        _ => null,
      };
      return key != null && key.valid && key.id == id ? key : null;
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }
}
