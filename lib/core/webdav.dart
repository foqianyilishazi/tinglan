import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import 'music_server.dart';
import 'track.dart';

typedef WebDavListing = ({
  List<({String name, Uri uri})> folders,
  List<ServerPlaylist> playlists,
  List<Track> songs,
});

const _properties =
    '<?xml version="1.0" encoding="utf-8"?>'
    '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/>'
    '</d:prop></d:propfind>';
const _invalidListing = MusicError('未收到有效的 WebDAV 目录，请检查音乐目录地址');
const _outside = MusicError('该路径不属于当前 WebDAV 音乐目录');
const _indexLimit = MusicError('WebDAV 曲库过大或目录过深，请选择更小的音乐目录');
const _maxIndexDepth = 64;
const _maxIndexFolders = 10000;
const _maxIndexSongs = 100000;
const _maxIndexPath = 4096;
const _indexBatchSize = 100;
const _audio = {
  'mp3',
  'flac',
  'm4a',
  'aac',
  'wav',
  'ogg',
  'opus',
  'aif',
  'aiff',
};
const _images = ['jpg', 'jpeg', 'png', 'webp'];
const _playlists = {'m3u', 'm3u8'};
final _control = RegExp(r'[\x00-\x1f\x7f-\x9f]');
final _escaped = RegExp(r'(?:%[0-9a-fA-F]{2})+');
final _parentSegment = RegExp(r'(?:^|/)(?:\.|%2[eE]){2}(?:/|$)');
final _ok = RegExp(r'^HTTP/\d+(?:\.\d+)?\s+(2\d\d)(?:\s|$)');
final _nextPage = RegExp(r'\brel\s*=\s*"?next\b', caseSensitive: false);

/// All navigation, including an explicit index sync, reads just one level
/// per request. Never send Depth: infinity to a NAS.
class WebDavClient extends MusicServer implements IndexableServer {
  WebDavClient({
    required Uri base,
    required String username,
    required String password,
    http.Client Function()? client,
  }) : base = _directory(base),
       _http = ServerHttp(base, client: client) {
    final user = username.trim();
    if (user.isEmpty != password.isEmpty ||
        user.contains(':') ||
        _control.hasMatch(user) ||
        _control.hasMatch(password)) {
      throw const MusicError('请填写 WebDAV 用户名和密码，匿名访问请同时留空');
    }
    _scope = serverScope(this.base, user);
    _headers = user.isEmpty
        ? const {}
        : Map.unmodifiable({
            'Authorization':
                'Basic ${base64Encode(utf8.encode('$user:$password'))}',
          });
  }

  final Uri base;
  final ServerHttp _http;
  late final String _scope;
  @override
  MusicSource get source => MusicSource.webdav;
  @override
  bool get closed => _http.closed;
  @override
  String get accountScope => _scope;
  late final Map<String, String> _headers;
  WebDavListing? _initial;

  @override
  void close() {
    _initial = null;
    _http.close();
  }

  @override
  Future<void> ping() async {
    _initial = await _list(base);
  }

  /// The first visit reuses the authenticated PROPFIND made during ping.
  Future<WebDavListing> browse([Uri? folder]) async {
    final target = folder == null ? base : _directory(folder);
    if (target.origin != base.origin || !target.path.startsWith(base.path)) {
      throw _outside;
    }
    if (target == base && _initial != null) {
      final result = _initial!;
      _initial = null;
      return result;
    }
    return _list(target);
  }

  Future<WebDavListing> _list(Uri folder, {bool indexing = false}) async {
    final request = http.Request('PROPFIND', folder)
      ..headers.addAll(_headers)
      ..headers.addAll({
        'Depth': '1',
        'Content-Type': 'application/xml; charset=utf-8',
      })
      ..body = _properties;
    final response = await _http.send(request, ok: const {200, 207});
    final data = response.bodyBytes;
    if (indexing) {
      final headers = response.headers;
      final length = headers['content-length'];
      // The HTTP client may have decompressed an encoded body already.
      if (headers.containsKey('content-range') ||
          _nextPage.hasMatch(headers['link'] ?? '') ||
          (length != null &&
              (headers['content-encoding'] ?? 'identity').toLowerCase() ==
                  'identity' &&
              int.tryParse(length) != data.length)) {
        throw _invalidListing;
      }
    }
    final root = base;
    final scope = _scope;
    // Large XML trees can stall the UI for many frames. Keep credentials
    // and the HTTP client out of the worker isolate.
    if (data.length > 96 * 1024) {
      return Isolate.run(() => _parse(data, root, folder, scope, indexing));
    }
    return _parse(data, root, folder, scope, indexing);
  }

  // Unlike interactive search, a successful return authorizes ServerIndex
  // to remove missing songs. Never reuse ping's snapshot, skip a failed
  // directory or treat a limit as the end of the library.
  @override
  Future<void> scanIndex({
    required bool Function() cancelled,
    required void Function(List<Track> songs) onBatch,
  }) async {
    final clock = Stopwatch()..start();
    bool stopped() {
      if (cancelled()) return true;
      if (closed) throw const MusicError('音乐服务已断开');
      if (clock.elapsed >= const Duration(minutes: 30)) throw _indexLimit;
      return false;
    }

    final pending = [base];
    final seen = {base};
    final rootDepth = _parts(base).length;
    var count = 0;
    for (var i = 0; i < pending.length; i++) {
      if (stopped()) return;
      final listing = await _list(pending[i], indexing: true);
      if (stopped()) return;
      for (final folder in listing.folders) {
        if (!seen.add(folder.uri)) continue;
        if (seen.length > _maxIndexFolders ||
            folder.uri.path.length > _maxIndexPath ||
            _parts(folder.uri).length - rootDepth > _maxIndexDepth) {
          throw _indexLimit;
        }
        pending.add(folder.uri);
      }
      // Each canonical directory is read once and _parse deduplicates its
      // direct children, so we don't have to keep every song ID in memory.
      final songs = listing.songs;
      count += songs.length;
      if (count > _maxIndexSongs) throw _indexLimit;
      for (var start = 0; start < songs.length; start += _indexBatchSize) {
        onBatch(songs.skip(start).take(_indexBatchSize).toList());
        // Let cancellation and connection changes run even in huge folders.
        await Future<void>.delayed(Duration.zero);
        if (stopped()) return;
      }
    }
  }

  @override
  Future<List<Track>> randomSongs() async {
    final songs = await _scan('');
    songs.shuffle();
    return songs.take(30).toList();
  }

  @override
  Future<List<Track>> search(String keyword) async {
    final query = keyword.trim().toLowerCase();
    return query.isEmpty ? <Track>[] : _scan(query);
  }

  // WebDAV does not guarantee support for server-side SEARCH. Scan a
  // bounded breadth-first prefix; deeper directories remain browsable.
  Future<List<Track>> _scan(String query) async {
    const budget = 24;
    final pending = [base];
    final matches = <Track>[];
    final clock = Stopwatch()..start();
    MusicError? skipped;
    for (var i = 0; i < pending.length && clock.elapsed.inSeconds < 15; i++) {
      WebDavListing listing;
      try {
        listing = await browse(pending[i]);
      } on MusicError catch (error) {
        if (i == 0 || _http.closed) rethrow;
        skipped ??= error;
        continue;
      }
      for (final song in listing.songs) {
        if (query.isEmpty ||
            [
              song.artist,
              song.title,
              song.album,
            ].any((s) => s.toLowerCase().contains(query))) {
          matches.add(song);
          if (matches.length == 100) return matches;
        }
      }
      pending.addAll(
        listing.folders.take(budget - pending.length).map((f) => f.uri),
      );
    }
    if (matches.isEmpty && skipped != null) throw skipped;
    return matches;
  }

  // Track and playlist IDs store only the scoped, escaped path relative to the chosen
  // directory. Re-validate every segment even when restoring from SQLite.
  Uri? _file(String id, Set<String> extensions) {
    if (_http.closed || !id.startsWith('$_scope:')) return null;
    try {
      final path = id.substring(_scope.length + 1);
      final parts = path.split('/').map(Uri.decodeComponent).toList();
      if (!parts.every(_validName) || !extensions.contains(_ext(parts.last))) {
        return null;
      }
      return base.replace(pathSegments: [..._parts(base), ...parts]);
    } on FormatException {
      return null;
    } on ArgumentError {
      // Uri.decodeComponent rejects incomplete or invalid percent escapes.
      return null;
    }
  }

  Uri? _uri(Track track) =>
      track.source == MusicSource.webdav ? _file(track.id, _audio) : null;

  /// Read only the selected M3U file. Never follow its entries as URLs,
  /// recurse into playlists or send credentials to a referenced server.
  Future<List<Track>> playlistSongs(String id) async {
    final file = _file(id, _playlists);
    if (file == null) throw _outside;
    final response = await _http.send(
      http.Request('GET', file)..headers.addAll(_headers),
      limit: 1024 * 1024,
    );
    final root = _parts(base);
    final folder = _parts(file).skip(root.length).toList()..removeLast();
    final scope = _scope;
    final bytes = response.bodyBytes;
    final album = root.lastOrNull ?? '';
    final tracks = bytes.length > 96 * 1024
        ? await Isolate.run(() => _parsePlaylist(bytes, folder, scope, album))
        : _parsePlaylist(bytes, folder, scope, album);
    if (_http.closed) throw const MusicError('音乐服务已断开');
    return tracks;
  }

  @override
  bool owns(Track track) => _uri(track) != null;

  @override
  Future<Playable> resolve(Track track) async {
    final uri = _uri(track);
    if (uri == null) throw _outside;
    return (uri: uri, duration: track.duration);
  }

  @override
  Map<String, String> streamHeaders(Track track) {
    if (!owns(track)) throw _outside;
    return _headers;
  }

  Future<http.Response?> _sidecar(Track track, String? name, bool image) async {
    final file = _uri(track);
    if (file == null) return null;
    if (!image) {
      // Older index entries can lack a sidecar ID. Only derive the sibling
      // from the verified file, never from a display title or remote URL.
      final audio = file.pathSegments.last;
      final sibling = '${audio.substring(0, audio.lastIndexOf('.'))}.lrc';
      name ??= sibling;
      if (name.toLowerCase() != sibling.toLowerCase()) return null;
    }
    if (name == null || !_validName(name)) return null;
    if (image && !_images.contains(_ext(name))) return null;
    final parts = file.pathSegments.toList()..last = name;
    final request = http.Request('GET', file.replace(pathSegments: parts))
      ..headers.addAll(_headers);
    final response = await _http.send(
      request,
      ok: const {200, 404},
      limit: image ? 2097152 : 256 * 1024,
    );
    if (response.statusCode == 404 || response.bodyBytes.isEmpty) return null;
    final mime = response.headers['content-type']
        ?.split(';')
        .first
        .toLowerCase();
    if (mime == 'text/html' ||
        (image &&
            mime != null &&
            mime != 'application/octet-stream' &&
            !mime.startsWith('image/'))) {
      return null;
    }
    return response;
  }

  @override
  Future<Uint8List?> artwork(Track track) async =>
      (await _sidecar(track, track.artworkId, true))?.bodyBytes;

  @override
  Future<String?> lyrics(Track track) async {
    final response = await _sidecar(track, track.lyricId, false);
    if (response == null) return null;
    try {
      final text = utf8.decode(response.bodyBytes).trim();
      return text.isEmpty || text.startsWith('<') ? null : text;
    } on FormatException {
      throw const MusicError('请使用 UTF-8 编码的 LRC 歌词');
    }
  }
}

String _ext(String name) {
  final dot = name.lastIndexOf('.');
  return dot <= 0 ? '' : name.substring(dot + 1).toLowerCase();
}

String _fileId(String scope, Iterable<String> path) =>
    '$scope:${path.map(Uri.encodeComponent).join('/')}';

Track _track(
  String id,
  String stem,
  List<String> folders, {
  String rootAlbum = '',
  String? art,
  String? lrc,
}) {
  final split = stem.indexOf(' - ');
  final artist = folders.length >= 2 ? folders[folders.length - 2] : '未知歌手';
  return Track(
    source: MusicSource.webdav,
    id: id,
    fileFormat: _ext(id),
    title: split > 0 ? stem.substring(split + 3).trim() : stem,
    artist: split > 0 ? stem.substring(0, split).trim() : artist,
    album: folders.lastOrNull ?? rootAlbum,
    artworkId: art,
    lyricId: lrc,
  );
}

List<Track> _parsePlaylist(
  Uint8List bytes,
  List<String> folder,
  String scope,
  String album,
) {
  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    throw const MusicError('请使用 UTF-8 编码的 M3U 播放列表');
  }
  if (text.trimLeft().startsWith('<') || text.contains('\x00')) {
    throw const MusicError('未收到有效的 M3U 播放列表');
  }
  final songs = <Track>[];
  for (final line in const LineSplitter().convert(text)) {
    final value = line.trim();
    if (value.isEmpty || value.startsWith('#') || value.length > 4096) continue;
    final path = _relativePath(folder, value);
    if (path == null || !_audio.contains(_ext(path.last))) continue;
    final id = _fileId(scope, path);
    final name = path.removeLast();
    final stem = name.substring(0, name.lastIndexOf('.'));
    songs.add(_track(id, stem, path, rootAlbum: album));
    if (songs.length > 20000) throw const MusicError('M3U 播放列表过大，请拆分后重试');
  }
  return songs;
}

// Resolve dot segments ourselves: Uri.resolve would silently clamp "../"
// at the host root rather than rejecting escapes from the selected folder.
List<String>? _relativePath(List<String> folder, String value) {
  final path = [...folder];
  for (final part in value.replaceAll('\\', '/').split('/')) {
    if (part == '.') continue;
    if (part == '..') {
      if (path.isEmpty) return null;
      path.removeLast();
      continue;
    }
    try {
      // M3U may mix literal Unicode filenames and UTF-8 percent escapes.
      final name = part.replaceAllMapped(
        _escaped,
        (match) => Uri.decodeComponent(match[0]!),
      );
      if (!_validName(name) || name.contains(':') || name.contains('?')) {
        return null;
      }
      path.add(name);
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }
  return path.isEmpty ? null : path;
}

bool _validName(String s) =>
    s.isNotEmpty &&
    s != '.' &&
    s != '..' &&
    !s.contains('/') &&
    !s.contains('\\') &&
    !_control.hasMatch(s) &&
    !_escaped.hasMatch(s);

List<String> _parts(Uri uri) {
  final parts = uri.pathSegments.toList();
  if (parts.lastOrNull == '') parts.removeLast();
  return parts;
}

Uri _directory(Uri uri) {
  if (!safeServerUri(uri) || uri.hasQuery) throw _outside;
  try {
    final segments = _parts(uri);
    if (!segments.every(_validName)) throw _outside;
    return uri.replace(pathSegments: [...segments, '']);
  } on FormatException {
    throw _outside;
  }
}

XmlElement? _child(XmlElement el, String name) =>
    el.getElement(name, namespace: 'DAV:');

WebDavListing _parse(
  Uint8List data,
  Uri root,
  Uri folder,
  String scope,
  bool indexing,
) {
  XmlElement multi;
  try {
    final text = utf8.decode(data);
    if (text.contains('<!DOCTYPE')) throw _invalidListing;
    multi = XmlDocument.parse(text).rootElement;
  } on XmlException {
    throw _invalidListing;
  } on FormatException {
    throw _invalidListing;
  }
  if (multi.name.local != 'multistatus' || multi.name.namespaceUri != 'DAV:') {
    throw _invalidListing;
  }
  if (indexing &&
      multi.childElements.any(
        (e) =>
            e.name.namespaceUri == 'DAV:' &&
            !const {
              'response',
              'responsedescription',
              'sync-token',
            }.contains(e.name.local),
      )) {
    throw _invalidListing;
  }
  final parent = _parts(folder);
  final files = <String>{};
  final folders = <String, Uri>{};
  var collection = false;
  for (final row in multi.findElements('response', namespace: 'DAV:')) {
    // A 207 can contain individual failures, including 507 for a partial
    // listing. Browsing can show the rest, but a sync must not commit it.
    if (indexing &&
        (_child(row, 'status') != null ||
            _child(row, 'error') != null ||
            row.findElements('href', namespace: 'DAV:').length != 1)) {
      throw _invalidListing;
    }
    final href = _child(row, 'href')?.innerText.trim();
    if (href == null || href.isEmpty) {
      if (indexing) throw _invalidListing;
      continue;
    }
    // Reject parent references before Uri.resolve can normalize them away.
    if (href.contains('\\') ||
        _parentSegment.hasMatch(href) ||
        _control.hasMatch(href)) {
      continue;
    }
    List<String> parts;
    try {
      final uri = folder.resolve(href);
      if (!safeServerUri(uri) || uri.origin != root.origin || uri.hasQuery) {
        continue;
      }
      if (indexing && uri.path.length > _maxIndexPath) throw _indexLimit;
      parts = _parts(uri);
    } on FormatException {
      continue;
    }
    // Only accept the collection itself or a direct child; never trust
    // href as a destination for a subsequent authenticated request.
    if (parts.length < parent.length ||
        parts.length > parent.length + 1 ||
        !parts.every(_validName) ||
        parent.asMap().entries.any((e) => e.value != parts[e.key])) {
      continue;
    }
    final self = parts.length == parent.length;
    XmlElement? resource;
    for (final stat in row.findElements('propstat', namespace: 'DAV:')) {
      final status = _child(stat, 'status')?.innerText.trim() ?? '';
      final success = _ok.firstMatch(status);
      if (indexing && (success?[1] != '200' || _child(stat, 'error') != null)) {
        throw _invalidListing;
      }
      if (success == null) continue;
      final prop = _child(stat, 'prop');
      if (prop != null) resource ??= _child(prop, 'resourcetype');
    }
    if (resource == null) {
      if (self || indexing) throw _invalidListing;
      continue;
    }
    final directory = _child(resource, 'collection') != null;
    if (self) {
      if (!directory) throw const MusicError('请填写 WebDAV 音乐目录，而不是文件地址');
      collection = true;
      continue;
    }
    final name = parts.last;
    if (name.startsWith('.')) continue;
    if (directory) {
      if (indexing && files.contains(name)) throw _invalidListing;
      folders[name] = root.replace(pathSegments: [...parts, '']);
    } else {
      if (indexing && (folders.containsKey(name) || href.endsWith('/'))) {
        throw _invalidListing;
      }
      files.add(name);
    }
  }
  if (!collection && files.isEmpty && folders.isEmpty) throw _invalidListing;
  final lookup = {for (final file in files) file.toLowerCase(): file};
  String? cover(String base) {
    for (final ext in _images) {
      final found = lookup['$base.$ext'];
      if (found != null) return found;
    }
    return null;
  }

  final art = cover('cover') ?? cover('folder');
  final relative = parent.skip(_parts(root).length).toList();
  final songs = <Track>[];
  final playlists = <ServerPlaylist>[];
  for (final name in files.toList()..sort()) {
    final ext = _ext(name);
    if (!_audio.contains(ext) && !_playlists.contains(ext)) continue;
    final stem = name.substring(0, name.lastIndexOf('.'));
    final id = _fileId(scope, [...relative, name]);
    if (_playlists.contains(ext)) {
      playlists.add(ServerPlaylist(id: id, name: stem));
      continue;
    }
    songs.add(
      _track(
        id,
        stem,
        relative,
        rootAlbum: indexing ? '' : parent.lastOrNull ?? '',
        art: cover(stem.toLowerCase()) ?? art,
        lrc: lookup['${stem.toLowerCase()}.lrc'],
      ),
    );
  }
  return (
    folders: [
      for (final name in folders.keys.toList()..sort())
        (name: name, uri: folders[name]!),
    ],
    playlists: playlists,
    songs: songs,
  );
}
