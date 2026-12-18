import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'track.dart';

typedef ShuffleSnapshot = ({List<int> indices, int cursor});
typedef PlaybackBookmark = ({
  List<Track> tracks,
  int index,
  Duration position,
  RepeatMode repeat,
  ShuffleSnapshot? shuffle,
});

/// One offline bookmark per library. Only stable keys and positions cross
/// launches. No paths, account credentials or temporary media URLs.
class OfflineResume {
  OfflineResume(this._db, this._available);

  final Database _db;
  final Map<String, Track> _available;
  List<Track>? _queue;
  List<int>? _order;
  List<int> _offlineIndex = const [];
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
      "SELECT name,value FROM settings WHERE name IN ('queue','cursor','shuffle')",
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
          // Pre-0.1.2 bookmarks only stored a key. New ones identify the
          // exact queue occurrence even if other cached tracks disappear.
          final saved = state['index'];
          final position =
              saved is int &&
                  saved >= 0 &&
                  saved < keys.length &&
                  keys[saved] == key
              ? saved
              : keys.indexOf(key);
          if (position < 0) return null;
          final tracks = <Track>[];
          final remap = <int>[];
          for (final id in keys) {
            final track = _available[id];
            remap.add(track == null ? -1 : tracks.length);
            if (track != null) tracks.add(track);
          }
          final index = remap[position];
          if (index < 0) return null;
          final length = tracks[index].duration?.inMilliseconds;
          final repeat =
              RepeatMode.values.where((m) => m.name == mode).firstOrNull ??
              RepeatMode.off;
          return (
            tracks: List<Track>.unmodifiable(tracks),
            index: index,
            position: ms > 0 && ms < (length ?? Duration.millisecondsPerDay)
                ? Duration(milliseconds: ms)
                : Duration.zero,
            repeat: repeat,
            shuffle: repeat == RepeatMode.shuffle
                ? _restoreOrder(
                    values['shuffle'],
                    state['round'],
                    remap,
                    tracks.length,
                    index,
                  )
                : null,
          );
        }
      } on FormatException {
        // A malformed optional bookmark must not block opening the library.
        return null;
      }
    }
    return null;
  }

  ShuffleSnapshot? _restoreOrder(
    Object? raw,
    Object? round,
    List<int> remap,
    int count,
    int index,
  ) {
    if (raw is! String || round is! int || round < 0 || round > 1) return null;
    try {
      final saved = jsonDecode(raw);
      if (saved is! List ||
          (saved.length != remap.length && saved.length != 2 * remap.length)) {
        return null;
      }
      final indices = <int>[];
      final seen = <int>{};
      for (final value in saved) {
        if (value is! int ||
            value < 0 ||
            value >= remap.length ||
            !seen.add(value)) {
          return null;
        }
        if (remap[value] >= 0) indices.add(remap[value]);
        if (seen.length == remap.length) seen.clear();
      }
      final cursor = indices.indexOf(index, round * count);
      if (cursor < 0) return null;
      return (indices: List<int>.unmodifiable(indices), cursor: cursor);
    } on FormatException {
      return null;
    }
  }

  void save(
    List<Track> queue,
    int index,
    Duration position,
    RepeatMode repeat, {
    ShuffleSnapshot? shuffle,
  }) {
    if (index < 0 || index >= queue.length) return;
    final key = queue[index].key;
    if (!_available.containsKey(key)) return;
    final order = shuffle?.indices;
    final changed = !identical(_queue, queue) || !identical(order, _order);
    final keys = <String>[];
    final remap = changed ? <int>[] : _offlineIndex;
    if (changed) {
      for (final track in queue) {
        final offline = _available.containsKey(track.key);
        remap.add(offline ? keys.length : -1);
        if (offline) keys.add(track.key);
      }
    }
    final cursor = jsonEncode({
      'key': key,
      'index': remap[index],
      'ms': position.inMilliseconds,
      'repeat': repeat.name,
      if (shuffle != null) 'round': shuffle.cursor ~/ queue.length,
    });
    // A position tick writes just the cursor, even for very large playlists.
    if (changed) {
      final mapped = order == null
          ? null
          : [
              for (final i in order)
                if (remap[i] >= 0) remap[i],
            ];
      _db.execute(
        "INSERT OR REPLACE INTO settings VALUES('queue',?),('cursor',?),('shuffle',?)",
        [jsonEncode(keys), cursor, jsonEncode(mapped)],
      );
      _queue = queue;
      _order = order;
      _offlineIndex = remap;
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
    _db.execute(
      "DELETE FROM settings WHERE name IN ('queue','cursor','shuffle')",
    );
    _queue = null;
    _order = null;
    _offlineIndex = const [];
    _cursor = null;
    _bookmark = null;
    _read = true;
  }
}
