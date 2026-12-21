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
    this.fileFormat,
    this.bitrateKbps,
    this.sampleRateHz,
    this.bitDepth,
    this.channelCount,
    this.replayGain,
    this.starred = false,
    this.playlistIndex,
    this.playlistEntryId,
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
  final bool starred;

  /// Index in the original server playlist (before filtering and sorting).
  final int? playlistIndex;

  /// Opaque occurrence ID, only kept in the open playlist, never in the index.
  final String? playlistEntryId;

  // Source metadata only. Never infer the decoder output or claim lossless
  // playback based on an extension, a remote query string or a cache name.
  final String? fileFormat;
  final int? bitrateKbps;
  final int? sampleRateHz;
  final int? bitDepth;
  final int? channelCount;
  final ReplayGain? replayGain;

  String? get audioDetails {
    final name = source == MusicSource.local ? path : null;
    final ext =
        fileFormat ??
        (name != null && name.contains('.') ? name.split('.').last : null);
    final parts = [
      if (ext != null && _audioFormats.contains(ext.toLowerCase()))
        ext.toUpperCase(),
      if (bitrateKbps case final int rate when rate > 0 && rate <= 100000)
        '$rate kbps',
      if (sampleRateHz case final int hz when hz > 0 && hz <= 50000000)
        '${hz % 1000 == 0 ? hz ~/ 1000 : hz / 1000} kHz',
      if (bitDepth case final int bits when bits > 0 && bits <= 64) '$bits bit',
      if (channelCount case final int channels
          when channels > 0 && channels <= 64)
        '$channels ch',
    ];
    return parts.isEmpty ? null : parts.join('  ·  ');
  }

  static const _audioFormats = {
    'mp3',
    'flac',
    'wav',
    'aac',
    'm4a',
    'alac',
    'opus',
    'oga',
    'ogg',
    'wma',
    'aiff',
    'ape',
    'dsf',
    'dff',
  };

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
    fileFormat: row['fileFormat'] as String?,
    bitrateKbps: audioTagInt(row['bitrateKbps'], 100000),
    sampleRateHz: audioTagInt(row['sampleRateHz'], 50000000),
    bitDepth: audioTagInt(row['bitDepth'], 64),
    channelCount: audioTagInt(row['channelCount'], 64),
    replayGain: ReplayGain.parse(row['replayGain']),
    starred: row['starred'] == true,
    path: path ?? row['path'] as String?,
    artworkId: row['artworkId']?.toString() ?? row['pic_id']?.toString(),
    lyricId: row['lyricId']?.toString() ?? row['lyric_id']?.toString(),
    duration: trackDuration(row['durationMs']),
  );
}

int? audioTagInt(Object? raw, int max) {
  final n = raw is num
      ? raw
      : raw is String
      ? num.tryParse(raw)
      : null;
  return n != null && n > 0 && n <= max && n == n.toInt() ? n.toInt() : null;
}

/// Source tags, never inferred from the codec or measured output.
class ReplayGain {
  const ReplayGain._(
    this.trackGain,
    this.trackPeak,
    this.albumGain,
    this.albumPeak,
  );

  final double? trackGain;
  final double? trackPeak;
  final double? albumGain;
  final double? albumPeak;

  // Prefer track gain and never mix its peak with the album's gain.
  double get decibels => trackGain ?? albumGain!;
  double? get peak => trackGain != null ? trackPeak : albumPeak;

  static ReplayGain? parse(Object? tags) {
    if (tags is! Map) return null;
    double? read(String key, {bool peak = false}) {
      final raw = tags[key];
      final value = raw is num
          ? raw.toDouble()
          : raw is String
          ? double.tryParse(raw)
          : null;
      if (value == null || !value.isFinite) return null;
      if (peak) return value > 0 && value <= 16 ? value : null;
      return value.abs() <= 60 ? value : null;
    }

    final track = read('trackGain');
    final album = read('albumGain');
    if (track == null && album == null) return null;
    return ReplayGain._(
      track,
      read('trackPeak', peak: true),
      album,
      read('albumPeak', peak: true),
    );
  }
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

/// Only these fixed descriptions may reach system media controls.
enum PlaybackIssue {
  connection('连接失败，请检查网络或服务器'),
  timeout('连接超时'),
  access('无播放权限，请检查账号授权'),
  account('请连接这首歌所属的音乐服务'),
  missing('文件不存在，请重新导入'),
  unavailable('音源暂不可用'),
  server('服务繁忙，请稍后重试'),
  unknown('播放失败，请重试');

  const PlaybackIssue(this.message);
  final String message;

  static PlaybackIssue? httpStatus(int status) => switch (status) {
    401 || 403 => access,
    404 || 410 => unavailable,
    408 || 504 => timeout,
    429 || >= 500 && < 600 => server,
    _ => null,
  };
}

class MusicError implements Exception {
  const MusicError(this.message, {this.retryable = false, this.issue});
  final PlaybackIssue? issue;
  final bool retryable;
  final String message;
  @override
  String toString() => message;
}
