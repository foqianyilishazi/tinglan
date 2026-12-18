import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'track.dart';

typedef PlaybackBookmark = ({
  List<Track> tracks,
  int index,
  Duration position,
  RepeatMode repeat,
});

/// One offline bookmark per library. Only stable keys cross app launches.
class OfflineResume {
  OfflineResume(this._db, this._available);

  final Database _db;
  final Map<String, Track> _available;
  List<Track>? _queue;
  String? _cursor;
  PlaybackBookmark? _bookmark;
  bool _read = false;

  PlaybackBookmark? read() {
    if (!_read) {
      _bookmark = _restore();
      _read = true;
    }
    return _bookmark;
  }

  PlaybackBookmark? _restore() {
    final rows = _db.select(
      "SELECT name,value FROM settings WHERE name IN ('queue','cursor')",
    );
    final values = {for (final row in rows) row['name']: row['value']};
    if (values case {'queue': String queue, 'cursor': String cursor}) {
      try {
        final keys = jsonDecode(queue);
        final state = jsonDecode(cursor);
        if (keys is! List) return null;
        if (state case {
          'key': String key,
          'ms': int ms,
          'repeat': String mode,
        }) {
          final tracks = List<Track>.unmodifiable(
            keys.map((id) => _available[id]).whereType<Track>(),
          );
          final index = tracks.indexWhere((track) => track.key == key);
          if (index < 0) return null;
          final length = tracks[index].duration?.inMilliseconds;
          return (
            tracks: tracks,
            index: index,
            position: ms > 0 && ms < (length ?? Duration.millisecondsPerDay)
                ? Duration(milliseconds: ms)
                : Duration.zero,
            repeat:
                RepeatMode.values.where((m) => m.name == mode).firstOrNull ??
                RepeatMode.off,
          );
        }
      } on FormatException {
        // A malformed optional bookmark must not block opening the library.
        return null;
      }
    }
    return null;
  }

  void save(
    List<Track> queue,
    int index,
    Duration position,
    RepeatMode repeat,
  ) {
    if (index < 0 || index >= queue.length) return;
    final key = queue[index].key;
    if (!_available.containsKey(key)) return;
    final cursor = jsonEncode({
      'key': key,
      'ms': position.inMilliseconds,
      'repeat': repeat.name,
    });
    // PlaybackHandler replaces its immutable list only when the queue changes.
    // Commit both rows atomically on replacement; a tick only writes the cursor.
    if (!identical(_queue, queue)) {
      final keys = queue.map((t) => t.key).where(_available.containsKey);
      _db.execute(
        "INSERT OR REPLACE INTO settings VALUES('queue',?),('cursor',?)",
        [jsonEncode(keys.toList()), cursor],
      );
      _queue = queue;
    } else if (_cursor != cursor) {
      _db.execute("INSERT OR REPLACE INTO settings VALUES('cursor',?)", [
        cursor,
      ]);
    } else {
      return;
    }
    _cursor = cursor;
    _read = false;
  }

  void clear() {
    _db.execute("DELETE FROM settings WHERE name IN ('queue','cursor')");
    _queue = null;
    _cursor = null;
    _bookmark = null;
    _read = true;
  }
}
