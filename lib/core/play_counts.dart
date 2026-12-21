import 'package:sqlite3/sqlite3.dart';

/// Calendar-day buckets for the last 30 days, one undated total thereafter.
/// No audio paths, metadata, URLs or event log.
class PlayCounts {
  static const device = '';
  static int _day(DateTime date) =>
      DateTime.utc(date.year, date.month, date.day).millisecondsSinceEpoch ~/
      Duration.millisecondsPerDay;

  static void init(Database db) {
    db.execute('''CREATE TABLE IF NOT EXISTS play_counts(
      scope TEXT NOT NULL, trackKey TEXT NOT NULL, day INTEGER NOT NULL,
      plays INTEGER NOT NULL, lastPlay INTEGER NOT NULL,
      PRIMARY KEY(scope,trackKey,day));
      CREATE INDEX IF NOT EXISTS plays_day ON play_counts(scope,day);
      CREATE TRIGGER IF NOT EXISTS forget_local_counts AFTER DELETE ON tracks
      BEGIN DELETE FROM play_counts WHERE scope='' AND trackKey='local:' || OLD.id; END;
      CREATE TRIGGER IF NOT EXISTS forget_cached_counts AFTER DELETE ON cached_tracks
      BEGIN DELETE FROM play_counts WHERE scope='' AND trackKey=OLD.source || ':' || OLD.id; END;
      INSERT OR IGNORE INTO play_counts
        SELECT '',trackKey,0,1,0 FROM recent_plays
        WHERE NOT EXISTS (SELECT 1 FROM play_counts WHERE scope='');
    ''');
  }

  // Legacy recents prove a play, not its date or frequency.
  static void seed(Database db, String scope, Iterable<String> keys) {
    if (db.select('SELECT 1 FROM play_counts WHERE scope=? LIMIT 1', [
      scope,
    ]).isNotEmpty) {
      return;
    }
    for (final key in keys) {
      db.execute('INSERT OR IGNORE INTO play_counts VALUES(?,?,0,1,0)', [
        scope,
        key,
      ]);
    }
  }

  static void record(Database db, String scope, String key, {DateTime? now}) {
    final time = now ?? DateTime.now();
    final day = _day(time);
    db.execute('SAVEPOINT count_play');
    try {
      db.execute(
        '''INSERT INTO play_counts
        SELECT scope,trackKey,0,sum(plays),max(lastPlay) FROM play_counts
        WHERE scope=? AND day>0 AND day<? GROUP BY trackKey
        ON CONFLICT(scope,trackKey,day) DO UPDATE SET
        plays=plays+excluded.plays,lastPlay=max(lastPlay,excluded.lastPlay)''',
        [scope, day - 29],
      );
      db.execute('DELETE FROM play_counts WHERE scope=? AND day>0 AND day<?', [
        scope,
        day - 29,
      ]);
      db.execute(
        '''INSERT INTO play_counts VALUES(?,?,?,1,?)
        ON CONFLICT(scope,trackKey,day) DO UPDATE SET
        plays=plays+1,lastPlay=excluded.lastPlay''',
        [scope, key, day, time.microsecondsSinceEpoch],
      );
    } catch (_) {
      db.execute('ROLLBACK TO count_play');
      rethrow;
    } finally {
      db.execute('RELEASE count_play');
    }
  }

  static void clear(Database db, String scope) =>
      db.execute('DELETE FROM play_counts WHERE scope=?', [scope]);

  static Map<String, ({int total, int recent, int last})> read(
    Database db,
    String scope, {
    DateTime? now,
  }) {
    final day = _day(now ?? DateTime.now());
    return {
      for (final row in db.select(
        '''SELECT trackKey,sum(plays) total,max(lastPlay) latest,
      sum(CASE WHEN day BETWEEN ? AND ? THEN plays ELSE 0 END) recent
      FROM play_counts WHERE scope=? GROUP BY trackKey''',
        [day - 29, day, scope],
      ))
        row['trackKey'] as String: (
          total: row['total'] as int,
          recent: row['recent'] as int,
          last: row['latest'] as int,
        ),
    };
  }
}
