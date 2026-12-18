import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'resume.dart';
import 'track.dart';

/// Bound to one successful login. Never persist a resolver result, request
/// headers or a local path. Even a restored entry must pass the live adapter.
class OnlineHistory {
  OnlineHistory(this._db, this.scope, this._owns, this._changed)
    : _name = 'history.$scope.recent' {
    resume = QueueResume.scoped(_db, scope, _encode, _decode);
  }

  final Database _db;
  final String scope;
  final String _name;
  final bool Function(Track) _owns;
  final void Function() _changed;
  late final QueueResume resume;
  List<Track>? _recent;

  static final _unsafe = RegExp(r'://|^/|[?#\x00-\x1f]');
  static bool _valid(String? id) =>
      id != null && id.isNotEmpty && !_unsafe.hasMatch(id);

  bool accepts(Track track) =>
      track.source != MusicSource.local && _valid(track.id) && _owns(track);

  Map<String, Object?>? _encode(Track song) {
    if (!accepts(song)) return null;
    return {
      'source': song.source.name,
      'id': song.id,
      'title': song.title,
      'artist': song.artist,
      'album': song.album,
      if (song.trackNumber != null) 'trackNumber': song.trackNumber,
      if (song.discNumber != null) 'discNumber': song.discNumber,
      if (song.fileFormat != null) 'fileFormat': song.fileFormat,
      if (song.bitrateKbps != null) 'bitrateKbps': song.bitrateKbps,
      if (song.duration != null) 'durationMs': song.duration!.inMilliseconds,
      if (_valid(song.artworkId)) 'artworkId': song.artworkId,
      if (_valid(song.lyricId)) 'lyricId': song.lyricId,
    };
  }

  Track? _decode(Object? data) {
    if (data is! Map<String, dynamic> ||
        data['id'] is! String ||
        data['path'] != null) {
      return null;
    }
    try {
      final song = Track.fromMap(data, source: sourceFromName(data['source']));
      if (!accepts(song) ||
          (song.artworkId != null && !_valid(song.artworkId)) ||
          (song.lyricId != null && !_valid(song.lyricId))) {
        return null;
      }
      return song;
    } on TypeError {
      return null;
    }
  }

  List<Track> get recent => _recent ??= _read();

  List<Track> _read() {
    final raw = _db.select('SELECT value FROM settings WHERE name=?', [
      _name,
    ]).firstOrNull?['value'];
    if (raw is String) {
      try {
        final data = jsonDecode(raw);
        if (data is List) {
          return List.unmodifiable(
            data.take(50).map(_decode).whereType<Track>(),
          );
        }
      } on FormatException {
        // Optional history must not block access to the server.
      }
    }
    return const [];
  }

  void markPlayed(Track song) {
    final entry = _encode(song);
    if (entry == null || recent.firstOrNull?.key == song.key) return;
    final tracks = [
      _decode(entry)!,
      ...recent.where((s) => s.key != song.key).take(49),
    ];
    _db.execute('INSERT OR REPLACE INTO settings VALUES(?,?)', [
      _name,
      jsonEncode(tracks.map(_encode).toList()),
    ]);
    _recent = List.unmodifiable(tracks);
    _changed();
  }

  void clearRecent() {
    _db.execute('DELETE FROM settings WHERE name=?', [_name]);
    _recent = const [];
    _changed();
  }

  void clearResume() {
    resume.clear();
    _changed();
  }
}
