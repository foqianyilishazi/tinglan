import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'music_server.dart';
import 'track.dart';

const _auth = 'SYNO.API.Auth';
const _song = 'SYNO.AudioStation.Song';
const _search = 'SYNO.AudioStation.Search';
const _playlist = 'SYNO.AudioStation.Playlist';
const _stream = 'SYNO.AudioStation.Stream';
const _cover = 'SYNO.AudioStation.Cover';
const _lyrics = 'SYNO.AudioStation.Lyrics';
const _versions = {
  _auth: 6,
  _song: 3,
  _search: 1,
  _playlist: 2,
  _stream: 2,
  _cover: 1,
  _lyrics: 2,
};
const _invalid = MusicError('未收到有效的 Audio Station 数据，请核对 DSM 地址');

/// One DSM AudioStation session. Only the session's cookie and anti-CSRF
/// header are passed to the player; URLs contain no credentials.
class AudioStationClient extends LibraryServer {
  AudioStationClient({
    required Uri base,
    required String username,
    required String password,
    String otp = '',
    http.Client Function()? client,
  }) : _http = ServerHttp(base, client: client),
       _root = _webApi(base),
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
  @override
  late final String accountScope;
  String get _prefix => '$accountScope:';
  final Map<String, String> _login;
  final _endpoints = <String, ({String path, int version})>{};
  Map<String, String> _headers = const {};
  List<Track>? _first;

  @override
  void close() {
    _http.close();
    _login.clear();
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
    for (final api in _versions.keys) {
      final details = info[api];
      if (details is! Map) continue;
      final path = details['path'];
      final min = int.tryParse('${details['minVersion']}') ?? 1;
      final max = int.tryParse('${details['maxVersion']}') ?? _versions[api]!;
      final version = _versions[api]!.clamp(1, max < 1 ? 1 : max);
      // Only send passwords to DSM's known login scripts. Do not resolve
      // arbitrary paths supplied by discovery, even on the same host.
      final expected = api == _auth
          ? 'auth.cgi'
          : 'AudioStation/${api.split('.').last.toLowerCase()}.cgi';
      if (path != 'entry.cgi' && path != expected) {
        if (api == _playlist) continue;
        throw _invalid;
      }
      if (version < min || version > max || (api == _auth && version < 3)) {
        continue;
      }
      _endpoints[api] = (path: path as String, version: version);
    }
    if (![_auth, _song, _stream, _search].every(_endpoints.containsKey)) {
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

  Future<List<Track>> _random() async =>
      _tracks((await _page(_song, limit: 30, random: true)).rows);

  @override
  Future<({List<Track> songs, int nextOffset, bool hasMore})> songPage({
    int offset = 0,
    int limit = 100,
    String query = '',
  }) async {
    if (offset < 0 || limit <= 0) throw const MusicError('无效的曲库分页参数');
    final term = query.trim();
    final page = await _page(
      term.isEmpty ? _song : _search,
      query: term,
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
  Future<({List rows, int nextOffset, bool hasMore})> _page(
    String api, {
    int offset = 0,
    int limit = 100,
    String query = '',
    bool random = false,
    String? playlistId,
  }) async {
    final uri = _url(api, playlistId == null ? 'list' : 'getinfo', {
      'library': 'all',
      'offset': '$offset',
      'limit': '$limit',
      if (api != _playlist) ...{
        'sort_by': random ? 'random' : 'title',
        'sort_direction': 'ASC',
        'additional': 'song_tag,song_audio',
      },
      if (query.isNotEmpty) 'keyword': query,
      if (playlistId != null) ...{
        'id': playlistId,
        'additional': 'songs_song_tag,songs_song_audio',
        'sort_direction': 'ASC',
      },
    });
    var data = _data(
      _decode(
        await _http.send(http.Request('GET', uri)..headers.addAll(_headers)),
      ),
    );
    if (playlistId != null) {
      final lists = data['playlists'];
      if (lists is! List || lists.length != 1) throw _invalid;
      final list = lists.single;
      if (list is! Map ||
          list['id'] != playlistId ||
          list['additional'] is! Map) {
        throw _invalid;
      }
      data = list['additional'] as Map;
    }
    final rows =
        data[api == _playlist && playlistId == null ? 'playlists' : 'songs'];
    if (rows is! List) throw _invalid;
    final start = data[playlistId == null ? 'offset' : 'songs_offset'];
    if (start != null && int.tryParse('$start') != offset) throw _invalid;
    final count = data['songs_total'] ?? data['songTotal'] ?? data['total'];
    final total = int.tryParse('$count');
    final next = offset + rows.length;
    if (rows.isEmpty && total != null && total > offset) throw _invalid;
    return (
      rows: rows,
      nextOffset: next,
      hasMore: total != null ? next < total : rows.length >= limit,
    );
  }

  // Unlike songPage, these requests drain all pages without another tap.
  // Bound work if a broken NAS ignores offsets or supplies a bogus total.
  Stream<List> _playlistPages([String? id]) async* {
    var offset = 0;
    for (var i = 0; i < 1000; i++) {
      final page = await _page(_playlist, offset: offset, playlistId: id);
      yield page.rows;
      if (!page.hasMore) return;
      offset = page.nextOffset;
    }
    throw const MusicError('Audio Station 播放列表分页过多，请检查服务');
  }

  @override
  Future<List<ServerPlaylist>> playlists() async {
    if (!_endpoints.containsKey(_playlist)) return [];
    final lists = <ServerPlaylist>[];
    final seen = <String>{};
    await for (final rows in _playlistPages()) {
      final before = lists.length;
      for (final row in rows.whereType<Map>()) {
        final id = _text(row['id']);
        final name = _text(row['name']);
        if (id == null || name == null || !seen.add(id)) continue;
        final count = int.tryParse(
          '${row['songs_total'] ?? row['song_count']}',
        );
        lists.add(
          ServerPlaylist(
            id: id,
            name: name,
            owner: _text(row['owner']),
            songCount: count != null && count >= 0 ? count : null,
          ),
        );
      }
      if (rows.isNotEmpty && lists.length == before) throw _invalid;
    }
    return lists;
  }

  @override
  Future<List<Track>> playlistSongs(String id) async {
    if (!_endpoints.containsKey(_playlist) || _text(id) == null) {
      throw const MusicError('此播放列表不可用');
    }
    final songs = <Track>[];
    await for (final rows in _playlistPages(id)) {
      songs.addAll(_tracks(rows, keepDuplicates: true));
    }
    return songs;
  }

  List<Track> _tracks(List rows, {bool keepDuplicates = false}) {
    final seen = <String>{};
    final songs = <Track>[];
    for (final row in rows.whereType<Map>()) {
      final id = _text(row['id']);
      final title = _text(row['title']);
      if (id == null ||
          title == null ||
          !_validId.hasMatch(id) ||
          (!keepDuplicates && !seen.add(id))) {
        continue;
      }
      final extra = row['additional'];
      final tag = extra is Map ? extra['song_tag'] : null;
      final audio = extra is Map ? extra['song_audio'] : null;
      final tags = tag is Map ? tag : const {};
      final seconds = audio is Map
          ? num.tryParse('${audio['duration']}')
          : null;
      songs.add(
        Track(
          source: MusicSource.audioStation,
          id: '$_prefix$id',
          title: title,
          artist:
              _text(tags['artist']) ?? _text(tags['album_artist']) ?? '未知歌手',
          album: _text(tags['album']) ?? '',
          trackNumber: positiveTrackNumber(tags['track']),
          discNumber: positiveTrackNumber(tags['disc']),
          duration: seconds != null && seconds > 0 && seconds <= 86400
              ? trackDuration(seconds * 1000)
              : null,
        ),
      );
    }
    if (rows.isNotEmpty && songs.isEmpty) throw _invalid;
    return songs;
  }

  @override
  bool owns(Track track) =>
      !_http.closed &&
      track.source == MusicSource.audioStation &&
      track.id.startsWith(_prefix) &&
      _validId.hasMatch(track.id.substring(_prefix.length));

  String _id(Track track) {
    if (!owns(track) || _headers.isEmpty) {
      throw const MusicError('请先连接对应的 Audio Station');
    }
    return track.id.substring(_prefix.length);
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
    if (!_endpoints.containsKey(_cover) || !owns(track)) return null;
    final url = _url(_cover, 'getsongcover', {
      'id': _id(track),
      'library': 'all',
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
    if (!_endpoints.containsKey(_lyrics) || !owns(track)) return null;
    final url = _url(_lyrics, 'getlyrics', {'id': _id(track)});
    final data = _data(
      _decode(
        await _http.send(http.Request('GET', url)..headers.addAll(_headers)),
      ),
    );
    final lyrics = _text(data['lyrics']);
    if (lyrics == null ||
        RegExp(r'^(?:[A-Za-z][A-Za-z0-9+.-]*:)?//').hasMatch(lyrics)) {
      return null;
    }
    return lyrics;
  }
}
