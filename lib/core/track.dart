enum RepeatMode { off, all, one, shuffle }

enum MusicSource {
  local('本地'),
  netease('网易云'),
  tencent('QQ 音乐'),
  qishui('汽水音乐'),
  kugou('酷狗音乐'),
  subsonic('服务器'),
  jellyfin('Jellyfin'),
  emby('Emby'),
  audioStation('Audio Station'),
  plex('Plex'),
  webdav('WebDAV');

  const MusicSource(this.label);
  final String label;
  static const metingSources = [netease, tencent, qishui, kugou];
}

MusicSource sourceFromName(Object? value) => MusicSource.values.firstWhere(
  (source) => source.name == value,
  orElse: () => MusicSource.local,
);

class Track {
  const Track({
    required this.id,
    required this.title,
    required this.artist,
    this.album = '',
    this.trackNumber,
    this.discNumber,
    this.playlistAddedAt,
    this.duration,
    this.source = MusicSource.local,
    this.path,
    this.artworkId,
    this.lyricId,
  });

  final String id;
  final String title;
  final String artist;
  final String album;
  final int? trackNumber;
  final int? discNumber;

  /// Only the time this occurrence was added to the playlist, not the date
  /// the recording was released or added to the music library.
  final DateTime? playlistAddedAt;
  final Duration? duration;
  final MusicSource source;
  final String? artworkId;
  final String? lyricId;

  /// Local imports and downloaded online tracks have an app-owned file path.
  final String? path;
  String get key => '${source.name}:$id';
  bool get offlineAvailable => path != null;

  factory Track.fromMap(
    Map<String, Object?> row, {
    required MusicSource source,
    String? path,
  }) => Track(
    source: source,
    id: '${row['id']}',
    title: row['title'] as String? ?? '未知歌曲',
    artist: row['artist'] as String? ?? '未知歌手',
    album: row['album'] as String? ?? '',
    trackNumber: positiveTrackNumber(row['trackNumber']),
    discNumber: positiveTrackNumber(row['discNumber']),
    path: path ?? row['path'] as String?,
    artworkId: row['artworkId']?.toString() ?? row['pic_id']?.toString(),
    lyricId: row['lyricId']?.toString() ?? row['lyric_id']?.toString(),
    duration: trackDuration(row['durationMs']),
  );
}

/// Tags can contain a number or a position/total pair, e.g. "03/12".
int? positiveTrackNumber(Object? value) {
  if (value is num) {
    return value > 0 && value <= 0xffffffff && value == value.toInt()
        ? value.toInt()
        : null;
  }
  if (value is! String) return null;
  final match = _trackTag.firstMatch(value.trim());
  return match == null ? null : positiveTrackNumber(int.tryParse(match[1]!));
}

final _trackTag = RegExp(r'^(\d{1,10})(?:\s*/\s*\d{1,10})?$');

Duration? trackDuration(Object? ms) =>
    ms is num && ms > 0 ? Duration(milliseconds: ms.round()) : null;

typedef Playable = ({Uri uri, Duration? duration});

class MusicError implements Exception {
  const MusicError(this.message);
  final String message;
  @override
  String toString() => message;
}
