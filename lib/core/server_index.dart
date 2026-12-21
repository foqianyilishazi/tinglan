import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'music_server.dart';
import 'song_pages.dart';
import 'track.dart';

typedef IndexStatus = ({int count, DateTime synced});
typedef IndexChanges = ({int written, int removed});

/// Optional, account-scoped metadata. Never stores stream URLs, login fields,
/// audio paths or the user's search terms. No network I/O in a DB transaction.
class ServerIndex {
  ServerIndex(this._db) {
    _db.execute('''CREATE TABLE IF NOT EXISTS server_index (
        profile TEXT NOT NULL, account TEXT NOT NULL, id TEXT NOT NULL,
        ordinal INTEGER NOT NULL, payload TEXT NOT NULL, terms TEXT NOT NULL,
        PRIMARY KEY(profile,account,id));
      CREATE INDEX IF NOT EXISTS server_order ON server_index(profile,account,ordinal);
      CREATE TABLE IF NOT EXISTS server_sync (
        profile TEXT NOT NULL, account TEXT NOT NULL, total INTEGER NOT NULL,
        synced INTEGER NOT NULL, PRIMARY KEY(profile,account));
    ''');
  }

  final Database _db;
  bool _syncing = false;
  bool _disposed = false;
  int _revision = 0;
  // An unchanged scan advances the last-sync timestamp but must not break a
  // playing queue's cursor. Readers live only as long as this DB connection.
  final _snapshots = <(String, String), Object>{};

  void dispose() {
    _disposed = true;
    _snapshots.clear();
  }

  IndexStatus? status(String profile, MusicServer client) {
    final row = _db.select(
      'SELECT total,synced FROM server_sync WHERE profile=? AND account=?',
      [profile, client.accountScope],
    ).firstOrNull;
    if (row == null) return null;
    return (
      count: row['total'] as int,
      synced: DateTime.fromMicrosecondsSinceEpoch(row['synced'] as int),
    );
  }

  void clear(String profile, {MusicServer? client}) {
    ++_revision;
    final where = client == null ? 'profile=?' : 'profile=? AND account=?';
    final args = [profile, if (client != null) client.accountScope];
    _db.execute('SAVEPOINT forget_index');
    try {
      _db.execute('DELETE FROM server_index WHERE $where', args);
      _db.execute('DELETE FROM server_sync WHERE $where', args);
      _snapshots.removeWhere(
        (key, _) =>
            key.$1 == profile &&
            (client == null || key.$2 == client.accountScope),
      );
    } catch (_) {
      _db.execute('ROLLBACK TO forget_index');
      rethrow;
    } finally {
      _db.execute('RELEASE forget_index');
    }
  }

  /// Read only committed metadata. Keyset pagination bounds decoding even for
  /// a broad rule, without a network fallback or a new scan.
  Iterable<Track> matching(
    String profile,
    MusicServer client,
    String term,
  ) sync* {
    if (_disposed || client.closed || status(profile, client) == null) return;
    final scope = client.accountScope;
    var after = -1;
    while (!_disposed && !client.closed && client.accountScope == scope) {
      final rows = _db.select(
        '''SELECT ordinal,payload FROM server_index
        WHERE profile=? AND account=? AND ordinal>? AND instr(terms,?)>0
        ORDER BY ordinal LIMIT 100''',
        [profile, scope, after, term.trim().toLowerCase()],
      );
      for (final row in rows) {
        after = row['ordinal'] as int;
        final song = Track.fromMap(
          jsonDecode(row['payload'] as String) as Map<String, dynamic>,
          source: client.source,
        );
        if (client.owns(song)) yield song;
      }
      if (rows.length < 100) return;
    }
  }

  /// Resolve one bounded batch through the (profile,account,id) primary key.
  Map<String, Track> byIds(
    String profile,
    MusicServer client,
    List<String> ids,
  ) {
    if (ids.isEmpty ||
        _disposed ||
        client.closed ||
        status(profile, client) == null) {
      return const {};
    }
    assert(ids.length <= 100);
    final rows = _db.select(
      '''SELECT payload FROM server_index
      WHERE profile=? AND account=? AND id IN (${List.filled(ids.length, '?').join(',')})''',
      [profile, client.accountScope, ...ids],
    );
    final songs = <String, Track>{};
    for (final row in rows) {
      final song = Track.fromMap(
        jsonDecode(row['payload'] as String) as Map<String, dynamic>,
        source: client.source,
      );
      if (client.owns(song)) songs[song.key] = song;
    }
    return songs;
  }

  SongPages browse(String profile, MusicServer client, {String query = ''}) {
    final scope = client.accountScope;
    final key = (profile, scope);
    final snapshot = _snapshots.putIfAbsent(key, Object.new);
    return SongPages.fromReader((offset) async {
      if (_disposed || snapshot != _snapshots[key]) {
        throw const MusicError('曲库索引已更新，请重新选歌');
      }
      final term = query.trim().toLowerCase();
      final rows = _db.select(
        '''SELECT ordinal,payload FROM server_index WHERE profile=? AND account=?
        AND ordinal>=? AND instr(terms,?) > 0 ORDER BY ordinal LIMIT 101''',
        [profile, scope, offset, term],
      );
      final songs = [
        for (final row in rows.take(100))
          Track.fromMap(
            jsonDecode(row['payload'] as String) as Map<String, dynamic>,
            source: client.source,
          ),
      ];
      if (!songs.every(client.owns)) throw const MusicError('该索引不属于当前连接，请重新同步');
      return (
        songs: songs,
        nextOffset: rows.length > 100 ? rows[100]['ordinal'] as int : offset,
        hasMore: rows.length > 100,
      );
    }, query: query);
  }

  /// search3 is offset-based, not a change feed. Stage a complete scan and
  /// reconcile only changed rows, including metadata changes and removals.
  /// A cancelled, malformed or incomplete scan leaves the last index intact.
  Future<IndexChanges?> sync(
    String profile,
    MusicServer client, {
    required bool Function() cancelled,
    required void Function(int count) progress,
  }) async {
    if (client is! LibraryServer && client is! IndexableServer) {
      throw const MusicError('当前服务不支持本地曲库索引');
    }
    if (_syncing) throw const MusicError('已有曲库正在同步，请稍后再试');
    final generation = _revision;
    bool stale() => _disposed || generation != _revision || cancelled();
    if (stale()) return null;
    _syncing = true;
    try {
      _db.execute('''CREATE TEMP TABLE incoming_songs(
          id TEXT PRIMARY KEY, ordinal INTEGER, payload TEXT, terms TEXT)''');
      var count = 0;
      void stageBatch(List<Track> songs, {bool ignoreDuplicates = false}) {
        final insert = _db.prepare(
          'INSERT OR IGNORE INTO incoming_songs VALUES(?,?,?,?)',
        );
        try {
          for (final song in songs) {
            if (!client.owns(song)) throw const MusicError('曲目与当前账号不匹配');
            final payload = jsonEncode({
              'id': song.id,
              'title': song.title,
              'artist': song.artist,
              'album': song.album,
              'trackNumber': song.trackNumber,
              'discNumber': song.discNumber,
              'artworkId': song.artworkId,
              if (song.lyricId != null) 'lyricId': song.lyricId,
              'durationMs': song.duration?.inMilliseconds,
              'fileFormat': song.fileFormat,
              'bitrateKbps': song.bitrateKbps,
              'starred': song.starred,
            });
            final terms = [
              song.title,
              song.artist,
              song.album,
            ].join('\n').toLowerCase();
            insert.execute([song.id, count, payload, terms]);
            if (_db.updatedRows != 1) {
              if (ignoreDuplicates) continue;
              throw const MusicError('服务器返回了重复歌曲，请稍后重新同步');
            }
            count++;
          }
        } finally {
          insert.dispose();
        }
      }

      if (client is IndexableServer) {
        await client.scanIndex(
          cancelled: stale,
          onBatch: (songs) {
            if (stale() || songs.isEmpty) return;
            stageBatch(songs, ignoreDuplicates: true);
            progress(count);
          },
        );
        if (stale()) return null;
        return _commit(profile, client.accountScope, count);
      }

      final library = client as LibraryServer;
      var offset = 0;
      while (!stale()) {
        final page = await library.songPage(offset: offset);
        if (stale()) return null;
        if (page.nextOffset - offset != page.songs.length ||
            (page.hasMore && page.nextOffset <= offset)) {
          throw const MusicError('曲库分页不完整，已保留上次的索引');
        }
        stageBatch(page.songs);
        progress(count);
        if (stale()) return null;
        if (!page.hasMore) return _commit(profile, client.accountScope, count);
        offset = page.nextOffset;
      }
      return null;
    } on MusicError {
      if (stale()) return null;
      rethrow;
    } on SqliteException {
      throw const MusicError('保存曲库索引失败，请检查可用空间');
    } finally {
      _syncing = false;
      if (!_disposed) _db.execute('DROP TABLE IF EXISTS temp.incoming_songs');
    }
  }

  IndexChanges _commit(String profile, String scope, int count) {
    final args = [profile, scope];
    _db.execute('BEGIN');
    try {
      _db.execute('''DELETE FROM server_index WHERE profile=? AND account=?
          AND id NOT IN (SELECT id FROM incoming_songs)''', args);
      final removed = _db.updatedRows;
      _db.execute(
        '''INSERT OR REPLACE INTO server_index
          SELECT ?,?,n.id,n.ordinal,n.payload,n.terms FROM incoming_songs n
          LEFT JOIN server_index s ON s.profile=? AND s.account=? AND n.id=s.id
          WHERE s.id IS NULL OR s.ordinal<>n.ordinal OR s.payload<>n.payload''',
        [...args, ...args],
      );
      final written = _db.updatedRows;
      _db.execute('INSERT OR REPLACE INTO server_sync VALUES(?,?,?,?)', [
        ...args,
        count,
        DateTime.now().microsecondsSinceEpoch,
      ]);
      _db.execute('COMMIT');
      if (written != 0 || removed != 0) _snapshots.remove((profile, scope));
      return (written: written, removed: removed);
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }
}
