import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:http/http.dart' as http;

import 'music_server.dart';
import 'track.dart';

export 'music_server.dart' show ServerPlaylist;

part 'subsonic_browse.dart';

/// A single authenticated Subsonic / Navidrome session. Only a scoped resource
/// ID reaches the library; stream URLs and credentials belong to this session.
class SubsonicClient extends LibraryServer {
  SubsonicClient({
    required Uri base,
    required String username,
    required String password,
    http.Client Function()? client,
    this.timeout = const Duration(seconds: 12),
  }) : base = _normalize(base),
       username = username.trim(),
       _password = password,
       _client = client ?? http.Client.new {
    if (this.username.isEmpty || _password.isEmpty) {
      throw const MusicError('请填写用户名和密码');
    }
  }

  final Uri base;
  final String username;
  String _password;
  final http.Client Function() _client;
  final _pending = <http.Client>{};
  bool _closed = false;
  final Duration timeout;
  final _random = Random.secure();
  late final String scope = serverScope(base, username);
  @override
  String get accountScope => scope;
  late final SubsonicCatalog catalog = SubsonicCatalog._(this);

  final starsRevision = ValueNotifier(0);
  final playlistsRevision = ValueNotifier(0);
  final _writes = <String>{};
  final _stars = <String, bool>{};
  bool _allStarsKnown = false;
  int _starsRequest = 0;

  // IDs and owner names alone do not identify a server. Mark the actual
  // objects we issued, without retaining old responses when the UI lets go.
  final _issued = Expando<bool>();
  final _editable = <String>{};
  int _listsRequest = 0;

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _password = '';
    _stars.clear();
    _editable.clear();
    starsRevision.dispose();
    playlistsRevision.dispose();
    for (final client in _pending.toList()) {
      client.close();
    }
    _pending.clear();
  }

  static Uri _normalize(Uri uri) {
    if (uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const MusicError('请填写不含账号、参数和片段的 HTTPS 服务器地址');
    }
    try {
      final parts = uri.pathSegments.toList();
      while (parts.isNotEmpty && parts.last.isEmpty) {
        parts.removeLast();
      }
      if (parts.lastOrNull == 'rest') parts.removeLast();
      return uri.replace(pathSegments: parts);
    } on FormatException {
      throw const MusicError('服务器地址格式不正确');
    }
  }

  // Subsonic 1.13 token authentication. Each API call, including playback,
  // gets a new salt. Do not retry with the legacy plaintext password scheme.
  Uri _url(String method, Map<String, String> params) {
    final salt = base64Url.encode(
      List.generate(12, (_) => _random.nextInt(256)),
    );
    return base.replace(
      pathSegments: [...base.pathSegments, 'rest', '$method.view'],
      queryParameters: {
        'u': username,
        's': salt,
        't': md5.convert(utf8.encode('$_password$salt')).toString(),
        'v': '1.13.0',
        'c': 'OpenM',
        'f': 'json',
        ...params,
      },
    );
  }

  @override
  Future<void> ping() async {
    await _api('ping');
  }

  @override
  Future<List<Track>> search(String keyword) async {
    final query = keyword.trim();
    if (query.isEmpty) return [];
    return (await songPage(query: query)).songs;
  }

  /// Navidrome / OpenSubsonic use the quoted empty query to page the library.
  /// Offset is in server rows, not the number left after filtering duplicates,
  /// invalid entries and videos. A full last page needs one more empty read.
  @override
  Future<({List<Track> songs, int nextOffset, bool hasMore})> songPage({
    int offset = 0,
    int limit = 100,
    String query = '',
  }) async {
    if (offset < 0 || limit <= 0) throw const MusicError('无效的曲库分页参数');
    final term = query.trim();
    final response = await _api('search3', {
      'query': term.isEmpty ? '""' : term,
      'artistCount': '0',
      'albumCount': '0',
      'songCount': '$limit',
      'songOffset': '$offset',
    });
    final rows = _rows(response['searchResult3'], 'song');
    return (
      songs: _songs(rows, scope),
      nextOffset: offset + rows.length,
      hasMore: rows.length >= limit,
    );
  }

  @override
  Future<List<Track>> randomSongs() async {
    final response = await _api('getRandomSongs', {'size': '30'});
    return _songs(_rows(response['randomSongs'], 'song'), scope);
  }

  // A read never issues a revision. Successful edits synchronise the queue,
  // search results and any open detail page without mutating their snapshots.
  bool isStarred(Track song) =>
      owns(song) && (_stars[song.id] ?? (!_allStarsKnown && song.starred));

  Future<List<Track>> starredSongs() async {
    final request = ++_starsRequest;
    final revision = starsRevision.value;
    final bytes = await _request('getStarred2', const {});
    final prefix = scope;
    final songs = bytes.length > 256 * 1024
        ? await Isolate.run(() => _starredSongs(bytes, prefix))
        : _starredSongs(bytes, prefix);
    if (_closed) throw const MusicError('音乐服务已断开');
    if (request == _starsRequest && revision == starsRevision.value) {
      _stars
        ..clear()
        ..addEntries(songs.map((song) => MapEntry(song.id, true)));
      _allStarsKnown = true;
    }
    return songs;
  }

  static List<Track> _starredSongs(Uint8List bytes, String scope) {
    final rows = _rows(_decode(bytes)['starred2'], 'song');
    final songs = _songs(rows, scope, starred: true);
    if (rows.isNotEmpty && songs.isEmpty) {
      throw const MusicError('服务器返回的收藏歌曲格式不正确');
    }
    return songs;
  }

  Future<void> setStarred(Track song, bool value) =>
      _write('song:${song.id}', starsRevision, () async {
        await _api(value ? 'star' : 'unstar', {'id': _songId(song)});
        if (!_closed) _stars[song.id] = value;
      });

  String _songId(Track song) {
    if (!owns(song)) throw const MusicError('请先连接这首歌所属的音乐服务器');
    return song.id.substring(scope.length + 1);
  }

  // Never retry a write automatically: a timed-out add may have succeeded.
  Future<void> _write(
    String key,
    ValueNotifier<int> revision,
    Future<void> Function() action,
  ) async {
    if (_closed) throw const MusicError('音乐服务已断开');
    if (!_writes.add(key)) throw const MusicError('正在保存上一次修改，请稍候');
    try {
      await action();
      if (_closed) throw const MusicError('音乐服务已断开');
      revision.value++;
    } finally {
      _writes.remove(key);
    }
  }

  @override
  Future<List<ServerPlaylist>> playlists() async {
    // Omitting username gets the current user's visible lists without admin rights.
    final request = ++_listsRequest;
    final revision = playlistsRevision.value;
    final response = await _api('getPlaylists');
    final rows = _rows(response['playlists'], 'playlist');
    final lists = <ServerPlaylist>[];
    final seen = <String>{};
    final editable = <String>{};
    for (final row in rows.whereType<Map>()) {
      final id = _id(row['id']);
      final name = _text(row['name']);
      if (id == null || name == null || !seen.add(id)) continue;
      final count = int.tryParse('${row['songCount']}');
      final list = ServerPlaylist(
        id: id,
        name: name,
        owner: _text(row['owner']),
        songCount: count != null && count >= 0 ? count : null,
      );
      lists.add(list);
      if (list.owner == username && !_readOnly(row)) {
        _issued[list] = true;
        editable.add(id);
      }
    }
    if (rows.isNotEmpty && lists.isEmpty) {
      throw const MusicError('服务器返回的播放列表格式不正确');
    }
    if (!_closed &&
        request == _listsRequest &&
        revision == playlistsRevision.value) {
      _editable
        ..clear()
        ..addAll(editable);
    }
    return lists;
  }

  bool canEdit(ServerPlaylist list) =>
      !_closed && _issued[list] == true && _editable.contains(list.id);

  Future<void> createPlaylist(String name, {Track? song}) =>
      _write('create', playlistsRevision, () async {
        await _api('createPlaylist', {
          'name': _playlistName(name),
          if (song != null) 'songId': _songId(song),
        });
      });

  Future<void> _edit(ServerPlaylist list, Future<void> Function() action) =>
      _write('playlist:${list.id}', playlistsRevision, () async {
        if (!canEdit(list)) throw _notWritable;
        await action();
      });

  Future<void> renamePlaylist(ServerPlaylist list, String name) =>
      _edit(list, () async {
        await _api('updatePlaylist', {
          'playlistId': list.id,
          'name': _playlistName(name),
        });
      });

  Future<void> deletePlaylist(ServerPlaylist list) => _edit(list, () async {
    await _api('deletePlaylist', {'id': list.id});
    _editable.remove(list.id);
  });

  Future<void> addToPlaylist(ServerPlaylist list, Track song) =>
      _edit(list, () async {
        await _api('updatePlaylist', {
          'playlistId': list.id,
          'songIdToAdd': _songId(song),
        });
      });

  /// [index] refers to the unsorted, visible [original] list. Subsonic only
  /// accepts raw positions, so re-read and compare every occurrence before
  /// removing one. This is not an atomic compare-and-swap on the server.
  Future<void> removeFromPlaylist(
    ServerPlaylist list,
    List<Track> original,
    int index,
  ) => _edit(list, () async {
    if (index < 0 || index >= original.length || !owns(original[index])) {
      throw const MusicError('请选择此播放列表中的歌曲');
    }
    final snapshot = List<Track>.of(original);
    final fresh = await _readPlaylist(list.id, editor: username);
    if (!canEdit(list)) throw _notWritable;
    const stale = MusicError('服务器播放列表已变化，请刷新后重新选择');
    if (snapshot.length != fresh.length) throw stale;
    for (var i = 0; i < fresh.length; i++) {
      final a = snapshot[i];
      final b = fresh[i];
      if (a.key != b.key ||
          a.playlistIndex != b.playlistIndex ||
          a.playlistAddedAt != b.playlistAddedAt) {
        throw stale;
      }
    }
    await _api('updatePlaylist', {
      'playlistId': list.id,
      'songIndexToRemove': fresh[index].playlistIndex!.toString(),
    });
  });

  @override
  Future<List<Track>> playlistSongs(String id) => _readPlaylist(id);

  Future<List<Track>> _readPlaylist(String id, {String? editor}) async {
    final playlistId = _id(id);
    if (playlistId == null) throw const MusicError('无效的播放列表编号');
    final bytes = await _request('getPlaylist', {'id': playlistId});
    // getPlaylist has no pagination. Parse large lists off the UI thread
    // without capturing the session or returning the intermediate JSON tree.
    final prefix = scope;
    final result = bytes.length > 256 * 1024
        ? await Isolate.run(
            () => _playlistSongs(bytes, playlistId, prefix, editor),
          )
        : _playlistSongs(bytes, playlistId, prefix, editor);
    if (_closed) throw const MusicError('音乐服务已断开');
    return result;
  }

  static List<Track> _playlistSongs(
    Uint8List bytes,
    String id,
    String scope,
    String? editor,
  ) {
    final list = _decode(bytes)['playlist'];
    if (list is! Map || (list['id'] != null && _id(list['id']) != id)) {
      throw const MusicError('服务器未返回对应的播放列表');
    }
    if (editor != null &&
        (_readOnly(list) ||
            (list.containsKey('owner') && _text(list['owner']) != editor))) {
      throw _notWritable;
    }
    final rows = _rows(list, 'entry');
    if (rows.isEmpty && (int.tryParse('${list['songCount']}') ?? 0) > 0) {
      throw const MusicError('播放列表未返回曲目，请检查访问权限');
    }
    return _songs(rows, scope, keepRepeats: true);
  }

  static List _rows(Object? result, String field) {
    if (result is! Map) throw const MusicError('服务器未返回列表数据');
    // Empty collections can omit the child array in Subsonic JSON.
    final rows = result[field] ?? const [];
    if (rows is! List) throw const MusicError('服务器返回的列表格式不正确');
    return rows;
  }

  // Optional entry extension, not the standard "created" date of the media.
  // Only accept an unambiguous timestamp. DateTime.parse normalizes overflow
  // (e.g. February 30) instead of rejecting it.
  static final _timestamp = RegExp(
    r'^(\d{4})-(0[1-9]|1[0-2])-(\d{2})T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d'
    r'(?:\.\d{1,9})?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)$',
  );

  static DateTime? _parseDate(Object? value) {
    if (value is! String) return null;
    final match = _timestamp.firstMatch(value);
    if (match == null) return null;
    final year = int.parse(match[1]!);
    final month = int.parse(match[2]!);
    final day = int.parse(match[3]!);
    if (day < 1 || day > DateTime.utc(year, month + 1, 0).day) return null;
    return DateTime.tryParse(value);
  }

  static List<Track> _songs(
    List rows,
    String scope, {
    bool keepRepeats = false,
    bool starred = false,
  }) {
    final seen = <String>{};
    final songs = <Track>[];
    for (final (index, row) in rows.indexed) {
      if (row is! Map || row['isDir'] == true || row['isVideo'] == true) {
        continue;
      }
      final id = _id(row['id']);
      final title = _text(row['title']);
      if (id == null || title == null || (!keepRepeats && !seen.add(id))) {
        continue;
      }
      final seconds = num.tryParse(row['duration'].toString());
      songs.add(
        Track(
          id: '$scope:$id',
          source: MusicSource.subsonic,
          title: title,
          artist: _text(row['displayArtist']) ?? _text(row['artist']) ?? '未知歌手',
          album: _text(row['album']) ?? '',
          fileFormat: _text(row['suffix']),
          bitrateKbps: int.tryParse(row['bitRate'].toString()),
          trackNumber: positiveTrackNumber(row['track']),
          discNumber: positiveTrackNumber(row['discNumber']),
          starred:
              starred ||
              row['starred'] == true ||
              _parseDate(row['starred']) != null,
          playlistIndex: keepRepeats ? index : null,
          playlistAddedAt: keepRepeats
              ? _parseDate(row['playlistAddedAt'])
              : null,
          duration: seconds != null && seconds > 0 && seconds <= 86400
              ? trackDuration(seconds * 1000)
              : null,
          artworkId: _id(row['coverArt']),
        ),
      );
    }
    return songs;
  }

  @override
  bool owns(Track track) =>
      !_closed &&
      track.source == MusicSource.subsonic &&
      track.id.startsWith('$scope:') &&
      _id(track.id.substring(scope.length + 1)) != null;

  @override
  Future<Playable> resolve(Track track) async {
    return (
      uri: _url('stream', {'id': _songId(track)}),
      duration: track.duration,
    );
  }

  @override
  Future<Uint8List?> artwork(Track track) async {
    final id = _id(track.artworkId);
    if (id == null || !owns(track)) return null;
    return _request('getCoverArt', {'id': id, 'size': '600'});
  }

  @override
  Future<String?> lyrics(Track track) async {
    if (!owns(track)) return null;
    final response = await _api('getLyrics', {
      'artist': track.artist,
      'title': track.title,
    });
    final lyrics = response['lyrics'];
    final value = lyrics is Map ? _text(lyrics['value']) : null;
    if (value == null || _urlPrefix.hasMatch(value)) return null;
    return value;
  }

  Future<Map> _api(
    String method, [
    Map<String, String> params = const {},
  ]) async {
    return _decode(await _request(method, params));
  }

  static Map _decode(Uint8List bytes) {
    Object? body;
    try {
      body = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const MusicError('未收到 Subsonic 数据，请检查服务器地址是否正确');
    }
    final data = body is Map ? body['subsonic-response'] : null;
    if (data is! Map) throw const MusicError('该地址不是可识别的 Subsonic 服务');
    if (data['status'] == 'ok') return data;
    final error = data['error'];
    final code = error is Map ? error['code'] : null;
    throw MusicError(switch ('$code') {
      '20' || '30' => '服务器与客户端的 Subsonic 协议版本不兼容',
      '40' => '用户名或密码不正确',
      '41' => '该账号不支持 Subsonic 令牌认证',
      '50' => '该账号没有执行此操作的权限',
      '70' => '服务器中未找到该资源',
      _ => '服务器未能完成请求，请检查服务和账号',
    });
  }

  // A lost write response does not tell us whether the server applied it.
  // Do not suggest replaying a potentially non-idempotent playlist edit.
  MusicError _transportError(String method, String message) => switch (method) {
    'star' ||
    'unstar' ||
    'createPlaylist' ||
    'updatePlaylist' ||
    'deletePlaylist' => const MusicError('连接中断，服务器可能已保存修改，请先刷新确认'),
    _ => MusicError(message),
  };

  Future<Uint8List> _request(String method, Map<String, String> params) async {
    if (_closed) throw const MusicError('音乐服务已断开');
    final client = _client();
    _pending.add(client);
    try {
      final bytes = await _read(
        client,
        _url(method, params),
        method,
      ).timeout(timeout);
      if (_closed) throw const MusicError('音乐服务已断开');
      return bytes;
    } on MusicError {
      rethrow;
    } on TimeoutException {
      throw _transportError(method, '连接服务器超时，请重试');
    } on HandshakeException {
      throw const MusicError('无法验证服务器的 HTTPS 证书');
    } on Exception {
      // Transport errors may include a complete signed request URI.
      throw _transportError(method, '无法连接音乐服务器，请检查地址、网络和证书');
    } finally {
      if (_pending.remove(client)) client.close();
    }
  }

  Future<Uint8List> _read(http.Client client, Uri uri, String method) async {
    final request = http.Request('GET', uri)..followRedirects = false;
    final response = await client.send(request);
    final status = response.statusCode;
    if (status != 200) {
      throw MusicError(switch (status) {
        401 || 403 => '服务器拒绝访问，请检查账号和密码',
        404 => '找不到 Subsonic 接口，请核对服务器路径',
        >= 300 && < 400 => '服务器要求跳转，请直接填写最终的 HTTPS 地址',
        _ => '音乐服务器请求失败（$status）',
      });
    }
    final mime = response.headers['content-type']
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    if (method == 'getCoverArt' &&
        mime != null &&
        !mime.startsWith('image/') &&
        mime != 'application/octet-stream') {
      throw const MusicError('服务器未返回有效的封面');
    }
    final limit = switch (method) {
      'getPlaylist' ||
      'getStarred2' ||
      'getArtists' ||
      'getAlbum' => 16 * 1024 * 1024,
      'getPlaylists' || 'getAlbumList2' || 'getArtist' => 4 * 1024 * 1024,
      'getCoverArt' => 2 * 1024 * 1024,
      _ => 1024 * 1024,
    };
    const tooLarge = MusicError('服务器响应过大，未加载');
    if ((response.contentLength ?? 0) > limit) throw tooLarge;
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > limit) throw tooLarge;
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }
}

final _urlPrefix = RegExp(r'^(?:[A-Za-z][A-Za-z0-9+.-]*:)?//');
final _control = RegExp(r'[\x00-\x1f\x7f-\x9f]');

const _notWritable = MusicError('只能编辑当前账号拥有的可写播放列表');

bool _readOnly(Map row) => switch (row['readonly'] ?? row['readOnly']) {
  null || false || 0 || 'false' || '0' => false,
  _ => true,
};

String _playlistName(String value) {
  final name = value.trim();
  if (name.isEmpty || name.runes.length > 128 || _control.hasMatch(name)) {
    throw const MusicError('请输入 1 到 128 个字符的播放列表名称');
  }
  return name;
}

String? _text(Object? value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;

String? _id(Object? value) {
  final id = value is int ? value.toString() : _text(value);
  if (id == null ||
      _urlPrefix.hasMatch(id) ||
      _control.hasMatch('$value') ||
      utf8.encode(id).length > 512) {
    return null;
  }
  return id;
}
