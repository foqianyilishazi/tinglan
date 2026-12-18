import 'dart:convert';

import 'package:crypto/crypto.dart';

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

/// What the last successful connection permits at startup, independently of
/// any other login a user may have saved for the same endpoint.
enum StartupAccess {
  direct,
  saved,
  prompt,
  otp;

  bool supports(ServiceProfile profile) => switch (this) {
    direct =>
      profile.kind == ServiceKind.local ||
          profile.kind == ServiceKind.meting ||
          profile.kind == ServiceKind.webdav,
    saved => profile.rememberLogin,
    prompt => profile.kind != ServiceKind.local,
    otp => profile.kind == ServiceKind.audioStation && profile.rememberLogin,
  };
}

typedef StartupTarget = ({ServiceProfile profile, StartupAccess access});

/// Only non-secret preferences. No username, password, token or stream URL.
class ServiceProfile {
  const ServiceProfile._(
    this.kind,
    this.address,
    this.source,
    this.compatible,
    this.name,
    this.rememberLogin,
  );

  static const local = ServiceProfile._(
    ServiceKind.local,
    '',
    MusicSource.local,
    false,
    '',
    false,
  );

  factory ServiceProfile(
    ServiceKind kind,
    String address, {
    MusicSource source = MusicSource.kugou,
    bool compatible = false,
    String name = '',
    bool rememberLogin = false,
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
      return ServiceProfile._(
        kind,
        uri.toString(),
        serverSource,
        false,
        name.trim(),
        rememberLogin,
      );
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
    return ServiceProfile._(
      kind,
      uri.toString(),
      source,
      compatible,
      name.trim(),
      !compatible && rememberLogin,
    );
  }

  final ServiceKind kind;
  final String address;
  final MusicSource source;
  final bool compatible;
  final String name;
  String get title => name.isEmpty ? kind.label : name;
  final bool rememberLogin;

  String get displayName =>
      name.isNotEmpty ? name : Uri.parse(address).authority;

  // An endpoint includes its path, port and protocol. Changing the default
  // Meting source or the local nickname must not create a new credential slot.
  String get key => sha256
      .convert(utf8.encode(jsonEncode([kind.name, address, compatible])))
      .toString();

  ServiceProfile copyWith({String? name, bool? rememberLogin}) =>
      ServiceProfile(
        kind,
        address,
        compatible: compatible,
        source: source,
        name: name ?? this.name,
        rememberLogin: rememberLogin ?? this.rememberLogin,
      );

  Map<String, Object> toJson() => {
    'address': address,
    'source': source.name,
    'compatible': compatible,
    'name': name,
    'rememberLogin': rememberLogin,
  };

  static ServiceProfile? fromJson(ServiceKind kind, Object? data) {
    if (data is! Map || data['address'] is! String) return null;
    try {
      return ServiceProfile(
        kind,
        data['address'] as String,
        source: data['source'] == null
            ? MusicSource.kugou
            : sourceFromName(data['source']),
        compatible: data['compatible'] == true,
        name: data['name'] is String ? data['name'] as String : '',
        rememberLogin: data['rememberLogin'] == true,
      );
    } on MusicError {
      return null;
    } on FormatException {
      return null;
    }
  }
}
