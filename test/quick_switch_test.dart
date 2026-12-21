import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/connections.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/server_logins.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/track.dart';
import 'package:openm/main.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/ui/service_home.dart';

class _Player extends Fake with ChangeNotifier implements Player {
  Track? _current;
  @override
  Track? get current => _current;
  set current(Track? value) {
    _current = value;
    notifyListeners();
  }

  @override
  bool get playing => _current != null;
  @override
  bool get busy => false;
  @override
  String? get error => null;
  @override
  Duration get position => Duration.zero;
  @override
  Duration? get duration => const Duration(minutes: 3);
  @override
  RepeatMode get repeat => RepeatMode.off;
  @override
  List<Track> get tracks => _current == null ? const [] : [_current!];
  @override
  int get index => 0;
}

class _Logins extends ServerLogins {
  @override
  bool get available => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('app.openm/server-logins');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory dir;
  late Library db;
  late _Player player;
  final store = <String, String>{};
  final profileA = ServiceProfile(
    ServiceKind.navidrome,
    'https://a.example',
    name: '家里书房',
    rememberLogin: true,
  );
  final profileB = ServiceProfile(
    ServiceKind.navidrome,
    'https://b.example',
    name: '公司曲库',
    rememberLogin: true,
  );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('openm-quick-switch-');
    db = Library.open(dir);
    player = _Player();
    store.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      final key = args['key'] as String;
      switch (call.method) {
        case 'write':
          store[key] = args['value'] as String;
        case 'read':
          return store[key];
        case 'delete':
          store.remove(key);
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    db.dispose();
    dir.deleteSync(recursive: true);
  });

  ClientConnections makeServices(
    Future<http.Response> Function(http.Request) handler,
  ) => ClientConnections(
    db,
    logins: _Logins(),
    client: () => MockClient(handler),
  );

  http.Response okSubsonic(http.Request request) {
    final path = request.url.path;
    if (path.endsWith('/getRandomSongs')) {
      return http.Response(
        '{"subsonic-response":{"status":"ok","randomSongs":{"song":[]}}}',
        200,
      );
    }
    if (path.endsWith('/getAlbumList2')) {
      return http.Response(
        '{"subsonic-response":{"status":"ok","albumList2":{"album":[]}}}',
        200,
      );
    }
    return http.Response('{"subsonic-response":{"status":"ok"}}', 200);
  }

  testWidgets('快切预验证成功后再停止旧播放并切换服务，保留记住登录状态', (tester) async {
    final services = makeServices((request) async => okSubsonic(request));
    addTearDown(services.leave);

    db.rememberService(profileB);
    db.rememberService(profileA);
    store[profileB.key] = jsonEncode({
      'key': profileB.key,
      'username': 'bob',
      'secret': 'pw-b',
    });

    final connA = await services.probe(
      profileA,
      username: 'alice',
      secret: 'pw-a',
    );
    services.enter((
      profile: profileA,
      gateway: connA.gateway,
      startup: StartupAccess.saved,
    ));

    var leaveCount = 0;
    player.current = const Track(
      id: 'playing-1',
      title: '海面微光',
      artist: '听澜',
      source: MusicSource.subsonic,
    );

    await tester.pumpWidget(
      OpenM(
        home: ServiceHome(
          services: services,
          player: player,
          onLeave: () async {
            leaveCount++;
            player.current = null;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('快速切换服务'), findsOneWidget);
    await tester.tap(find.byTooltip('快速切换服务'));
    await tester.pumpAndSettle();

    expect(find.text('公司曲库'), findsOneWidget);
    expect(find.text('本地音乐'), findsOneWidget);
    await tester.tap(find.text('公司曲库'));
    await tester.pumpAndSettle();

    expect(leaveCount, 1);
    expect(services.current?.profile.key, profileB.key);
    expect(db.startupTarget?.profile.key, profileB.key);
    expect(db.startupTarget?.access, StartupAccess.saved);
  });

  testWidgets('快切预验证被取消时保留原服务与当前播放，不触发停止播放', (tester) async {
    final probeGate = Completer<http.Response>();
    final services = makeServices((request) async {
      if (request.url.host == 'b.example') return probeGate.future;
      return okSubsonic(request);
    });
    addTearDown(services.leave);

    db.rememberService(profileB);
    db.rememberService(profileA);
    store[profileB.key] = jsonEncode({
      'key': profileB.key,
      'username': 'bob',
      'secret': 'pw-b',
    });

    final connA = await services.probe(
      profileA,
      username: 'alice',
      secret: 'pw-a',
    );
    services.enter((
      profile: profileA,
      gateway: connA.gateway,
      startup: StartupAccess.saved,
    ));

    var leaveCount = 0;
    player.current = const Track(
      id: 'playing-1',
      title: '海面微光',
      artist: '听澜',
      source: MusicSource.subsonic,
    );

    await tester.pumpWidget(
      OpenM(
        home: ServiceHome(
          services: services,
          player: player,
          onLeave: () async {
            leaveCount++;
            player.current = null;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('快速切换服务'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('公司曲库'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('取消'), findsOneWidget);
    await tester.tap(find.text('取消'));
    probeGate.complete(
      okSubsonic(http.Request('GET', Uri.parse('https://b.example/rest/ping'))),
    );
    await tester.pumpAndSettle();

    expect(leaveCount, 0);
    expect(services.current?.profile.key, profileA.key);
    expect(player.current?.title, '海面微光');
  });

  testWidgets('快切预验证失败进入手动连接页后取消，原服务与播放保持不变', (tester) async {
    final services = makeServices((request) async {
      if (request.url.host == 'b.example') {
        return http.Response(
          '{"subsonic-response":{"status":"failed","error":{"code":40,"message":"Wrong username or password"}}}',
          200,
        );
      }
      return okSubsonic(request);
    });
    addTearDown(services.leave);

    db.rememberService(profileB);
    db.rememberService(profileA);
    store[profileB.key] = jsonEncode({
      'key': profileB.key,
      'username': 'bob',
      'secret': 'bad',
    });

    final connA = await services.probe(
      profileA,
      username: 'alice',
      secret: 'pw-a',
    );
    services.enter((
      profile: profileA,
      gateway: connA.gateway,
      startup: StartupAccess.saved,
    ));

    var leaveCount = 0;
    player.current = const Track(
      id: 'playing-1',
      title: '海面微光',
      artist: '听澜',
      source: MusicSource.subsonic,
    );

    await tester.pumpWidget(
      OpenM(
        home: ServiceHome(
          services: services,
          player: player,
          onLeave: () async {
            leaveCount++;
            player.current = null;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('快速切换服务'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('公司曲库'));
    await tester.pumpAndSettle();

    // 失败后自动回退到手动连接页，用户返回即可保留原服务。
    expect(find.byType(BackButton), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    expect(leaveCount, 0);
    expect(services.current?.profile.key, profileA.key);
    expect(player.current?.title, '海面微光');
  });

  testWidgets('仅使用本地音乐且无已存服务器时不显示快切按钮', (tester) async {
    final services = makeServices((request) async => okSubsonic(request));
    addTearDown(services.leave);

    final local = await services.probe(ServiceProfile.local);
    services.enter(local);

    await tester.pumpWidget(
      OpenM(
        home: ServiceHome(
          services: services,
          player: player,
          onLeave: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('快速切换服务'), findsNothing);
  });
}
