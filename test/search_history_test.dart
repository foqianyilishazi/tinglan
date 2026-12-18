import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/playlist_order.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/subsonic.dart';
import 'package:openm/core/track.dart';
import 'package:openm/main.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/ui/search.dart';
import 'package:openm/ui/server_library.dart';
import 'package:openm/ui/tracks.dart';

class _Player extends Fake with ChangeNotifier implements Player {
  @override
  List<Track> tracks = [];
  @override
  int index = -1;
  @override
  Track? get current => index < 0 ? null : tracks[index];
  @override
  Future<void> start(
    List<Track> tracks,
    int index, {
    Duration initialPosition = Duration.zero,
    RepeatMode? initialRepeat,
  }) async {
    this.tracks = tracks;
    this.index = index;
    notifyListeners();
  }
}

class _Gateway extends Gateway {
  _Gateway({super.historyScope, super.server})
    : super(() => 'https://music.example');
  final requests = <String>[];
  @override
  Future<List<Track>> search(MusicSource source, String keyword) async {
    requests.add(keyword);
    return [];
  }

  @override
  Future<Uint8List?> artwork(Track track) async => null;
}

void main() {
  late Directory dir;
  late Library library;
  late _Player player;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('openm-search');
    library = Library.open(dir);
    player = _Player();
  });
  tearDown(() {
    player.dispose();
    library.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<void> show(WidgetTester tester, Widget body) async {
    await tester.pumpWidget(OpenM(home: Scaffold(body: body)));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  const source = MusicSource.kugou;
  SearchPage search(Gateway gateway) => SearchPage(
    gateway: gateway,
    library: library,
    player: player,
    initialSource: source,
  );

  testWidgets('搜索词仅在提交时记录，历史回填不发送，删除、清空与取消按服务及音源隔离', (tester) async {
    final gateway = _Gateway(historyScope: 'first');
    addTearDown(gateway.close);
    library.rememberSearch('second', source, '其他账号');
    library.rememberSearch('first', MusicSource.tencent, '另一音源');
    await show(tester, search(gateway));
    final field = find.byType(TextField);
    expect(find.text('搜索历史'), findsNothing);
    await tester.enterText(field, '  ');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.enterText(field, '  August  ');
    await tester.pumpAndSettle();
    expect(gateway.requests, isEmpty);
    expect(library.searchHistory('first', source), isEmpty);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(gateway.requests, ['August']);
    await tap(tester, find.byTooltip('清空搜索'));
    expect(find.text('其他账号'), findsNothing);
    expect(find.text('另一音源'), findsNothing);
    await tap(tester, find.text('August'));
    expect(tester.widget<TextField>(field).controller!.text, 'August');
    expect(gateway.requests, ['August']);
    await tester.enterText(field, '夜空');
    await tester.pumpAndSettle();
    await tap(tester, find.text('搜索酷狗音乐'));
    await tap(tester, find.byTooltip('清空搜索'));
    expect(library.searchHistory('first', source), ['夜空', 'August']);
    await tap(tester, find.byTooltip('删除「August」'));
    expect(library.searchHistory('first', source), ['夜空']);
    await tap(tester, find.text('清空'));
    await tap(tester, find.text('取消'));
    expect(find.text('夜空'), findsOneWidget);
    await tap(tester, find.text('清空'));
    await tap(tester, find.text('确认清空'));
    expect(find.text('搜索历史'), findsNothing);
    await tap(tester, find.text('QQ 音乐'));
    expect(find.text('另一音源'), findsOneWidget);
    expect(library.searchHistory('second', source), ['其他账号']);
    expect(gateway.requests, ['August', '夜空']);
  });

  testWidgets('本地库无远程地址也能记录提交，输入和回填不会写入', (tester) async {
    final scope = ServiceProfile.local.key;
    final gateway = Gateway(() => '', historyScope: scope);
    addTearDown(gateway.close);
    await show(
      tester,
      SearchPage(
        gateway: gateway,
        library: library,
        player: player,
        initialSource: MusicSource.local,
        service: ServiceProfile.local,
      ),
    );
    final field = find.byType(TextField);
    await tester.enterText(field, '本地');
    await tester.pumpAndSettle();
    expect(library.searchHistory(scope, MusicSource.local), isEmpty);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('清空搜索'));
    expect(library.searchHistory(scope, MusicSource.local), ['本地']);
    await tap(tester, find.text('本地'));
    await tester.enterText(field, '仅输入');
    await tester.pumpAndSettle();
    expect(library.searchHistory(scope, MusicSource.local), ['本地']);
  });

  testWidgets('窄屏大字展示长词，断开后的旧网关不展示或写入历史', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final gateway = _Gateway(historyScope: 'first');
    final long = '长词' * 60;
    library.rememberSearch('first', source, long);
    await show(tester, search(gateway));
    expect(find.text(long), findsOneWidget);
    expect(tester.takeException(), isNull);
    gateway.close();
    await show(tester, search(gateway));
    expect(find.text('搜索历史'), findsNothing);
    await tester.enterText(find.byType(TextField), '不保存');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(library.searchHistory('first', source), [long]);
    expect(gateway.requests, isEmpty);
  });

  testWidgets('本机歌单按歌名、歌手、专辑筛选；保留排序，清除不改变已播放队列', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    final id = library.createPlaylist('晨跑');
    for (final song in const [
      Track(id: '1', title: 'Ocean', artist: 'A', source: MusicSource.netease),
      Track(id: '2', title: '星辰', artist: 'Ocean', source: MusicSource.netease),
      Track(
        id: '3',
        title: '远方',
        artist: 'B',
        album: 'OCEAN',
        source: MusicSource.netease,
      ),
      Track(id: '4', title: '夜空', artist: 'C', source: MusicSource.netease),
    ]) {
      library.addToPlaylist(id, song);
    }
    library.setPlaylistOrder(id, PlaylistOrder.newest);
    await show(tester, CustomScrollView(slivers: [Playlists(library, player)]));
    await tap(tester, find.text('晨跑'));
    await tap(tester, find.byTooltip('歌单内搜索'));
    final field = find.byType(TextField);
    await tester.enterText(field, '  oCean ');
    await tester.pumpAndSettle();
    expect(find.text('3 / 4 首'), findsOneWidget);
    await tap(tester, find.text('播放结果'));
    expect(player.tracks.map((t) => t.id), ['3', '2', '1']);
    await tester.enterText(field, '找不到');
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(find.text('歌单里没有匹配的歌曲。'), findsOneWidget);
    await tap(tester, find.byTooltip('清空歌单搜索'));
    await tap(tester, find.byTooltip('关闭歌单搜索'));
    expect(find.text('播放全部 · 4 首'), findsOneWidget);
    expect(player.tracks.map((t) => t.id), ['3', '2', '1']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('WebDAV 只在已加载歌单过滤，保留重复项且点播索引基于筛选结果', (tester) async {
    const a = Track(
      id: 'a',
      title: '海风',
      artist: '',
      source: MusicSource.webdav,
    );
    const b = Track(
      id: 'b',
      title: '星辰',
      artist: '',
      source: MusicSource.webdav,
    );
    const c = Track(
      id: 'c',
      title: '海浪',
      artist: '',
      source: MusicSource.webdav,
    );
    final gateway = _Gateway(historyScope: 'dav');
    addTearDown(gateway.close);
    var loads = 0;
    await show(
      tester,
      PlaylistDetail(
        list: const ServerPlaylist(id: 'p', name: '放松.m3u8'),
        load: (_) async {
          loads++;
          return [a, b, c, a];
        },
        onBack: () {},
        gateway: gateway,
        library: library,
        player: player,
      ),
    );
    await tap(tester, find.byTooltip('歌单内搜索'));
    await tester.enterText(find.byType(TextField), '海');
    await tester.pumpAndSettle();
    await tap(tester, find.byType(SongRow).last);
    expect(player.index, 2);
    expect(player.tracks, [a, c, a]);
    expect(loads, 1);
    expect(gateway.requests, isEmpty);
    expect(library.searchHistory('dav', MusicSource.webdav), isEmpty);
  });

  testWidgets('Navidrome 筛选、排序后精确移除第二次收录，刷新保留筛选；队列不变', (tester) async {
    final items = ['Air', 'Beach', 'Bird', 'Beach'];
    int? removed;
    final calls = <String>[];
    const playlist = {'id': 'p', 'name': '海岸', 'owner': 'guest'};
    final client = SubsonicClient(
      base: Uri.parse('https://music.example'),
      username: 'guest',
      password: 'dummy',
      client: () => MockClient((request) async {
        final method = request.url.pathSegments.last;
        calls.add(method);
        if (method == 'updatePlaylist.view') {
          removed = int.parse(
            request.url.queryParameters['songIndexToRemove']!,
          );
          items.removeAt(removed!);
        }
        final payload = switch (method) {
          'getPlaylists.view' => {
            'playlists': {
              'playlist': [playlist],
            },
          },
          'getPlaylist.view' => {
            'playlist': {
              ...playlist,
              'entry': [
                for (final name in items) {'id': name, 'title': name},
              ],
            },
          },
          'updatePlaylist.view' => <String, Object>{},
          _ => fail('意外请求：$method'),
        };
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'subsonic-response': {'status': 'ok', ...payload},
            }),
          ),
          200,
        );
      }),
    );
    final gateway = _Gateway(server: client);
    addTearDown(gateway.close);
    await show(
      tester,
      PlaylistDetail(
        list: (await client.playlists()).single,
        load: client.playlistSongs,
        onBack: () {},
        gateway: gateway,
        library: library,
        player: player,
      ),
    );
    await tap(tester, find.byTooltip('歌单内搜索'));
    await tester.enterText(find.byType(TextField), 'b');
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('歌单排序'));
    await tap(tester, find.text('按歌曲名倒序'));
    expect(calls, ['getPlaylists.view', 'getPlaylist.view']);
    await tap(tester, find.text('播放结果'));
    await tap(tester, find.byTooltip('歌曲选项').last);
    await tap(tester, find.text('从服务器歌单移除'));
    expect(removed, isNull);
    await tap(tester, find.text('移除'));
    expect(removed, 3);
    expect(find.text('2 / 3 首'), findsOneWidget);
    expect(player.tracks.map((t) => t.title), ['Bird', 'Beach', 'Beach']);
  });
}
