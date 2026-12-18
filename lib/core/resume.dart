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

/// Offline entries are stable keys. Online entries carry just enough metadata
/// to rebuild a queue, and are checked against the new login during restore.
class QueueResume {
  QueueResume.offline(this._db, Map<String, Track> available)
    : _prefix = '',
      _encode = ((song) => available.containsKey(song.key) ? song.key : null),
      _decode = ((key) => available[key]);

  QueueResume.scoped(this._db, String scope, this._encode, this._decode)
    : _prefix = 'history.$scope.';

  final Database _db;
  final String _prefix;
  final Object? Function(Track) _encode;
  final Track? Function(Object?) _decode;
  List<String> get _names => [
    '${_prefix}queue',
    '${_prefix}cursor',
    '${_prefix}shuffle',
  ];
  List<Track>? _queue;
  List<int>? _order;
  List<int> _savedIndex = const [];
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
      'SELECT name,value FROM settings WHERE name IN (?,?,?)',
      _names,
    );
    final values = {
      for (final row in rows)
        (row['name'] as String).substring(_prefix.length): row['value'],
    };
    if (values case {'queue': String queue, 'cursor': String cursor}) {
      try {
        final entries = jsonDecode(queue);
        final state = jsonDecode(cursor);
        if (entries is! List) return null;
        if (state case {
          'key': String key,
          'ms': int ms,
          'repeat': String mode,
        }) {
          // Pre-0.1.2 bookmarks only stored a key. New ones identify the
          // exact queue occurrence even if other cached tracks disappear.
          final decoded = entries.map(_decode).toList();
          final keys = decoded.map((song) => song?.key).toList();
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
          for (final track in decoded) {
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
    if (_encode(queue[index]) == null) return;
    final order = shuffle?.indices;
    final changed = !identical(_queue, queue) || !identical(order, _order);
    final entries = <Object>[];
    final remap = changed ? <int>[] : _savedIndex;
    if (changed) {
      for (final track in queue) {
        final entry = _encode(track);
        remap.add(entry == null ? -1 : entries.length);
        if (entry != null) entries.add(entry);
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
      _db.execute('INSERT OR REPLACE INTO settings VALUES(?,?),(?,?),(?,?)', [
        _names[0],
        jsonEncode(entries),
        _names[1],
        cursor,
        _names[2],
        jsonEncode(mapped),
      ]);
      _queue = queue;
      _order = order;
      _savedIndex = remap;
    } else if (_cursor != cursor) {
      _db.execute('INSERT OR REPLACE INTO settings VALUES(?,?)', [
        _names[1],
        cursor,
      ]);
    } else {
      return;
    }
    _cursor = cursor;
    _read = false;
  }

  void clear() {
    _db.execute('DELETE FROM settings WHERE name IN (?,?,?)', _names);
    _queue = null;
    _order = null;
    _savedIndex = const [];
    _cursor = null;
    _bookmark = null;
    _read = true;
  }
}
