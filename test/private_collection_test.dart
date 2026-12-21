import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/music_server.dart';
import 'package:openm/core/play_counts.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/track.dart';
import 'package:openm/main.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/ui/search.dart';
import 'package:sqlite3/sqlite3.dart';

class _Player extends Fake implements Player {
  @override
  Track? get current => null;
}

class _Server extends Fake implements IndexableServer {
  _Server(this.accountScope);
  @override
  final String accountScope;
  @override
  MusicSource get source => MusicSource.webdav;
  @override
  bool closed = false;
  @override
  void close() => closed = true;
  @override
  bool owns(Track track) =>
      track.source == source && track.id.startsWith('$accountScope:');
  int scans = 0;
  @override
  Future<void> scanIndex({
    required bool Function() cancelled,
    required void Function(List<Track>) onBatch,
  }) async {
    scans++;
    onBatch([
      for (var i = 0; i < 105; i++)
        Track(
          id: '$accountScope:$i',
          title: '$accountScope song $i',
          artist: 'artist',
          album: 'Night',
          source: source,
        ),
    ]);
  }
}

void main() {
  late Directory home;
  late Library db;
  final service = ServiceProfile(ServiceKind.webdav, 'https://dav.example');
  setUp(() {
    home = Directory.systemTemp.createTempSync('openm-private-');
    db = Library.open(home)..dispose();
    final raw = sqlite3.open('${home.path}/library.sqlite');
    final id = '${'a' * 64}.mp3';
    File('${home.path}/music/$id').writeAsBytesSync([1]);
    raw.execute('INSERT INTO tracks VALUES(?,?,?,NULL,NULL,0,0)', [
      id,
      'Night local',
      'local artist',
    ]);
    raw.dispose();
    db = Library.open(home);
  });
  tearDown(() {
    db.dispose();
    home.deleteSync(recursive: true);
  });

  Gateway login(_Server client) {
    final g = Gateway(() => service.address, server: client);
    final scope = '${service.key}:${client.accountScope}';
    db.rememberService(service, historyScope: scope);
    g.history = db.openHistory(scope, g.canAccess);
    return g;
  }

  Future<void> sync(_Server client) => db.serverIndex.sync(
    service.key,
    client,
    cancelled: () => false,
    progress: (_) {},
  );

  test('30 日边界和过期合并保留累计播放，不混账号', () {
    final raw = sqlite3.open('${home.path}/library.sqlite');
    addTearDown(raw.dispose);
    for (final i in [1, 2, 31, 32]) {
      PlayCounts.record(raw, 'a', 't', now: DateTime(2026, 1, i));
    }
    final counts = PlayCounts.read(raw, 'a', now: DateTime(2026, 2, 1));
    expect(counts['t']!.recent, 2);
    expect(counts['t']!.total, 4);
    expect(PlayCounts.read(raw, 'b'), isEmpty);
  });

  test('首页混合只用当前作用域，常听至少两次，旧爱排除未知日期且每组最多十二首', () async {
    final a = _Server('mix');
    final g = login(a);
    await sync(a);
    final view = db.collection(g, service);
    final tracks = view.indexed('').toList();
    final raw = sqlite3.open('${home.path}/library.sqlite');
    final scope = g.historyScope!;
    final old = DateTime.now().subtract(const Duration(days: 40));
    PlayCounts.seed(raw, scope, [tracks.first.key]);
    PlayCounts.record(raw, scope, tracks[1].key, now: old);
    g.history!.markPlayed(tracks[2]);
    db.markPlayed(db.tracks.single);
    db.markPlayed(db.tracks.single);
    expect(view.homeMixes().frequent, isEmpty);
    expect(view.homeMixes().rediscover.single.id, tracks[1].id);
    final local = Gateway(() => '');
    expect(
      db
          .collection(local, ServiceProfile.local)
          .homeMixes()
          .frequent
          .single
          .source,
      MusicSource.local,
    );
    local.close();
    for (final song in tracks.skip(3).take(20)) {
      PlayCounts.record(raw, scope, song.key, now: old);
    }
    for (final song in tracks.skip(23).take(20)) {
      PlayCounts.record(raw, scope, song.key);
      PlayCounts.record(raw, scope, song.key);
    }
    raw.dispose();
    expect(view.homeMixes().frequent, hasLength(12));
    expect(view.homeMixes().rediscover, hasLength(12));
    expect(a.scans, 1);
    g.close();
    expect(view.homeMixes().rediscover, isEmpty);
  });

  test('首次不扫描；规则随播放更新，跨重启、切账号、清理相互隔离', () async {
    final a = _Server('alice');
    final gateway = login(a);
    final view = db.collection(gateway, service);
    expect(view.indexed(''), isEmpty);
    expect(
      db.personalized(gateway, service).unplayed.single.title,
      'Night local',
    );
    expect(a.scans, 0);
    await sync(a);
    const rule = SongRule(term: 'niGHT', state: PlayFilter.unplayed);
    view.saveRule('new', rule);
    expect(view.select(rule, limit: 200), hasLength(106));
    final song = view.indexed('song 104').single;
    gateway.history!
      ..markPlayed(song)
      ..markPlayed(song);
    db.markPlayed(db.tracks.single);
    expect(view.stats, (plays: 3, recent: 3, distinct: 2));
    expect(
      db.personalized(gateway, service, limit: 1).frequent.single.id,
      song.id,
    );
    expect(view.select(view.rules['new']!, limit: 200), hasLength(104));
    expect(a.scans, 1);
    gateway.close();
    expect(view.indexed(''), isEmpty);
    expect(view.rules, isEmpty);
    db.dispose();
    db = Library.open(home);
    final b = _Server('bob');
    final other = login(b);
    final bv = db.collection(other, service);
    expect(bv.stats.plays, 1);
    expect(bv.rules, isEmpty);
    expect(bv.hasIndex, isFalse);
    await sync(b);
    expect(bv.indexed('alice'), isEmpty);
    other.close();
    final again = login(_Server('alice'));
    final av = db.collection(again, service);
    expect(av.stats.plays, 3);
    expect(av.rules['new']!.term, 'niGHT');
    again.history!.clearRecent();
    expect(av.stats.plays, 1);
    db.clearRecentTracks();
    expect(av.stats.plays, 0);
    expect(av.select(av.rules['new']!, limit: 200), hasLength(106));
    av.saveRule('new', null);
    expect(av.rules, isEmpty);
    again.close();
  });

  testWidgets('统一搜索标来源，切账号清空旧结果和查询；可从搜索页进入私人音乐库', (tester) async {
    final player = _Player();
    Future<void> show(Gateway gateway) async {
      await tester.pumpWidget(
        OpenM(
          home: Scaffold(
            body: SearchPage(
              library: db,
              player: player,
              gateway: gateway,
              service: service,
              initialSource: MusicSource.webdav,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    final a = _Server('alice');
    final gateway = login(a);
    await sync(a);
    await show(gateway);
    expect(find.text('本机与索引'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'song 104');
    await tester.pumpAndSettle();
    expect(find.text('WebDAV · 当前账号索引'), findsOneWidget);
    expect(find.text('alice song 104'), findsOneWidget);
    expect(a.scans, 1);
    gateway.close();
    final next = login(_Server('bob'));
    await show(next);
    expect(find.text('song 104'), findsNothing);
    expect(find.text('alice song 104'), findsNothing);
    await tester.tap(find.text('私人音乐库 · 规则歌单与统计'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('未播放'));
    await tester.pumpAndSettle();
    expect(find.text('Night local'), findsOneWidget);
    next.close();
  });
}
