import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/connections.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/server_logins.dart';
import 'package:openm/core/service.dart';
import 'package:openm/ui/saved_servers.dart';

class _Vault extends ServerLogins {
  final reads = <String>[];
  String? locked;
  @override
  Future<ServerLogin> read(ServiceProfile profile) async {
    reads.add(profile.key);
    if (locked == profile.key) throw StateError('locked');
    final host = Uri.parse(profile.address).host;
    return (username: 'same', secret: 'secret-$host');
  }
}

void main() {
  late Library db;
  late ClientConnections services;
  late _Vault vault;
  late http.Response Function(http.Request) reply;
  final requests = <http.Request>[];
  ServiceProfile save(ServiceKind kind, String host) {
    final p = ServiceProfile(kind, 'https://$host', rememberLogin: true);
    db.rememberService(p);
    return p;
  }

  setUp(() {
    final dir = Directory.systemTemp.createTempSync('address-test-');
    db = Library.open(dir);
    vault = _Vault();
    requests.clear();
    services = ClientConnections(
      db,
      logins: vault,
      client: () => MockClient((request) async {
        requests.add(request);
        return reply(request);
      }),
    );
    addTearDown(() {
      services.leave();
      db.dispose();
      dir.deleteSync(recursive: true);
    });
  });

  test('启动备用地址需主动授权、独立凭据及身份复核，拒绝登录不切换', () async {
    final a = save(ServiceKind.jellyfin, 'inside');
    final b = save(ServiceKind.jellyfin, 'outside');
    var mode = 'ok';
    var user = 'alice';
    reply = (r) {
      expect(jsonDecode(r.body)['Pw'], 'secret-${r.url.host}');
      if (r.url.host == 'inside') {
        if (mode == 'offline') throw const SocketException('offline');
        if (mode == 'tls') throw const HandshakeException('certificate');
        if (mode == 'denied') return http.Response('', 401);
      }
      return http.Response(
        jsonEncode({
          'User': {'Id': user},
          'ServerId': 'server',
          'AccessToken': 'token',
        }),
        200,
      );
    };
    late bool Function() enable;
    await services.compareSaved(a, b, onVerified: (action) => enable = action);
    expect(services.alternate(a), isNull);
    expect(enable(), isTrue);
    expect(services.alternate(b)?.key, a.key);
    Future<MusicConnection> open() => services.probeStartup(
      a,
      (username: 'same', secret: 'secret-inside'),
      cancelled: () => false,
      onStart: (_) {},
    );
    mode = 'offline';
    final backup = await open();
    expect(backup.profile.key, b.key);
    backup.gateway.close();
    user = 'changed';
    await expectLater(open(), throwsA(anything));
    expect(services.current, isNull);
    for (mode in ['denied', 'tls']) {
      requests.clear();
      vault.reads.clear();
      await expectLater(open(), throwsA(anything));
      expect(requests.single.url.host, 'inside');
      expect(vault.reads, isEmpty);
    }
    services.disablePair(a);
    expect(services.alternate(b), isNull);
    expect(enable(), isFalse);
  });

  for (final kind in [ServiceKind.jellyfin, ServiceKind.emby]) {
    test(
      '$kind authenticates separately and requires both server and user',
      () async {
        final a = save(kind, 'inside');
        final b = save(kind, 'outside');
        services.enter(await services.probe(ServiceProfile.local));
        final current = services.current;
        final original = db.savedProfiles.map((p) => p.key).toList();
        final second = <String, dynamic>{
          'ServerId': 'server',
          'User': {'Id': 'user'},
          'AccessToken': 'two',
        };
        reply = (req) => http.Response(
          jsonEncode(
            req.url.host == 'inside'
                ? {
                    'User': {'Id': 'user', 'ServerId': 'server'},
                    'AccessToken': 'one',
                  }
                : second,
          ),
          200,
        );
        expect(await services.compareSaved(a, b), AddressCheck.verified);
        expect(vault.reads, [a.key, b.key]);
        expect(requests.map((r) => r.url.host), ['inside', 'outside']);
        for (final r in requests) {
          expect(r.followRedirects, isFalse);
          expect(jsonDecode(r.body)['Pw'], 'secret-${r.url.host}');
          expect(r.headers.toString(), isNot(contains('Token=')));
        }
        expect(
          requests.first.headers.toString(),
          isNot(requests.last.headers.toString()),
        );
        second['ServerId'] = 'other';
        expect(
          await services.compareSaved(a, b),
          AddressCheck.differentInstance,
        );
        second['ServerId'] = 'server';
        second['User'] = {'Id': 'other'};
        expect(
          await services.compareSaved(a, b),
          AddressCheck.differentAccount,
        );
        second['User'] = {'Id': 'user', 'ServerId': 'conflict'};
        expect(await services.compareSaved(a, b), AddressCheck.unknown);
        second['User'] = {'Id': 'user'};
        second.remove('ServerId');
        expect(await services.compareSaved(a, b), AddressCheck.unknown);
        second['ServerId'] = 'server';
        second.remove('AccessToken');
        expect(await services.compareSaved(a, b), AddressCheck.unknown);
        expect(services.current?.gateway, same(current!.gateway));
        expect(db.savedProfiles.map((p) => p.key), original);
      },
    );
  }

  test(
    'Plex distinguishes machines, never infers caller from machine',
    () async {
      final a = save(ServiceKind.plex, 'inside');
      final b = save(ServiceKind.plex, 'outside');
      var outside = 'machine';
      reply = (req) => http.Response(
        jsonEncode({
          'MediaContainer': {
            if (req.url.path == '/identity')
              'machineIdentifier': req.url.host == 'inside'
                  ? 'machine'
                  : outside,
            'Directory': [
              {'type': 'artist', 'key': '1'},
            ],
          },
        }),
        200,
      );
      expect(await services.compareSaved(a, b), AddressCheck.unknown);
      expect(requests, hasLength(4));
      outside = 'another';
      expect(await services.compareSaved(a, b), AddressCheck.differentInstance);
      for (final r in requests) {
        expect(r.headers['X-Plex-Token'], 'secret-${r.url.host}');
      }
    },
  );

  test('no fallback to another login, no redirect or unsaved target', () async {
    final a = save(ServiceKind.plex, 'inside');
    final b = save(ServiceKind.plex, 'outside');
    expect(await services.compareSaved(a, a), AddressCheck.unknown);
    expect(
      await services.compareSaved(a, b.copyWith(rememberLogin: false)),
      AddressCheck.unknown,
    );
    expect(
      await services.compareSaved(
        a,
        ServiceProfile(ServiceKind.plex, 'https://third', rememberLogin: true),
      ),
      AddressCheck.unknown,
    );
    expect(vault.reads, isEmpty);
    vault.locked = a.key;
    expect(await services.compareSaved(a, b), AddressCheck.unknown);
    expect(requests, isEmpty);
    vault.locked = null;
    reply = (_) => http.Response('', 302, headers: {'Location': b.address});
    expect(await services.compareSaved(a, b), AddressCheck.unknown);
    expect(requests.single.url.host, 'inside');
    expect(requests.single.followRedirects, isFalse);
  });

  testWidgets(
    'Navidrome menu explains uncertainty without reading logins or networking',
    (tester) async {
      final a = save(ServiceKind.navidrome, 'inside');
      save(ServiceKind.navidrome, 'outside');
      await tester.pumpWidget(
        MaterialApp(home: SavedServers(services: services)),
      );
      await tester.tap(find.byTooltip('管理服务器').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('比对内外网地址'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(a.address));
      await tester.pumpAndSettle();
      expect(find.textContaining('无法确认'), findsOneWidget);
      expect(vault.reads, isEmpty);
      expect(requests, isEmpty);
      expect(services.current, isNull);
    },
  );
}
