import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'artwork_cache.dart';
import 'downloads.dart';
import 'gateway.dart';
import 'music_server.dart';
import 'play_counts.dart';
import 'online_history.dart';
import 'native.dart';
import 'playlist_order.dart';
import 'resume.dart';
import 'service.dart';
import 'server_index.dart';
import 'track.dart';

part 'private_collection.dart';
part 'library_backup.dart';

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

/// Stores local tracks, app-owned files and optional account-scoped metadata.
class Library extends ChangeNotifier {
  Library.open(Directory home)
    : artworkCache = ArtworkCache(home),
      _media = Directory(p.join(home.path, 'music')),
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
    // Promote legacy local timestamps in chronological order. A single
    // sequence keeps cached and local replays ordered even in the same ms.
    _db.execute('''CREATE TABLE IF NOT EXISTS recent_plays(
      position INTEGER PRIMARY KEY, trackKey TEXT NOT NULL UNIQUE);
      INSERT OR IGNORE INTO recent_plays(trackKey)
        SELECT 'local:' || id FROM tracks WHERE played>0 ORDER BY played,rowid;
      CREATE TRIGGER IF NOT EXISTS forget_local_play AFTER DELETE ON tracks
        BEGIN DELETE FROM recent_plays WHERE trackKey='local:' || OLD.id; END;
      CREATE TRIGGER IF NOT EXISTS forget_cached_play AFTER DELETE ON cached_tracks
        BEGIN DELETE FROM recent_plays WHERE trackKey=OLD.source || ':' || OLD.id; END;
    ''');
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
    _db.execute('''CREATE TABLE IF NOT EXISTS service_scopes(
        scope TEXT PRIMARY KEY, profile TEXT NOT NULL)''');
    PlayCounts.init(_db);
    _reload();
  }

  final ArtworkCache artworkCache;
  OnlineHistory openHistory(String scope, bool Function(Track) owns) =>
      OnlineHistory(_db, scope, owns, notifyListeners);

  PrivateCollection collection(Gateway gateway, ServiceProfile? service) =>
      PrivateCollection._(this, gateway, service);

  ({List<Track> frequent, List<Track> unplayed}) personalized(
    Gateway gateway,
    ServiceProfile? service, {
    int limit = 12,
  }) {
    final view = collection(gateway, service);
    return (
      frequent: view.select(
        const SongRule(state: PlayFilter.frequent),
        limit: limit,
      ),
      unplayed: view.select(
        const SongRule(state: PlayFilter.unplayed),
        limit: limit,
      ),
    );
  }

  final Directory _media;
  final Directory _cache;
  final Database _db;
  ServerIndex? _serverIndex;
  ServerIndex get serverIndex => _serverIndex ??= ServerIndex(_db);
  final _favorites = <String>{};
  late List<Track> _tracks;
  late Map<String, Track> _byKey;
  late QueueResume _resume;
  late List<Track> _recentTracks;
  bool _importing = false;
  bool _disposed = false;
  final _downloads = <String, Future<void>>{};
  final _downloadTokens = <String, DownloadToken>{};
  final _downloadTasks = <String, DownloadTask>{};
  bool downloading(Track track) => _downloads.containsKey(track.key);
  List<DownloadTask> get downloadTasks =>
      List.unmodifiable(_downloadTasks.values);
  int get activeDownloadCount => _downloads.length;
  final importProgress = ValueNotifier<double>(0);
  final downloadProgress = ValueNotifier<int>(0);

  List<Track> get tracks => _tracks;
  List<Track> get cachedTracks => _tracks
      .where((t) => t.source != MusicSource.local)
      .toList(growable: false);
  Track? get recent => _recentTracks.firstOrNull;
  List<Track> get recentTracks => _recentTracks;
  PlaybackBookmark? get bookmark => _resume.read();

  void savePlayback(
    List<Track> queue,
    int index,
    Duration position,
    RepeatMode repeat, {
    ShuffleSnapshot? shuffle,
  }) => _resume.save(queue, index, position, repeat, shuffle: shuffle);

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

  String? _setting(String name) {
    final row = _db.select('SELECT value FROM settings WHERE name=?', [
      name,
    ]).firstOrNull;
    if (row == null) return null;
    // Invalid values must not be mistaken for a missing legacy setting.
    final value = row['value'];
    return value is String ? value : '';
  }

  String? readPreference(String key) => _setting('pref.$key');

  void writePreference(String key, String? value) {
    if (value == null || value.isEmpty) {
      _db.execute('DELETE FROM settings WHERE name=?', ['pref.$key']);
    } else {
      _db.execute('INSERT OR REPLACE INTO settings VALUES(?,?)', [
        'pref.$key',
        value,
      ]);
    }
  }

  ServiceKind? get lastService {
    final name = _setting('lastService');
    return ServiceKind.values.where((s) => s.name == name).firstOrNull ??
        (gateway.isNotEmpty ? ServiceKind.meting : null);
  }

  bool get resumeLastService => switch (_setting('resumeLastService')) {
    null || '1' => true,
    _ => false,
  };

  set resumeLastService(bool value) {
    _db.execute(
      "INSERT OR REPLACE INTO settings VALUES('resumeLastService',?)",
      [value ? '1' : '0'],
    );
    notifyListeners();
  }

  /// Never infer online login permission from the most recent service kind.
  /// Only enum names and a profile digest are stored, not the login itself.
  StartupTarget? get startupTarget {
    if (!resumeLastService) return null;
    final last = _setting('lastService');
    final kind = ServiceKind.values.where((s) => s.name == last).firstOrNull;
    if (kind == null) return null;
    final raw = _setting('startupTarget');
    if (raw == null && kind == ServiceKind.local) {
      return (profile: ServiceProfile.local, access: StartupAccess.direct);
    }
    if (raw?.split(':') case [final name, final key, final mode]) {
      if (name != kind.name) return null;
      final access = StartupAccess.values
          .where((a) => a.name == mode)
          .firstOrNull;
      final profile = kind == ServiceKind.local
          ? ServiceProfile.local
          : profilesFor(kind).where((p) => p.key == key).singleOrNull;
      if (profile != null &&
          profile.key == key &&
          access != null &&
          access.supports(profile)) {
        return (profile: profile, access: access);
      }
    }
    return null;
  }

  // An explicit return to the picker must override even the legacy local
  // shortcut. Preserve lastService so "上次使用" can still be displayed.
  void clearStartupTarget() {
    _db.execute("INSERT OR REPLACE INTO settings VALUES('startupTarget','')");
  }

  ServiceProfile? profileFor(ServiceKind kind) => profilesFor(kind).firstOrNull;

  List<ServiceProfile> get savedProfiles => [
    for (final kind in ServiceKind.values) ...profilesFor(kind),
  ];

  List<ServiceProfile> profilesFor(ServiceKind kind) {
    if (kind == ServiceKind.local) return [];
    final stored = _setting('service.${kind.name}');
    try {
      // Older versions saved a single profile or a bare JSON gateway.
      final data = stored == null
          ? kind == ServiceKind.meting && gateway.isNotEmpty
                ? {'address': gateway, 'compatible': true}
                : null
          : jsonDecode(stored);
      return [
        for (final item in data is List ? data : [data])
          ?ServiceProfile.fromJson(kind, item),
      ];
    } on FormatException {
      return [];
    }
  }

  void _saveProfiles(ServiceKind kind, List<ServiceProfile> profiles) {
    if (profiles.isEmpty) return forgetService(kind);
    _db.execute('INSERT OR REPLACE INTO settings VALUES(?,?)', [
      'service.${kind.name}',
      jsonEncode(profiles),
    ]);
  }

  void _forgetHistory(String profile) {
    _db.execute('DELETE FROM settings WHERE name=?', ['access.$profile']);
    final scopes = _db.select(
      'SELECT scope FROM service_scopes WHERE profile=?',
      [profile],
    );
    for (final row in scopes) {
      final scope = row['scope'] as String;
      artworkCache.clearScope(scope);
      PlayCounts.clear(_db, scope);
      _db.execute('DELETE FROM settings WHERE instr(name,?)=1', [
        'history.$scope.',
      ]);
    }
    _db.execute('DELETE FROM service_scopes WHERE profile=?', [profile]);
  }

  List<String> searchHistory(String scope, MusicSource source) {
    final raw = _setting('history.$scope.search.${source.name}');
    if (raw != null) {
      try {
        final terms = jsonDecode(raw);
        if (terms is List) return terms.whereType<String>().take(12).toList();
      } on FormatException {
        // A damaged optional preference must not prevent a new search.
      }
    }
    return const [];
  }

  void rememberSearch(String scope, MusicSource source, String term) {
    final query = term.trim();
    if (query.isEmpty || query.length > 128) return;
    _saveSearch(
      scope,
      source,
      [
        query,
        for (final item in searchHistory(scope, source))
          if (item.toLowerCase() != query.toLowerCase()) item,
      ].take(12).toList(),
    );
  }

  void clearSearchHistory(String scope, MusicSource source, {String? term}) {
    _saveSearch(
      scope,
      source,
      term == null
          ? []
          : searchHistory(scope, source).where((item) => item != term).toList(),
    );
  }

  void _saveSearch(String scope, MusicSource source, List<String> items) {
    final name = 'history.$scope.search.${source.name}';
    if (items.isEmpty) {
      _db.execute('DELETE FROM settings WHERE name=?', [name]);
    } else {
      _db.execute('INSERT OR REPLACE INTO settings VALUES(?,?)', [
        name,
        jsonEncode(items),
      ]);
    }
    notifyListeners();
  }

  void forgetProfile(ServiceProfile profile) {
    final remaining = profilesFor(
      profile.kind,
    ).where((p) => p.key != profile.key).toList();
    if (remaining.isNotEmpty) {
      final prefix = '${profile.kind.name}:${profile.key}:';
      if (_setting('startupTarget')?.startsWith(prefix) == true) {
        clearStartupTarget();
      }
      _forgetHistory(profile.key);
      serverIndex.clear(profile.key);
    }
    _saveProfiles(profile.kind, remaining);
  }

  void renameProfile(ServiceProfile profile, String name) =>
      _saveProfiles(profile.kind, [
        for (final p in profilesFor(profile.kind))
          p.key == profile.key ? p.copyWith(name: name) : p,
      ]);

  /// A saved credential may belong to an older login at this same address.
  /// Only use the last *successful* entry mode for an explicit quick switch.
  /// Missing or invalid legacy records require manual confirmation.
  StartupAccess? lastAccess(ServiceProfile profile) {
    if (profile.kind == ServiceKind.local) return StartupAccess.direct;
    final mode = _setting('access.${profile.key}');
    return StartupAccess.values
        .where((access) => access.name == mode && access.supports(profile))
        .firstOrNull;
  }

  void rememberService(
    ServiceProfile profile, {
    StartupAccess? startup,
    String? historyScope,
  }) {
    final kind = profile.kind;
    final key = profile.key;
    final access =
        startup ?? (kind == ServiceKind.local ? StartupAccess.direct : null);
    _db.execute('BEGIN');
    try {
      if (kind != ServiceKind.local) {
        _db.execute('INSERT OR REPLACE INTO settings VALUES(?,?)', [
          'access.$key',
          access?.name ?? '',
        ]);
        if (historyScope != null) {
          _db.execute('INSERT OR IGNORE INTO service_scopes VALUES(?,?)', [
            historyScope,
            key,
          ]);
        }
        final profiles = profilesFor(kind);
        final previous = profiles.where((p) => p.key == key).firstOrNull;
        _saveProfiles(kind, [
          profile.name.isEmpty
              ? profile.copyWith(name: previous?.name)
              : profile,
          for (final p in profiles)
            if (p.key != key) p,
        ]);
      }
      _db.execute(
        "INSERT OR REPLACE INTO settings VALUES('lastService',?),('startupTarget',?)",
        [kind.name, access == null ? '' : '${kind.name}:$key:${access.name}'],
      );
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void forgetService(ServiceKind kind) {
    if (_setting('startupTarget')?.startsWith('${kind.name}:') == true) {
      clearStartupTarget();
    }
    for (final profile in profilesFor(kind)) {
      _forgetHistory(profile.key);
      serverIndex.clear(profile.key);
    }
    _db.execute(
      "DELETE FROM settings WHERE name=? OR (name='lastService' AND value=?)",
      ['service.${kind.name}', kind.name],
    );
    if (kind == ServiceKind.meting) {
      _db.execute("DELETE FROM settings WHERE name='gateway'");
    }
  }

  void _backupRestored() => notifyListeners();

  void _reload() {
    _favorites.clear();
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
    _recentTracks = List.unmodifiable(
      _db
          .select('SELECT trackKey FROM recent_plays ORDER BY position DESC')
          .map((row) => _byKey[row['trackKey']])
          .whereType<Track>(),
    );
    _resume = QueueResume.offline(_db, _byKey);
  }

  bool hasOfflineCopy(Track track) => _byKey.containsKey(track.key);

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
    final copy = _byKey[track.key];
    if (copy == null) return;
    PlayCounts.record(_db, PlayCounts.device, copy.key);
    if (recent?.key == copy.key) return notifyListeners();
    _db.execute('INSERT OR REPLACE INTO recent_plays(trackKey) VALUES(?)', [
      copy.key,
    ]);
    // The previous list may still be in use as the playback queue.
    _recentTracks = List.unmodifiable([
      copy,
      ..._recentTracks.where((song) => song != copy),
    ]);
    notifyListeners();
  }

  void clearRecentTracks() {
    // Clear legacy timestamps only on explicit request, before deleting the
    // new index, so they will not repopulate it on the next launch.
    _db.execute('''UPDATE tracks SET played=0 WHERE played>0;
      DELETE FROM recent_plays''');
    PlayCounts.clear(_db, PlayCounts.device);
    _recentTracks = const [];
    writePreference('recentLists', null);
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

  Future<void> downloadTrack(
    Track track,
    Future<void> Function(String) fetch,
  ) => startDownload(track, (path, _, _) => fetch(path));

  Future<void> startDownload(
    Track track,
    Future<void> Function(
      String path,
      void Function(int received, int? total) onProgress,
      DownloadToken token,
    )
    fetch,
  ) {
    if (track.source == MusicSource.local || cachedPath(track) != null) {
      _downloadTasks.remove(track.key);
      return Future.value();
    }
    return _downloads[track.key] ??= Future<void>.microtask(() async {
      final token = DownloadToken();
      _downloadTokens[track.key] = token;
      _downloadTasks[track.key] = DownloadTask(track: track);
      var lastUpdateMs = 0;
      void report(int received, int? total) {
        if (_disposed || token.cancelled) return;
        final current = _downloadTasks[track.key];
        if (current == null || current.failed) return;
        _downloadTasks[track.key] = current.copyWith(
          received: received,
          total: total,
        );
        final now = DateTime.now().millisecondsSinceEpoch;
        final done = total != null && total > 0 && received >= total;
        if (done || now - lastUpdateMs >= 120) {
          lastUpdateMs = now;
          downloadProgress.value++;
        }
      }

      if (!_disposed) {
        downloadProgress.value++;
        notifyListeners();
      }
      try {
        final path = cachePath(track);
        await fetch(path, report, token);
        if (_disposed || token.cancelled) {
          final file = File(path);
          if (await file.exists()) await file.delete();
          throw const MusicError('下载已取消');
        }
        cacheTrack(track, path);
        _downloadTasks.remove(track.key);
      } catch (error) {
        if (token.cancelled || _disposed) {
          _downloadTasks.remove(track.key);
          if (error is MusicError) rethrow;
          throw const MusicError('下载已取消');
        }
        final message = error is MusicError ? error.message : '下载失败，请稍后重试';
        _downloadTasks[track.key] =
            (_downloadTasks[track.key] ?? DownloadTask(track: track)).copyWith(
              error: message,
            );
        rethrow;
      } finally {
        _downloads.remove(track.key);
        _downloadTokens.remove(track.key);
        if (!_disposed) {
          downloadProgress.value++;
          notifyListeners();
        }
      }
    });
  }

  void cancelDownload(Track track) {
    final token = _downloadTokens[track.key];
    if (token != null) {
      token.cancel();
      return;
    }
    if (_downloadTasks.remove(track.key) != null && !_disposed) {
      downloadProgress.value++;
      notifyListeners();
    }
  }

  void dismissDownload(Track track) {
    if (_downloads.containsKey(track.key)) return;
    if (_downloadTasks.remove(track.key) != null && !_disposed) {
      downloadProgress.value++;
      notifyListeners();
    }
  }

  int cachedFileBytes(Track track) {
    if (track.source == MusicSource.local) return 0;
    final path = _existingCache(track.key);
    return path == null ? 0 : File(path).lengthSync();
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
    if (!_disposed) notifyListeners();
  }

  /// Remove cached audio files while preserving playlists and saved lyrics.
  Future<int> clearCache({bool Function(Track)? skip}) async {
    final targets = cachedTracks
        .where((track) => !(skip?.call(track) ?? false))
        .toList(growable: false);
    if (targets.isEmpty) return 0;
    for (final track in targets) {
      final path = cachedPath(track);
      if (path != null) {
        final file = File(path);
        if (await file.exists()) await file.delete();
      }
      _db.execute('DELETE FROM cached_tracks WHERE source=? AND id=?', [
        track.source.name,
        track.id,
      ]);
    }
    _reload();
    if (!_disposed) notifyListeners();
    return targets.length;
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

  List<int> get _recentListIds => (readPreference('recentLists') ?? '')
      .split(',')
      .take(3)
      .map(int.tryParse)
      .whereType<int>()
      .toList();

  List<({int id, String name})> get recentLists => [
    for (final id in _recentListIds)
      if (_db.select(
            'SELECT name FROM playlists WHERE id=? AND EXISTS (SELECT 1 FROM playlist_tracks WHERE playlistId=?)',
            [id, id],
          ).firstOrNull
          case final row?)
        (id: id, name: row['name'] as String),
  ];

  void markList(int id) {
    writePreference(
      'recentLists',
      [id, ..._recentListIds.where((e) => e != id).take(2)].join(','),
    );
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
    writePreference(
      'recentLists',
      _recentListIds.where((e) => e != id).join(','),
    );
    _db.execute('DELETE FROM playlist_tracks WHERE playlistId=?', [id]);
    _db.execute('DELETE FROM playlists WHERE id=?', [id]);
    _db.execute('DELETE FROM settings WHERE name=?', ['playlist.order.$id']);
    notifyListeners();
  }

  PlaylistOrder _readPlaylistOrder(String key) {
    final saved = _setting(key);
    return PlaylistOrder.values.where((it) => it.name == saved).firstOrNull ??
        PlaylistOrder.original;
  }

  void _writePlaylistOrder(String key, PlaylistOrder order) {
    _db.execute('INSERT OR REPLACE INTO settings VALUES(?,?)', [
      key,
      order.name,
    ]);
    notifyListeners();
  }

  PlaylistOrder playlistOrder(int id) =>
      _readPlaylistOrder('playlist.order.$id');

  void setPlaylistOrder(int id, PlaylistOrder order) =>
      _writePlaylistOrder('playlist.order.$id', order);

  // WebDAV IDs contain relative paths. Store only a digest under the account
  // prefix that _forgetHistory removes when the server is forgotten.
  String _serverPlaylistOrderKey(String scope, String id) =>
      'history.$scope.playlist.order.${sha256.convert(utf8.encode(id))}';

  PlaylistOrder serverPlaylistOrder(String scope, String id) =>
      _readPlaylistOrder(_serverPlaylistOrderKey(scope, id));

  void setServerPlaylistOrder(String scope, String id, PlaylistOrder order) =>
      _writePlaylistOrder(_serverPlaylistOrderKey(scope, id), order);

  void deleteServerPlaylistOrder(String scope, String id) {
    _db.execute('DELETE FROM settings WHERE name=?', [
      _serverPlaylistOrderKey(scope, id),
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
    _disposed = true;
    for (final token in _downloadTokens.values.toList()) {
      token.cancel();
    }
    _downloadTokens.clear();
    _downloadTasks.clear();
    importProgress.dispose();
    downloadProgress.dispose();
    _serverIndex?.dispose();
    _db.dispose();
    super.dispose();
  }
}

final _validMediaId = RegExp(r'^[0-9a-f]{64}\.[a-z0-9]+$').hasMatch;

File _file(Directory dir, String id) {
  if (!_validMediaId(id)) {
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
