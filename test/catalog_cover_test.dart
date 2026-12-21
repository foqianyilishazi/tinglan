import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/artwork_cache.dart';
import 'package:openm/core/editable_library.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/media_browser.dart';
import 'package:openm/core/music_server.dart';
import 'package:openm/core/plex.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/subsonic.dart';
import 'package:openm/core/track.dart';

class _Cache extends Fake implements ArtworkCache {
  int reads = 0;

  @override
  Future<Uint8List?> load(
    String scope,
    Track track,
    Future<Uint8List?> Function() fetch,
  ) {
    reads++;
    return fetch();
  }
}

void main() {
  final rejected = throwsA(isA<MusicError>());
  const address = 'https://music.example/proxy';
  final base = Uri.parse(address);
  for (final (kind, route) in [
    (ServiceKind.subsonic, '/proxy/rest/getCoverArt.view'),
    (ServiceKind.jellyfin, '/proxy/Items/42/Images/Primary'),
    (ServiceKind.emby, '/proxy/emby/Items/42/Images/Primary'),
    (ServiceKind.plex, '/proxy/library/metadata/42/thumb'),
  ]) {
    test('${kind.label}：只有同账号能取目录封面，目录编号与歌曲相同时仍不能播放或写入', () async {
      var requests = 0;
      Future<EditableLibrary> connect(String user) async {
        http.Client client() => MockClient((request) async {
          expect(request.url.origin, base.origin);
          expect(request.followRedirects, isFalse);
          if (request.url.path.endsWith('/Users/AuthenticateByName')) {
            return http.Response(
              jsonEncode({
                'User': {'Id': user},
                'AccessToken': 'mock-session',
              }),
              200,
            );
          }
          requests++;
          expect(user, 'first');
          expect(request.method, 'GET');
          expect(request.url.path, route);
          if (kind == ServiceKind.subsonic) {
            expect(request.url.queryParameters['id'], '42');
          }
          return http.Response.bytes(
            [7, 8],
            200,
            headers: {'content-type': 'image/png'},
          );
        });
        final EditableLibrary server = switch (kind) {
          ServiceKind.plex => PlexClient(
            base: base,
            token: 'fixture-$user',
            client: client,
          ),
          ServiceKind.subsonic => SubsonicClient(
            base: base,
            username: user,
            password: 'fixture',
            client: client,
          ),
          _ => MediaBrowserClient(
            kind: kind,
            base: base,
            username: user,
            password: 'fixture',
            client: client,
          ),
        };
        addTearDown(server.close);
        if (server is MediaBrowserClient) await server.ping();
        return server;
      }

      final server = await connect('first');
      final other = await connect('second');
      final cache = _Cache();
      Gateway gateway(EditableLibrary client) {
        final gateway = Gateway(
          () => address,
          server: client,
          artworkCache: cache,
          cachedPath: (_) => fail('不应尝试从离线音频缓存播放封面'),
          historyScope: 'shared-test',
        );
        addTearDown(gateway.close);
        return gateway;
      }

      final active = gateway(server);
      final switched = gateway(other);
      final cover = CatalogCover(server, '42', '唱片', '42');
      final song = Track(
        id: '${server.accountScope}:42',
        source: server.source,
        title: '歌曲',
        artist: '歌手',
      );
      expect(active.canAccess(song), isTrue);
      expect(active.canAccess(cover), isFalse);
      expect(active.canAccessArtwork(cover), isTrue);
      expect(await active.artwork(cover), [7, 8]);
      expect(await active.artwork(cover), [7, 8]);
      expect(switched.canAccessArtwork(cover), isFalse);
      expect(await switched.artwork(cover), isNull);
      expect(await other.artwork(cover), isNull);
      expect(
        await active.artwork(CatalogCover(server, '42', '', null)),
        isNull,
      );
      expect(cache.reads, 1);
      expect(
        await active.artwork(
          CatalogCover(server, '42', '', 'https://invalid.example/img'),
        ),
        isNull,
      );
      await expectLater(active.resolve(cover), rejected);
      await expectLater(active.lyrics(cover), rejected);
      await expectLater(server.resolve(cover), rejected);
      expect(await server.lyrics(cover), isNull);
      await expectLater(server.setStarred(cover, true), rejected);
      await expectLater(server.createPlaylist('新歌单', song: cover), rejected);
      expect(server.starsRevision.value, 0);
      expect(server.playlistsRevision.value, 0);
      server.close();
      expect(active.canAccessArtwork(cover), isFalse);
      expect(await active.artwork(cover), isNull);
      expect(await server.artwork(cover), isNull);
      expect(requests, 1);
    });
  }
}
