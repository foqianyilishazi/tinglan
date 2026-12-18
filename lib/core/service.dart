import 'track.dart';

/// A connection is a server or the offline library, not an individual
/// provider (Meting can serve four different providers in one session).
enum ServiceKind {
  meting('Meting'),
  subsonic('Subsonic'),
  navidrome('Navidrome'),
  jellyfin('Jellyfin'),
  emby('Emby'),
  audioStation('Audio Station'),
  plex('Plex'),
  webdav('WebDAV'),
  local('本地音乐');

  const ServiceKind(this.label);
  final String label;

  MusicSource? get serverSource => switch (this) {
    subsonic || navidrome => MusicSource.subsonic,
    jellyfin => MusicSource.jellyfin,
    emby => MusicSource.emby,
    audioStation => MusicSource.audioStation,
    plex => MusicSource.plex,
    webdav => MusicSource.webdav,
    meting || local => null,
  };
}

/// Only non-secret preferences. No username, password, token or stream URL.
class ServiceProfile {
  const ServiceProfile._(this.kind, this.address, this.source, this.compatible);

  static const local = ServiceProfile._(
    ServiceKind.local,
    '',
    MusicSource.local,
    false,
  );

  factory ServiceProfile(
    ServiceKind kind,
    String address, {
    MusicSource source = MusicSource.kugou,
    bool compatible = false,
  }) {
    if (kind == ServiceKind.local) return local;
    final raw = address.trim();
    // WebDAV users often paste a path containing unescaped spaces.
    final normalized = kind == ServiceKind.webdav
        ? raw.replaceAll(' ', '%20')
        : raw;
    var uri = Uri.tryParse(normalized);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.host.contains('%') ||
        uri.userInfo.isNotEmpty ||
        uri.authority.contains('@') ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.port < 1 ||
        uri.port > 65535 ||
        normalized.contains(RegExp(r'[\s\\\x00-\x1f\x7f]'))) {
      throw const MusicError('请填写 HTTPS 地址，不要包含账号、密码、参数或片段');
    }
    if (kind.serverSource case final serverSource?) {
      return ServiceProfile._(kind, uri.toString(), serverSource, false);
    }
    if (!compatible) {
      if (!{'', '/', '/api', '/api/'}.contains(uri.path)) {
        throw const MusicError('请填写 Meting 域名或以 /api 结尾的接口地址');
      }
      uri = uri.replace(path: '/api');
    }
    if (!MusicSource.metingSources.contains(source)) {
      throw const MusicError('请选择在线音源');
    }
    return ServiceProfile._(kind, uri.toString(), source, compatible);
  }

  final ServiceKind kind;
  final String address;
  final MusicSource source;
  final bool compatible;
}
