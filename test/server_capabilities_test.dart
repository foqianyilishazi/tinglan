import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/connections.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/plex.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/track.dart';
import 'package:openm/main.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/ui/now_playing.dart';
import 'package:openm/ui/shell.dart';
import 'package:openm/ui/tracks.dart';

import 'data_test.dart' show makeWave;

const _host = 'https://music.example';
const _phone = Size(390, 844);
const _desktop = Size(1152, 720);

class _Player extends Fake with ChangeNotifier implements Player {
  @override
  Track? current;
  @override
  List<Track> get tracks => [?current];
  @override
  int get index => current == null ? -1 : 0;
  @override
  bool get busy => false;
  @override
  bool get playing => false;
  @override
  String? get error => null;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => const Duration(minutes: 2);
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  RepeatMode get repeat => RepeatMode.off;
  @override
  Future<void> start(
    List<Track> tracks,
    int index, {
    Duration initialPosition = Duration.zero,
    RepeatMode? initialRepeat,
  }) async {
    current = tracks[index];
    notifyListeners();
  }
}

http.Response _json(Map body) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), 200);

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _menu(WidgetTester tester, String action) async {
  await _tap(tester, find.byTooltip('歌曲选项'));
  await _tap(tester, find.text(action));
}

// Model independent permission changes while keeping the real playlist
// parsing, authorization, write locks and HTTP requests in the test.
class _RestrictedPlex extends PlexClient {
  _RestrictedPlex(MockClientHandler handler)
    : super(
        base: Uri.parse(_host),
        token: 'fixture',
        client: () => MockClient(handler),
      );

  @override
  bool canCreatePlaylist = true;
  @override
  bool canEditPlaylists = true;
}

class _Pms {
  final writes = <http.Request>[];
  int listReads = 0;
  bool empty = false;

  Future<http.Response> respond(http.Request request) async {
    if (request.method != 'GET') {
      writes.add(request);
      return http.Response('', 204);
    }
    final path = request.url.path;
    if (path.endsWith('/thumb')) return http.Response('', 404);
    if (path == '/playlists') listReads++;
    const song = {'ratingKey': '9', 'type': 'track', 'title': '潮汐'};
    return _json({
      'MediaContainer': switch (path) {
        '/library/sections' => {
          'machineIdentifier': 'home',
          'Directory': [
            {'key': '1', 'type': 'artist'},
          ],
        },
        '/library/sections/1/all' || '/library/metadata/9' => {
          'Metadata': [song],
        },
        '/playlists' => {
          'Metadata': [
            if (!empty) ...[
              {
                'ratingKey': '7',
                'title': '通勤',
                'playlistType': 'audio',
                'smart': false,
              },
              {
                'ratingKey': '8',
                'title': '自动歌单',
                'playlistType': 'audio',
                'smart': true,
              },
            ],
          ],
        },
        _ => fail('Unexpected PMS request: $path'),
      },
    });
  }
}

class _Dav {
  _Dav(this.folders);
  final int folders;
  final calls = <(String, String?, String)>[];

  Future<http.Response> respond(http.Request request) async {
    final path = request.url.path;
    calls.add((request.method, request.headers['depth'], path));
    String entry(String href) =>
        '<response><href>$href</href><propstat><prop><resourcetype>'
        '${href.endsWith('/') ? '<collection/>' : ''}'
        '</resourcetype></prop><status>HTTP/1.1 200 OK</status>'
        '</propstat></response>';
    final children = path == '/Music/'
        ? [for (var i = 0; i < folders; i++) entry('band$i/')]
        : [entry('Rain.mp3')];
    return http.Response(
      '<multistatus xmlns="DAV:">${entry(path)}${children.join()}</multistatus>',
      207,
    );
  }
}

void main() {
  late Directory dir;
  late Library db;
  late _Player player;
  late _Pms pms;
  final plex = ServiceProfile(ServiceKind.plex, _host);
  final dsm = ServiceProfile(ServiceKind.audioStation, _host);
  final webdav = ServiceProfile(ServiceKind.webdav, '$_host/Music/');

  setUp(() {
    dir = Directory.systemTemp.createTempSync('openm-capabilities-');
    db = Library.open(dir);
    player = _Player();
    pms = _Pms();
  });
  tearDown(() {
    player.dispose();
    db.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<void> showShell(
    WidgetTester tester,
    Size size,
    ServiceProfile profile,
    Gateway gateway,
  ) async {
    addTearDown(gateway.close);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      OpenM(
        home: Shell(
          key: ObjectKey(gateway),
          library: db,
          player: player,
          service: profile,
          gateway: gateway,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<Gateway> connect(
    WidgetTester tester,
    ServiceProfile profile,
    MockClientHandler handler, {
    Size size = _phone,
  }) async {
    final services = ClientConnections(db, client: () => MockClient(handler));
    final session = await services.probe(
      profile,
      username: profile == dsm ? 'listener' : '',
      secret: profile == webdav ? '' : 'fixture',
    );
    await showShell(tester, size, profile, session.gateway);
    return session.gateway;
  }

  for (final size in [_phone, _desktop]) {
    for (final legacy in [true, false]) {
      testWidgets('DSM $size：${legacy ? '旧版歌单只读' : '有目录和评分但无歌单'}，首页与曲库一致', (
        tester,
      ) async {
        final writes = <Map<String, String>>[];
        await connect(tester, dsm, (request) async {
          final query = request.url.queryParameters;
          final api = query['api'];
          if (request.method != 'GET' && api != 'SYNO.API.Auth') {
            writes.add(request.bodyFields);
            expect(query['method'], 'setrating');
            return _json({'success': true});
          }
          final data = switch (api) {
            'SYNO.API.Info' => {
              for (final entry in {
                'SYNO.API.Auth': 6,
                'SYNO.AudioStation.Song': legacy ? 2 : 3,
                'SYNO.AudioStation.Search': 1,
                'SYNO.AudioStation.Stream': 2,
                if (legacy) 'SYNO.AudioStation.Playlist': 2,
                if (!legacy) 'SYNO.AudioStation.Artist': 3,
                if (!legacy) 'SYNO.AudioStation.Album': 3,
              }.entries)
                entry.key: {'path': 'entry.cgi', 'maxVersion': entry.value},
            },
            'SYNO.API.Auth' => {'sid': 'fixture'},
            'SYNO.AudioStation.Song' => {
              'songs': [
                {'id': 'music_1', 'title': '晨曦'},
              ],
            },
            'SYNO.AudioStation.Playlist' => {
              'playlists': [
                {
                  'id': 'playlist_personal_normal/1',
                  'owner': 'listener',
                  'name': '清晨',
                },
              ],
            },
            _ => fail('Unexpected DSM request: $api'),
          };
          return _json({'success': true, 'data': data});
        }, size: size);
        void checkSections() {
          expect(find.text('播放列表'), legacy ? findsOneWidget : findsNothing);
          for (final label in ['专辑', '艺术家', '我的收藏']) {
            expect(find.text(label), legacy ? findsNothing : findsOneWidget);
          }
        }

        checkSections();
        expect(find.text('最近添加'), legacy ? findsNothing : findsOneWidget);
        if (legacy) {
          await _tap(tester, find.text('播放列表'));
          expect(find.text('清晨'), findsOneWidget);
          expect(find.byTooltip('新建服务器歌单'), findsNothing);
          expect(find.byTooltip('管理服务器歌单'), findsNothing);
        }
        await _tap(tester, find.text('全部音乐'));
        checkSections();
        await _tap(tester, find.byTooltip('歌曲选项'));
        expect(find.text('加入服务器歌单'), findsNothing);
        expect(find.text('加入本机歌单'), findsOneWidget);
        expect(find.text('收藏到服务器'), legacy ? findsNothing : findsOneWidget);
        if (!legacy) {
          await _tap(tester, find.text('收藏到服务器'));
          expect(find.textContaining('5 星'), findsOneWidget);
          expect(writes, isEmpty);
          await _tap(tester, find.text('取消'));
          expect(writes, isEmpty);
          await _menu(tester, '收藏到服务器');
          await _tap(tester, find.text('修改评分并收藏'));
          expect(writes, [
            {'id': 'music_1', 'rating': '5'},
          ]);
        } else {
          await _tap(tester, find.text('加入本机歌单'));
          await _tap(tester, find.text('新建歌单'));
          await tester.enterText(find.byType(TextFormField), '本机清晨');
          await _tap(tester, find.text('创建'));
          expect(db.playlists.single.count, 1);
          expect(writes, isEmpty);
        }
      });
    }
  }

  testWidgets('Plex：列表与播放器先说明评分影响，取消不写，确认后两处同步', (tester) async {
    await connect(tester, plex, pms.respond, size: _desktop);
    await _tap(tester, find.text('全部音乐'));
    await _tap(tester, find.byTooltip('收藏到服务器'));
    expect(find.textContaining('10 分'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    expect(pms.writes, isEmpty);
    await _tap(tester, find.byType(SongRow));
    await _tap(
      tester,
      find.descendant(of: find.byType(MiniPlayer), matching: find.text('潮汐')),
    );
    await _tap(tester, find.byTooltip('收藏到服务器'));
    expect(find.textContaining('不会恢复原评分'), findsOneWidget);
    expect(pms.writes, isEmpty);
    await _tap(tester, find.text('修改评分并收藏'));
    expect(pms.writes.single.url.queryParameters['rating'], '10');
    await _tap(tester, find.byTooltip('收起播放器'));
    await _tap(tester, find.byTooltip('取消服务器收藏'));
    expect(find.text('取消收藏并清除评分？'), findsOneWidget);
    expect(pms.writes, hasLength(1));
    await _tap(tester, find.text('清除评分'));
    expect(
      pms.writes.map(
        (r) => (r.method, r.url.path, r.url.queryParameters['rating']),
      ),
      [('PUT', '/:/rate', '10'), ('PUT', '/:/rate', '-1')],
    );
    expect(find.byTooltip('收藏到服务器'), findsOneWidget);
  });

  testWidgets('Plex：双倍字号小屏在确认评分期间断开，旧弹窗不写入', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final gateway = await connect(
      tester,
      plex,
      pms.respond,
      size: const Size(320, 568),
    );
    await _tap(tester, find.text('全部音乐'));
    await _menu(tester, '收藏到服务器');
    expect(find.textContaining('10 分'), findsOneWidget);
    gateway.close();
    await _tap(tester, find.text('修改评分并收藏'));
    expect(pms.writes, isEmpty);
    expect(find.text('已收藏到服务器'), findsNothing);
  });

  testWidgets('Plex：空列表不提供空建按钮，只能从歌曲菜单携带首曲创建', (tester) async {
    pms.empty = true;
    await connect(tester, plex, pms.respond);
    await _tap(tester, find.text('播放列表'));
    expect(find.byTooltip('新建服务器歌单'), findsNothing);
    expect(find.textContaining('请从歌曲菜单'), findsOneWidget);
    await _tap(tester, find.text('全部音乐'));
    await _menu(tester, '加入服务器歌单');
    await _tap(tester, find.text('新建服务器歌单'));
    await tester.enterText(find.byType(TextFormField), '海边');
    expect(pms.writes, isEmpty);
    await _tap(tester, find.text('创建'));
    final request = pms.writes.single;
    expect((request.method, request.url.path), ('POST', '/playlists'));
    expect(request.url.queryParameters['title'], '海边');
    expect(
      request.url.queryParameters['uri'],
      'server://home/com.plexapp.plugins.library/library/metadata/9',
    );
  });

  for (final create in [true, false]) {
    testWidgets('独立权限：只允许${create ? '新建' : '编辑'}，确认期间撤权不发送请求', (tester) async {
      final client = _RestrictedPlex(pms.respond)
        ..canCreatePlaylist = create
        ..canEditPlaylists = !create;
      addTearDown(client.close);
      await client.ping();
      await showShell(
        tester,
        _phone,
        plex,
        Gateway(() => _host, server: client),
      );
      await _tap(tester, find.text('全部音乐'));
      Future<void> choose() async {
        await _menu(tester, '加入服务器歌单');
        expect(find.text('自动歌单'), findsNothing);
        expect(find.text('新建服务器歌单'), create ? findsOneWidget : findsNothing);
        expect(find.text('通勤'), create ? findsNothing : findsOneWidget);
        if (create) {
          await _tap(tester, find.text('新建服务器歌单'));
          await tester.enterText(find.byType(TextFormField), '新歌单');
        }
      }

      await choose();
      expect(pms.listReads, create ? 0 : 1);
      client.canCreatePlaylist = !create;
      client.canEditPlaylists = create;
      await _tap(tester, find.text(create ? '创建' : '通勤'));
      expect(pms.writes, isEmpty);
      expect(client.playlistsRevision.value, 0);
      client.canCreatePlaylist = create;
      client.canEditPlaylists = !create;
      await choose();
      await _tap(tester, find.text(create ? '创建' : '通勤'));
      expect(pms.listReads, create ? 0 : 2);
      final write = pms.writes.single;
      expect((
        write.method,
        write.url.path,
      ), create ? ('POST', '/playlists') : ('PUT', '/playlists/7/items'));
      expect(client.playlistsRevision.value, 1);
    });
  }

  testWidgets('Plex：换账号后旧缓存可离线播放及加入本机歌单，但没有服务器写操作', (tester) async {
    final services = ClientConnections(
      db,
      client: () => MockClient(pms.respond),
    );
    addTearDown(services.leave);
    services.enter(await services.probe(plex, secret: 'first'));
    final previous = services.current!.gateway;
    final song = (await previous.server!.randomSongs()).single;
    final path = db.cachePath(song);
    makeWave(dir).copySync(path);
    db.cacheTrack(song, path);
    services.enter(await services.probe(plex, secret: 'second'));
    final gateway = services.current!.gateway;
    expect(previous.server!.closed, isTrue);
    expect(gateway.canAccess(song), isFalse);
    final cached = await tester.runAsync(() => gateway.resolve(song));
    expect(cached?.uri.toFilePath(), path);
    await tester.pumpWidget(
      OpenM(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              Songs(
                [song],
                player,
                library: db,
                gateway: gateway,
                onRemoveFromServer: (_) => fail('wrong account'),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('收藏到服务器'), findsNothing);
    await _tap(tester, find.byTooltip('歌曲选项'));
    for (final label in ['收藏到服务器', '取消服务器收藏', '加入服务器歌单', '从服务器歌单移除']) {
      expect(find.text(label), findsNothing);
    }
    expect(find.text('加入本机歌单'), findsOneWidget);
    expect(find.text('删除缓存'), findsOneWidget);
    await _tap(tester, find.text('加入本机歌单'));
    await _tap(tester, find.text('新建歌单'));
    await tester.enterText(find.byType(TextFormField), '离线收藏');
    await _tap(tester, find.text('创建'));
    expect(db.playlists.single.count, 1);
    expect(pms.writes, isEmpty);
  });

  testWidgets('WebDAV：首页、查看索引、返回和筛选不扫描；点击同步才逐层只读遍历', (tester) async {
    final dav = _Dav(1);
    final gateway = await connect(tester, webdav, dav.respond);
    const root = ('PROPFIND', '1', '/Music/');
    const child = ('PROPFIND', '1', '/Music/band0/');
    expect(find.text('WebDAV 音乐目录'), findsOneWidget);
    expect(dav.calls, [root]);
    await _tap(tester, find.byTooltip('同步曲库'));
    expect(find.textContaining('逐层只读扫描'), findsOneWidget);
    expect(db.serverIndex.status(webdav.key, gateway.server!), isNull);
    expect(dav.calls, [root]);
    await _tap(tester, find.text('开始同步'));
    expect(dav.calls, [root, root, child]);
    expect(db.serverIndex.status(webdav.key, gateway.server!)?.count, 1);
    expect(find.text('Rain'), findsOneWidget);
    await _tap(tester, find.byTooltip('返回在线曲库'));
    await _tap(tester, find.byTooltip('同步曲库'));
    expect(find.text('更新索引'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'not found');
    await tester.pumpAndSettle();
    expect(find.text('Rain'), findsNothing);
    expect(dav.calls, [root, root, child]);
  });

  testWidgets('WebDAV：输入、空白提交不查询；非空提交最多访问 24 个目录且不建索引', (tester) async {
    final dav = _Dav(27);
    final gateway = await connect(tester, webdav, dav.respond, size: _desktop);
    await _tap(tester, find.byTooltip('搜索音乐目录'));
    await tester.enterText(find.byType(TextField), '   ');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Rain');
    await tester.pumpAndSettle();
    expect(dav.calls, [('PROPFIND', '1', '/Music/')]);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('Rain'), findsWidgets);
    expect(dav.calls, hasLength(1 + 24));
    expect(dav.calls.skip(1).toSet(), hasLength(24));
    expect(dav.calls.every((r) => r.$1 == 'PROPFIND' && r.$2 == '1'), isTrue);
    expect(db.serverIndex.status(webdav.key, gateway.server!), isNull);
  });
}
