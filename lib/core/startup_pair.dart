part of 'connections.dart';

const _pairKey = 'verifiedStartupPair';

bool _canPair(ServiceProfile a, ServiceProfile b) =>
    (a.kind == ServiceKind.jellyfin || a.kind == ServiceKind.emby) &&
    a.kind == b.kind &&
    a.key != b.key &&
    a.rememberLogin &&
    b.rememberLogin &&
    Uri.parse(a.address).scheme == 'https' &&
    Uri.parse(b.address).scheme == 'https';

String _proof(
  ServiceProfile a,
  ServiceProfile b,
  String instance,
  String account,
) => sha256
    .convert(
      utf8.encode(
        jsonEncode([
          [a.key, b.key]..sort(),
          instance,
          account,
        ]),
      ),
    )
    .toString();

extension StartupPair on ClientConnections {
  ServiceProfile? alternate(ServiceProfile profile) {
    final parts = library.readPreference(_pairKey)?.split(':');
    if (parts == null ||
        parts.length != 3 ||
        !parts.take(2).contains(profile.key)) {
      return null;
    }
    return library
        .profilesFor(profile.kind)
        .where((p) => parts.take(2).contains(p.key) && _canPair(profile, p))
        .firstOrNull;
  }

  void _invalidatePair(ServiceProfile profile) {
    ++_loginRevision;
    if (library
            .readPreference(_pairKey)
            ?.split(':')
            .take(2)
            .contains(profile.key) ==
        true) {
      library.writePreference(_pairKey, null);
    }
  }

  void disablePair(ServiceProfile profile) => _invalidatePair(profile);

  // Startup only. Never send primary credentials to the other endpoint or
  // transfer playback, cache ownership, history, or a pending write.
  Future<MusicConnection> probeStartup(
    ServiceProfile profile,
    ServerLogin login, {
    required bool Function() cancelled,
    required void Function(void Function()) onStart,
    Duration limit = const Duration(seconds: 12),
  }) async {
    const rejected = MusicError('备用地址身份无法确认，请手动连接');
    final revision = _loginRevision;
    bool stale() =>
        cancelled() || current != null || revision != _loginRevision;
    Future<MusicConnection> attempt(
      ServiceProfile target,
      ServerLogin credentials,
    ) async {
      if (stale()) throw rejected;
      void Function()? close;
      final connection =
          await probe(
            target,
            username: credentials.username,
            secret: credentials.secret,
            onStart: (cancel) {
              close = cancel;
              onStart(cancel);
            },
          ).timeout(
            limit,
            onTimeout: () {
              close?.call();
              throw const MusicError(
                '连接音乐服务超时，请重试',
                issue: PlaybackIssue.timeout,
              );
            },
          );
      if (stale()) {
        connection.gateway.close();
        throw rejected;
      }
      return connection;
    }

    try {
      return await attempt(profile, login);
    } on MusicError catch (e) {
      if (stale() ||
          (e.issue != PlaybackIssue.connection &&
              e.issue != PlaybackIssue.timeout)) {
        rethrow;
      }
      final other = alternate(profile);
      if (other == null) rethrow;
      final credentials = await logins.read(other).timeout(limit);
      if (credentials.username.isEmpty || credentials.secret.isEmpty) {
        throw rejected;
      }
      final result = await attempt(other, credentials);
      try {
        final server = result.gateway.server;
        final id = server is MediaBrowserClient
            ? server.authenticatedIdentity
            : null;
        if (id == null ||
            alternate(profile)?.key != other.key ||
            library.readPreference(_pairKey)?.split(':').last !=
                _proof(profile, other, id.instance, id.account)) {
          throw rejected;
        }
        return result;
      } catch (_) {
        result.gateway.close();
        rethrow;
      }
    }
  }
}
