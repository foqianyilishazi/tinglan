import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:http/http.dart' as http;

import 'audio_station.dart';
import 'gateway.dart';
import 'library.dart';
import 'media_browser.dart';
import 'meting.dart';
import 'music_server.dart';
import 'plex.dart';
import 'server_logins.dart';
import 'service.dart';
import 'subsonic.dart';
import 'track.dart';
import 'webdav.dart';

part 'startup_pair.dart';

typedef MusicConnection = ({
  ServiceProfile profile,
  Gateway gateway,
  StartupAccess startup,
});

enum AddressCheck { verified, differentInstance, differentAccount, unknown }

/// Playback is process-wide. Only the explicitly selected session can resolve
/// a queue item; probing another address never changes the active resolver.
class ClientConnections {
  ClientConnections(
    this.library, {
    http.Client Function()? client,
    this.logins = const ServerLogins(),
  }) : _client = client;

  final Library library;
  final ServerLogins logins;
  final http.Client Function()? _client;
  MusicConnection? _current;
  int _loginRevision = 0;
  MusicConnection? get current => _current;

  Future<void> forget(ServiceProfile profile) async {
    _invalidatePair(profile);
    if (profile.rememberLogin) {
      try {
        await logins.delete(profile);
      } catch (_) {
        throw const MusicError('无法删除已存登录，请解锁设备后重试');
      }
    }
    try {
      library.forgetProfile(profile);
    } on FileSystemException {
      throw const MusicError('无法清除封面缓存，请检查本机存储权限后重试');
    }
  }

  /// Called on entry, never while testing. A login from a different server
  /// must not be replaced when the address is edited.
  Future<ServiceProfile> saveLogin(
    ServiceProfile profile, {
    required bool remember,
    required ServerLogin login,
    required bool forgetPrevious,
  }) async {
    final previous = library
        .profilesFor(profile.kind)
        .where((p) => p.key == profile.key)
        .firstOrNull;
    final hasLogin = previous?.rememberLogin == true;
    final save =
        remember && (login.username.isNotEmpty || login.secret.isNotEmpty);
    if (save || forgetPrevious) _invalidatePair(profile);
    try {
      if (save) {
        await logins.write(profile, login);
      } else if (hasLogin && forgetPrevious) {
        await logins.delete(profile);
      }
    } catch (_) {
      throw MusicError(save ? '无法安全保存登录。取消勾选即可仅连接本次。' : '无法删除已存登录，请解锁设备后重试');
    }
    return profile.copyWith(
      name: previous?.name,
      rememberLogin: save || (hasLogin && !forgetPrevious),
    );
  }

  /// Only on explicit request. Compares the two saved logins, not the active
  /// player or the accounts that most recently used these addresses.
  Future<AddressCheck> compareSaved(
    ServiceProfile a,
    ServiceProfile b, {
    void Function(bool Function() enable)? onVerified,
  }) async {
    final revision = _loginRevision;
    const unknown = AddressCheck.unknown;
    if (a.kind != b.kind ||
        !const {
          ServiceKind.plex,
          ServiceKind.jellyfin,
          ServiceKind.emby,
        }.contains(a.kind) ||
        !a.rememberLogin ||
        !b.rememberLogin) {
      return unknown;
    }

    String endpoint(ServiceProfile p) {
      final root = p.address.replaceFirst(RegExp(r'/+$'), '');
      return p.kind == ServiceKind.emby
          ? root.replaceFirst(RegExp(r'/emby$', caseSensitive: false), '')
          : root;
    }

    if (endpoint(a) == endpoint(b)) return unknown;
    bool stored(ServiceProfile p) => library
        .profilesFor(p.kind)
        .any((entry) => entry.key == p.key && entry.rememberLogin);
    try {
      if (!stored(a) || !stored(b)) return unknown;
      final left = await _savedIdentity(a);
      if (left == null || !stored(b)) return unknown;
      final right = await _savedIdentity(b);
      if (right == null || !stored(a) || !stored(b)) return unknown;
      if (left.instance != right.instance) {
        return AddressCheck.differentInstance;
      }
      if (left.account == null || right.account == null) return unknown;
      if (left.account != right.account) return AddressCheck.differentAccount;
      if (revision != _loginRevision) return unknown;
      if (_canPair(a, b)) {
        final proof = _proof(a, b, left.instance, left.account!);
        onVerified?.call(() {
          if (revision != _loginRevision || !stored(a) || !stored(b)) {
            return false;
          }
          library.writePreference(_pairKey, '${a.key}:${b.key}:$proof');
          ++_loginRevision;
          return true;
        });
      }
      return AddressCheck.verified;
    } catch (_) {
      // Never surface vault errors, response bodies or authentication details.
      return unknown;
    }
  }

  Future<({String instance, String? account})?> _savedIdentity(
    ServiceProfile profile,
  ) async {
    final login = await logins.read(profile);
    final base = Uri.parse(profile.address);
    final MusicServer server = profile.kind == ServiceKind.plex
        ? PlexClient(base: base, token: login.secret, client: _client)
        : MediaBrowserClient(
            kind: profile.kind,
            base: base,
            username: login.username,
            password: login.secret,
            isolatedDevice: true,
            client: _client,
          );
    try {
      await server.ping();
      if (server is MediaBrowserClient) return server.authenticatedIdentity;
      // Plex exposes the machine, but not the authenticated caller's ID.
      // Neither a matching token nor the owner's name proves that identity.
      final machine = await (server as PlexClient).machineIdentifier();
      return machine == null ? null : (instance: machine, account: null);
    } finally {
      server.close();
    }
  }

  Future<Playable> resolve(Track track) async {
    final active = _current;
    if (active == null) {
      throw const MusicError('请先选择音乐服务', issue: PlaybackIssue.account);
    }
    return active.gateway.resolve(track);
  }

  Map<String, String> streamHeaders(Track track, Uri uri) {
    final active = _current;
    if (active == null) throw const MusicError('当前服务已断开');
    return active.gateway.streamHeaders(track, uri);
  }

  Future<MusicConnection> probe(
    ServiceProfile profile, {
    String username = '',
    String secret = '',
    String otp = '',
    void Function(void Function() cancel)? onStart,
  }) async {
    final address = profile.address;
    final base = Uri.parse(address);
    final MusicServer? server = switch (profile.kind) {
      ServiceKind.subsonic || ServiceKind.navidrome => SubsonicClient(
        base: base,
        username: username,
        password: secret,
        client: _client,
      ),
      ServiceKind.jellyfin || ServiceKind.emby => MediaBrowserClient(
        kind: profile.kind,
        base: base,
        username: username,
        password: secret,
        client: _client,
      ),
      ServiceKind.audioStation => AudioStationClient(
        base: base,
        username: username,
        password: secret,
        otp: otp.trim(),
        client: _client,
      ),
      ServiceKind.plex => PlexClient(
        base: base,
        token: secret,
        client: _client,
      ),
      ServiceKind.webdav => WebDavClient(
        base: base,
        username: username,
        password: secret,
        client: _client,
      ),
      ServiceKind.local || ServiceKind.meting => null,
    };
    final meting = profile.kind == ServiceKind.meting && !profile.compatible
        ? MetingClient(endpoint: base, token: secret, client: _client)
        : null;
    final gateway = Gateway(
      () => address,
      client: _client,
      cachedPath: library.cachedPath,
      artworkCache: library.artworkCache,
      historyScope: profile.kind == ServiceKind.local ? profile.key : null,
      server: server,
      serverSource: profile.kind.serverSource ?? MusicSource.subsonic,
      aggregateMeting: profile.kind == ServiceKind.meting,
      loadPlaylistOrder: library.serverPlaylistOrder,
      savePlaylistOrder: library.setServerPlaylistOrder,
      discardPlaylistOrder: library.deleteServerPlaylistOrder,
      meting: meting,
    );
    onStart?.call(gateway.close);
    try {
      if (server != null) {
        await server.ping();
      } else if (profile.kind == ServiceKind.meting) {
        // A health page can answer 200 even if music requests are denied.
        await gateway.search(profile.source, '音乐');
      }
      // An older saved login for this URL may belong to a different user.
      // Only the form that actually saved this login may promote it to saved.
      final anonymous =
          username.isEmpty &&
          secret.isEmpty &&
          StartupAccess.direct.supports(profile);
      return (
        profile: profile,
        gateway: gateway,
        startup: anonymous ? StartupAccess.direct : StartupAccess.prompt,
      );
    } catch (_) {
      gateway.close();
      rethrow;
    }
  }

  void enter(MusicConnection connection) {
    final gateway = connection.gateway;
    final profile = connection.profile;
    try {
      // Use the identity the adapter actually authenticated, not the form
      // text. Two logins can share a username, or use aliases for one ID.
      final account =
          gateway.server?.accountScope ?? gateway.meting?.accountScope;
      final scope = account == null ? profile.key : '${profile.key}:$account';
      gateway.configurePlaylistScope(scope);
      library.rememberService(
        connection.profile,
        startup: connection.startup,
        historyScope: scope,
      );
      if (profile.kind != ServiceKind.local) {
        gateway.history ??= library.openHistory(scope, gateway.canAccess);
      }
    } catch (_) {
      if (!identical(_current?.gateway, connection.gateway)) {
        connection.gateway.close();
      }
      rethrow;
    }
    if (!identical(_current?.gateway, connection.gateway)) leave();
    _current = connection;
  }

  void leave() {
    _current?.gateway.close();
    _current = null;
  }
}
