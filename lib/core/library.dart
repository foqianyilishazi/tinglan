import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'native.dart';
import 'playlist_order.dart';
import 'resume.dart';
import 'service.dart';
import 'track.dart';

const audioExtensions = [
  'mp3',
  'm4a',
  'flac',
  'wav',
  'aac',
  'ogg',
  'opus',
  'aiff',
];
typedef ImportResult = ({int added, int duplicates, int failed});

class Playlist {
  const Playlist({required this.id, required this.name, required this.count});
  final int id;
  final String name;
  final int count;
}

/// Stores metadata and app-owned files locally. No account or sync state exists.
class Library extends ChangeNotifier {
  Library.open(Directory home)
    : _media = Directory(p.join(home.path, 'music')),
      _cache = Directory(p.join(home.path, 'cache')),
      _db = sqlite3.open(p.join(home.path, 'library.sqlite')) {
    _db.execute('PRAGMA foreign_keys=ON');
    _media.createSync(recursive: true);
    _cache.createSync(recursive: true);
    _db.execute('''CREATE TABLE IF NOT EXISTS tracks(
      id TEXT PRIMARY KEY, title TEXT NOT NULL, artist TEXT NOT NULL,
      album TEXT, durationMs INTEGER, favorite INTEGER NOT NULL DEFAULT 0,
      played INTEGER NOT NULL DEFAULT 0)''');
    _db.execute('''CREATE TABLE IF NOT EXISTS cached_tracks(
      source TEXT NOT NULL, id TEXT NOT NULL, title TEXT NOT NULL,
      artist TEXT NOT NULL, album TEXT, durationMs INTEGER, path TEXT NOT NULL,
      PRIMARY KEY(source, id))''');
    _db.execute('''CREATE TABLE IF NOT EXISTS online_tracks(
      source TEXT NOT NULL, id TEXT NOT NULL, title TEXT NOT NULL,
      artist TEXT NOT NULL, album TEXT, durationMs INTEGER,
      artworkId TEXT, lyricId TEXT, PRIMARY KEY(source, id))''');
    // Keep legacy tables intact, including older clients' positional INSERTs.
    // A download and its online entry share the same album position.
    _db.execute('''CREATE TABLE IF NOT EXISTS track_numbers(
      source TEXT NOT NULL, id TEXT NOT NULL, trackNumber INTEGER,
      discNumber INTEGER, PRIMARY KEY(source, id))''');
    _db.execute('''INSERT OR IGNORE INTO online_tracks
      (source,id,title,artist,album,durationMs)
      SELECT source,id,title,artist,album,durationMs FROM cached_tracks''');
    _db.execute('''CREATE TABLE IF NOT EXISTS lyrics(
      source TEXT NOT NULL, id TEXT NOT NULL, raw TEXT NOT NULL,
      PRIMARY KEY(source, id))''');
    _db.execute('''CREATE TABLE IF NOT EXISTS playlists(
      id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL)''');
    _db.execute('''CREATE TABLE IF NOT EXISTS playlist_tracks(
      playlistId INTEGER NOT NULL, source TEXT NOT NULL, trackId TEXT NOT NULL,
      position INTEGER NOT NULL, PRIMARY KEY(playlistId, source, trackId),
      FOREIGN KEY(playlistId) REFERENCES playlists(id) ON DELETE CASCADE)''');
    _db.execute(
      "CREATE TABLE IF NOT EXISTS settings(name TEXT PRIMARY KEY, value TEXT)",
    );
    _reload();
  }

  final Directory _media;
  final Directory _cache;
  final Database _db;
  final _favorites = <String>{};
  late List<Track> _tracks;
  late Map<String, Track> _byKey;
  late OfflineResume _resume;
  Track? _recent;
  bool _importing = false;
  final _downloads = <String, Future<void>>{};
  bool downloading(Track track) => _downloads.containsKey(track.key);
  final importProgress = ValueNotifier<double>(0);

  List<Track> get tracks => _tracks;
  Track? get recent => _recent;
  PlaybackBookmark? get bookmark => _resume.read();

  void savePlayback(
    List<Track> queue,
    int index,
    Duration position,
    RepeatMode repeat,
  ) => _resume.save(queue, index, position, repeat);

  void clearPlayback() {
    _resume.clear();
    notifyListeners();
  }

  bool get importing => _importing;
  bool favorite(Track track) => _favorites.contains(track.key);
  String get gateway =>
      (_db
              .select("SELECT value FROM settings WHERE name='gateway'")
              .firstOrNull?['value']
          as String?) ??
      '';
  set gateway(String value) {
    _db.execute("INSERT OR REPLACE INTO settings VALUES('gateway', ?)", [
      value,
    ]);
    notifyListeners();
  }

  String? _setting(String name) =>
      _db.select('SELECT value FROM settings WHERE name=?', [
            name,
          ]).firstOrNull?['value']
          as String?;

  ServiceKind? get lastService {
    final name = _setting('lastService');
    return ServiceKind.values.where((s) => s.name == name).firstOrNull ??
        (gateway.isNotEmpty ? ServiceKind.meting : null);
  }

  ServiceProfile? profileFor(ServiceKind kind) {
    final stored = _setting('service.${kind.name}');
    try {
      if (stored == null) {
        // Previous versions kept the JSON gateway as a plain address.
        return kind == ServiceKind.meting && gateway.isNotEmpty
            ? ServiceProfile(kind, gateway, compatible: true)
            : null;
      }
      final data = jsonDecode(stored);
      if (data is! Map || data['address'] is! String) return null;
      return ServiceProfile(
        kind,
        data['address'] as String,
        source: sourceFromName(data['source']),
        compatible: data['compatible'] == true,
      );
    } on FormatException {
      return null;
    } on MusicError {
      return null;
    }
  }

  void rememberService(ServiceProfile profile) {
    final kind = profile.kind;
    if (kind != ServiceKind.local) {
      _db.execute('INSERT OR REPLACE INTO settings VALUES(?,?)', [
        'service.${kind.name}',
        jsonEncode({
          'address': profile.address,
          'source': profile.source.name,
          'compatible': profile.compatible,
        }),
      ]);
    }
    _db.execute("INSERT OR REPLACE INTO settings VALUES('lastService',?)", [
      kind.name,
    ]);
  }

  void forgetService(ServiceKind kind) {
    _db.execute(
      "DELETE FROM settings WHERE name=? OR (name='lastService' AND value=?)",
      ['service.${kind.name}', kind.name],
    );
    if (kind == ServiceKind.meting) {
      _db.execute("DELETE FROM settings WHERE name='gateway'");
    }
  }

  void _reload() {
    _favorites.clear();
    _recent = null;
    var last = 0;
    final local = _db
        .select('''SELECT t.*, n.trackNumber, n.discNumber
          FROM tracks t LEFT JOIN track_numbers n ON n.id=t.id AND n.source='local'
          ORDER BY t.rowid DESC''')
        .map((row) {
          final file = _file(_media, row['id']);
          if (!file.existsSync()) return null;
          final track = Track.fromMap(
            row,
            source: MusicSource.local,
            path: file.path,
          );
          if (row['favorite'] == 1) _favorites.add(track.key);
          final played = row['played'] as int;
          if (played > last) {
            last = played;
            _recent = track;
          }
          return track;
        });
    final cached = _db
        .select('''SELECT c.*,o.artworkId,o.lyricId,n.trackNumber,n.discNumber
          FROM cached_tracks c LEFT JOIN online_tracks o USING(source,id)
          LEFT JOIN track_numbers n USING(source,id)
          ORDER BY c.rowid DESC''')
        .map((row) {
          final source = sourceFromName(row['source']);
          if (source == MusicSource.local) return null;
          final path = _existingCache('${source.name}:${row['id']}');
          if (path == null) return null;
          return Track.fromMap(row, source: source, path: path);
        })
        .whereType<Track>();
    _tracks = List.unmodifiable([...local.whereType<Track>(), ...cached]);
    _byKey = {for (final track in _tracks) track.key: track};
    _resume = OfflineResume(_db, _byKey);
  }

  Track? find(String key) {
    final offline = _byKey[key];
    if (offline != null) return offline;
    final split = key.indexOf(':');
    if (split < 1) return null;
    final row = _db
        .select(
          '''SELECT o.*,n.trackNumber,n.discNumber FROM online_tracks o
            LEFT JOIN track_numbers n USING(source,id) WHERE source=? AND id=?''',
          [key.substring(0, split), key.substring(split + 1)],
        )
        .firstOrNull;
    if (row == null) return null;
    final track = Track.fromMap(row, source: sourceFromName(row['source']));
    return Track.fromMap(row, source: track.source, path: cachedPath(track));
  }

  void _saveNumbers(MusicSource source, String id, int? track, int? disc) {
    if (track == null && disc == null) return;
    _db.execute(
      '''INSERT INTO track_numbers(source,id,trackNumber,discNumber) VALUES(?,?,?,?)
        ON CONFLICT(source,id) DO UPDATE SET
        trackNumber=COALESCE(excluded.trackNumber,track_numbers.trackNumber),
        discNumber=COALESCE(excluded.discNumber,track_numbers.discNumber)''',
      [source.name, id, track, disc],
    );
  }

  void _rememberOnline(Track track) {
    if (track.source == MusicSource.local) return;
    _db.execute(
      '''INSERT INTO online_tracks VALUES(?,?,?,?,?,?,?,?)
      ON CONFLICT(source,id) DO UPDATE SET title=excluded.title,
      artist=excluded.artist,album=excluded.album,durationMs=excluded.durationMs,
      artworkId=COALESCE(excluded.artworkId,online_tracks.artworkId),
      lyricId=COALESCE(excluded.lyricId,online_tracks.lyricId)''',
      [
        track.source.name,
        track.id,
        track.title,
        track.artist,
        track.album,
        track.duration?.inMilliseconds,
        track.artworkId,
        track.lyricId,
      ],
    );
    _saveNumbers(track.source, track.id, track.trackNumber, track.discNumber);
  }

  void markPlayed(Track track) {
    if (track.source != MusicSource.local || _recent?.key == track.key) return;
    _db.execute('UPDATE tracks SET played=? WHERE id=?', [
      DateTime.now().millisecondsSinceEpoch,
      track.id,
    ]);
    _recent = track;
    notifyListeners();
  }

  void toggleFavorite(Track track) {
    if (track.source != MusicSource.local) return;
    _db.execute('UPDATE tracks SET favorite=1-favorite WHERE id=?', [track.id]);
    if (!_favorites.add(track.key)) _favorites.remove(track.key);
    notifyListeners();
  }

  Future<ImportResult> importFiles(List<String> paths) async {
    if (paths.isEmpty) return (added: 0, duplicates: 0, failed: 0);
    if (_importing) throw const MusicError('正在导入，请稍等');
    _importing = true;
    importProgress.value = 0;
    final progress = ReceivePort();
    progress.listen(
      (count) => importProgress.value = (count as int) / paths.length,
    );
    notifyListeners();
    try {
      final copied = await _importInBackground(
        paths,
        _media.path,
        progress.sendPort,
      );
      var added = 0;
      _db.execute('BEGIN');
      try {
        for (final row in copied) {
          _db.execute(
            'INSERT OR IGNORE INTO tracks(id, title, artist, album, durationMs) VALUES(?,?,?,?,?)',
            [
              row['id'],
              row['title'],
              row['artist'],
              row['album'],
              row['durationMs'],
            ],
          );
          added += _db.updatedRows;
          // Importing a previously known file can fill in missing tags without
          // replacing its favorite, playback history or playlist references.
          _saveNumbers(
            MusicSource.local,
            row['id'],
            positiveTrackNumber(row['trackNumber']),
            positiveTrackNumber(row['discNumber']),
          );
        }
        _db.execute('COMMIT');
      } catch (_) {
        _db.execute('ROLLBACK');
        rethrow;
      }
      _reload();
      return (
        added: added,
        duplicates: copied.length - added,
        failed: paths.length - copied.length,
      );
    } finally {
      _importing = false;
      progress.close();
      notifyListeners();
    }
  }

  void cacheTrack(Track track, String path) {
    if (track.source == MusicSource.local) return;
    if (path != _existingCache(track.key)) {
      throw const MusicError('下载未完成，请重试');
    }
    _rememberOnline(track);
    _db.execute('INSERT OR REPLACE INTO cached_tracks VALUES(?,?,?,?,?,?,?)', [
      track.source.name,
      track.id,
      track.title,
      track.artist,
      track.album,
      track.duration?.inMilliseconds,
      '', // Legacy NOT NULL column; paths are now derived from the track key.
    ]);
    _reload();
    notifyListeners();
  }

  String _cachePath(String key) =>
      p.join(_cache.path, '${sha256.convert(utf8.encode(key))}.audio');

  String cachePath(Track track) => _cachePath(track.key);

  String? _existingCache(String key) {
    final path = _cachePath(key);
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    return type == FileSystemEntityType.file ? path : null;
  }

  String? cachedPath(Track track) {
    if (track.source == MusicSource.local) return null;
    final rows = _db.select(
      'SELECT 1 FROM cached_tracks WHERE source=? AND id=?',
      [track.source.name, track.id],
    );
    return rows.isEmpty ? null : _existingCache(track.key);
  }

  Future<void> downloadTrack(Track track, Future<void> Function(String) fetch) {
    if (track.source == MusicSource.local || cachedPath(track) != null) {
      return Future.value();
    }
    return _downloads[track.key] ??= Future<void>.microtask(() async {
      notifyListeners();
      try {
        final path = cachePath(track);
        await fetch(path);
        cacheTrack(track, path);
      } finally {
        _downloads.remove(track.key);
        notifyListeners();
      }
    });
  }

  int get cacheBytes {
    var total = 0;
    for (final track in _tracks) {
      if (track.source == MusicSource.local) continue;
      final path = _existingCache(track.key);
      if (path != null) total += File(path).lengthSync();
    }
    return total;
  }

  Future<void> removeCache(Track track) async {
    final path = cachedPath(track);
    if (path != null) {
      final file = File(path);
      if (await file.exists()) await file.delete();
    }
    _db.execute('DELETE FROM cached_tracks WHERE source=? AND id=?', [
      track.source.name,
      track.id,
    ]);
    _reload();
    notifyListeners();
  }

  String? lyric(String key) {
    final split = key.indexOf(':');
    if (split < 1) return null;
    return _db.select('SELECT raw FROM lyrics WHERE source=? AND id=?', [
          key.substring(0, split),
          key.substring(split + 1),
        ]).firstOrNull?['raw']
        as String?;
  }

  void saveLyric(Track track, String raw) {
    _db.execute('INSERT OR REPLACE INTO lyrics VALUES(?,?,?)', [
      track.source.name,
      track.id,
      raw,
    ]);
    notifyListeners();
  }

  List<Playlist> get playlists => _db
      .select(
        '''SELECT p.id, p.name, COUNT(pt.trackId) AS count FROM playlists p LEFT JOIN playlist_tracks pt ON pt.playlistId=p.id GROUP BY p.id ORDER BY p.id DESC''',
      )
      .map(
        (row) => Playlist(
          id: row['id'] as int,
          name: row['name'] as String,
          count: row['count'] as int,
        ),
      )
      .toList(growable: false);
  int createPlaylist(String name) {
    final clean = name.trim();
    if (clean.isEmpty) throw const MusicError('歌单名称不能为空');
    _db.execute('INSERT INTO playlists(name) VALUES(?)', [clean]);
    final id = _db.lastInsertRowId;
    notifyListeners();
    return id;
  }

  void renamePlaylist(int id, String name) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    _db.execute('UPDATE playlists SET name=? WHERE id=?', [clean, id]);
    notifyListeners();
  }

  void deletePlaylist(int id) {
    _db.execute('DELETE FROM playlist_tracks WHERE playlistId=?', [id]);
    _db.execute('DELETE FROM playlists WHERE id=?', [id]);
    _db.execute('DELETE FROM settings WHERE name=?', ['playlist.order.$id']);
    notifyListeners();
  }

  PlaylistOrder playlistOrder(int id) {
    final saved = _setting('playlist.order.$id');
    return PlaylistOrder.values.where((it) => it.name == saved).firstOrNull ??
        PlaylistOrder.original;
  }

  void setPlaylistOrder(int id, PlaylistOrder order) {
    _db.execute('INSERT OR REPLACE INTO settings VALUES(?,?)', [
      'playlist.order.$id',
      order.name,
    ]);
    notifyListeners();
  }

  List<Track> playlistTracks(int id) => _db
      .select(
        'SELECT source, trackId FROM playlist_tracks WHERE playlistId=? ORDER BY position',
        [id],
      )
      .map((row) => find('${row['source']}:${row['trackId']}'))
      .whereType<Track>()
      .toList(growable: false);
  void addToPlaylist(int id, Track track) {
    if (_db.select('SELECT id FROM playlists WHERE id=?', [id]).isEmpty) {
      throw const MusicError('歌单不存在，请重新选择');
    }
    _rememberOnline(track);
    final cached = _byKey[track.key];
    if (cached != null &&
        track.source != MusicSource.local &&
        ((track.trackNumber != null &&
                track.trackNumber != cached.trackNumber) ||
            (track.discNumber != null &&
                track.discNumber != cached.discNumber))) {
      _reload();
    }
    final count =
        _db.select(
              'SELECT COALESCE(MAX(position),-1)+1 AS c FROM playlist_tracks WHERE playlistId=?',
              [id],
            ).single['c']
            as int;
    _db.execute('INSERT OR IGNORE INTO playlist_tracks VALUES(?,?,?,?)', [
      id,
      track.source.name,
      track.id,
      count,
    ]);
    notifyListeners();
  }

  void removeFromPlaylist(int id, Track track) {
    _db.execute(
      'DELETE FROM playlist_tracks WHERE playlistId=? AND source=? AND trackId=?',
      [id, track.source.name, track.id],
    );
    notifyListeners();
  }

  void remove(Track track) {
    if (_importing) return;
    if (track.source != MusicSource.local) {
      removeCache(track);
      return;
    }
    final file = _file(_media, track.id);
    if (file.existsSync()) file.deleteSync();
    _db.execute('DELETE FROM tracks WHERE id=?', [track.id]);
    _db.execute('DELETE FROM track_numbers WHERE source=? AND id=?', [
      track.source.name,
      track.id,
    ]);
    _db.execute('DELETE FROM playlist_tracks WHERE source=? AND trackId=?', [
      track.source.name,
      track.id,
    ]);
    _reload();
    notifyListeners();
  }

  @override
  void dispose() {
    importProgress.dispose();
    _db.dispose();
    super.dispose();
  }
}

File _file(Directory dir, String id) {
  if (!RegExp(r'^[0-9a-f]{64}\.[a-z0-9]+$').hasMatch(id)) {
    throw const MusicError('无效的文件标识');
  }
  return File(p.join(dir.path, id));
}

Future<List<Map<String, dynamic>>> _importInBackground(
  List<String> paths,
  String folder,
  SendPort progress,
) => Isolate.run(() => _copyFiles(paths, folder, progress));
Future<List<Map<String, dynamic>>> _copyFiles(
  List<String> paths,
  String folder,
  SendPort progress,
) async {
  final media = Directory(folder);
  final temp = await media.createTemp('import-');
  final rows = <Map<String, dynamic>>[];
  try {
    var done = 0;
    for (final path in paths) {
      try {
        final suffix = p.extension(path).toLowerCase();
        if (suffix.isEmpty || !audioExtensions.contains(suffix.substring(1))) {
          continue;
        }
        final copy = await File(path).copy(p.join(temp.path, 'sample$suffix'));
        final data = nativeRequest({
          'op': 'metadata',
          'path': copy.path,
          'name': p.basenameWithoutExtension(path),
        });
        if (data is! Map<String, dynamic>) continue;
        final digest = await sha256.bind(copy.openRead()).first;
        final id = '$digest$suffix';
        final destination = _file(media, id);
        if (!await destination.exists()) await copy.rename(destination.path);
        rows.add({...data, 'id': id});
      } on FileSystemException {
        continue;
      } finally {
        progress.send(++done);
      }
    }
  } finally {
    await temp.delete(recursive: true);
  }
  return rows;
}
