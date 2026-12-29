import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show
        EventChannel,
        MethodCall,
        MethodChannel,
        MissingPluginException,
        PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/app_preferences.dart';
import 'package:openm/core/connections.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/server_logins.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/track.dart';
import 'package:openm/main.dart';
import 'package:openm/playback/android_catalog.dart';
import 'package:openm/playback/player.dart';
import 'package:openm/ui/connection_form.dart';
import 'package:openm/ui/drift_launch.dart';
import 'package:openm/ui/duo_viewport.dart';
import 'package:openm/ui/service_home.dart';
import 'package:openm/ui/service_picker.dart';
import 'package:openm/ui/now_playing.dart';
import 'package:openm/ui/shell.dart';
import 'package:openm/ui/listening_feature.dart';
import 'package:openm/ui/music_sidebar.dart';
import 'package:openm/ui/style.dart';
import 'package:openm/ui/tracks.dart';
import 'data_test.dart' show makeWave;

class _Player extends ChangeNotifier implements Player {
  @override
  List<Track> tracks = [];
  @override
  int index = -1;
  @override
  Track? get current => index < 0 ? null : tracks[index];
  @override
  bool playing = false;
  @override
  bool busy = false;
  @override
  String? error;
  @override
  Duration position = Duration.zero;
  @override
  Duration? get duration => current?.duration;
  final positions = StreamController<Duration>.broadcast();
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  RepeatMode repeat = RepeatMode.off;
  @override
  Future<void> start(
    List<Track> tracks,
    int index, {
    Duration initialPosition = Duration.zero,
    RepeatMode? initialRepeat,
  }) async {
    this.tracks = tracks;
    position = initialPosition;
    if (initialRepeat != null) repeat = initialRepeat;
    await skipToQueueItem(index);
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    this.index = index;
    playing = index >= 0;
    notifyListeners();
  }

  @override
  Future<void> stop() => start([], -1);
  @override
  Future<void> toggle() async {
    playing = !playing;
    notifyListeners();
  }

  @override
  Future<void> skipToPrevious() => skipToQueueItem(index - 1);
  @override
  Future<void> skipToNext() => skipToQueueItem(index + 1);
  @override
  Future<void> cycleRepeat() async {
    repeat = RepeatMode.values[(repeat.index + 1) % RepeatMode.values.length];
    notifyListeners();
  }

  @override
  Future<void> seek(Duration position) async {
    this.position = position;
    positions.add(position);
  }
}

class _Vault extends ServerLogins {
  final values = <String, ServerLogin>{};
  final reads = <String>[];
  Future<ServerLogin>? pending;

  @override
  bool get available => true;
  @override
  Future<void> write(ServiceProfile profile, ServerLogin login) async {
    values[profile.key] = login;
  }

  @override
  Future<ServerLogin> read(ServiceProfile profile) async {
    reads.add(profile.key);
    if (pending != null) return pending!;
    if (!values.containsKey(profile.key)) throw StateError('locked');
    return values[profile.key]!;
  }
}

class _Gateway extends Gateway {
  _Gateway(super.address, {super.aggregateMeting});
  final requests = <Completer<List<Track>>>[];
  bool captureLyrics = false;
  final lyricRequests = <String, Completer<String?>>{};
  int coverRequests = 0;
  Future<Uint8List?>? coverResponse;
  @override
  Future<Uint8List?> artwork(Track track) {
    coverRequests++;
    return coverResponse ?? Future.value();
  }

  @override
  Future<String?> lyrics(Track track) => captureLyrics
      ? (lyricRequests[track.key] ??= Completer<String?>()).future
      : Future.value();
  @override
  Future<List<Track>> search(MusicSource source, String keyword) {
    final pending = Completer<List<Track>>();
    requests.add(pending);
    return pending.future;
  }
}

void main() {
  late Directory dir;
  late Library library;
  late _Gateway gateway;
  late _Player player;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('openm-ui-');
    library = Library.open(dir);
    gateway = _Gateway(() => library.gateway);
    player = _Player();
  });
  tearDown(() async {
    await player.positions.close();
    player.dispose();
    library.dispose();
    dir.deleteSync(recursive: true);
  });
  Future<void> launch(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    bool seed = false,
    AppPreferences? preferences,
  }) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    if (seed) {
      final first = makeWave(dir);
      final second = makeWave(dir, name: '新月 - 归途');
      second.writeAsBytesSync(second.readAsBytesSync()..last = 1);
      final result = await tester.runAsync(
        () => library.importFiles([first.path, second.path]),
      );
      expect(result?.added, 2);
    }
    await tester.pumpWidget(
      OpenM(
        preferences: preferences,
        home: Shell(library: library, gateway: gateway, player: player),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('Duo 系统边栏切换和半折不丢失搜索内容、焦点或播放器', (t) async {
    const outer = Size(466, 678);
    const inner = Size(951, 669);
    t.view.devicePixelRatio = 3;
    t.view.physicalSize = outer * 3;
    addTearDown(t.view.reset);
    late MockStreamHandlerEventSink regions;
    t.binding.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('app.openm/display-regions'),
      MockStreamHandler.inline(
        onListen: (_, sink) {
          regions = sink;
        },
      ),
    );
    final session = ServiceHome(
      services: ClientConnections(library),
      player: player,
      onLeave: player.stop,
    );
    await t.pumpWidget(
      OpenM(
        phoneSession: Future.value(session),
        home: Shell(library: library, gateway: gateway, player: player),
      ),
    );
    await t.pumpAndSettle();
    final rail = find.byType(NavigationRail);
    final sidebar = find.byType(MusicSidebar);
    final bottom = find.byType(NavigationBar);
    expect(bottom, findsOneWidget);
    Future<void> resize(Size size, String edge, {bool folded = false}) async {
      t.view.physicalSize = size * 3;
      regions.success({
        'width': size.width,
        'height': size.height,
        'verticalBar': edge,
        'division': folded ? [444, 0, 484, 669] : [],
        'occlusions': size == outer
            ? [
                [422, -1, 471, 57],
              ]
            : [],
      });
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }

    await resize(outer, 'right');
    expect(bottom, findsNothing);
    expect(t.getRect(rail).right, 422);
    await tap(
      t,
      find
          .descendant(of: rail, matching: find.byIcon(Icons.search_rounded))
          .first,
    );
    await t.enterText(find.byType(TextField), '沿海');
    final field = find.byType(EditableText);
    final input = t.state<EditableTextState>(field);
    await resize(inner, 'right');
    expect(t.getRect(sidebar).right, inner.width);
    await resize(inner, 'left', folded: true);
    expect(t.getRect(rail).left, 0);
    expect(t.getRect(field).right, lessThan(444));
    expect(t.getRect(find.byType(DuoArtwork)).left, 484);
    expect(t.widget<DuoArtwork>(find.byType(DuoArtwork)).player, same(player));
    expect(player.current, isNull);
    await resize(const Size(352, 600), 'left');
    expect(bottom, findsOneWidget);
    expect(rail, findsNothing);
    await resize(outer, 'right');
    expect(t.state(field), same(input));
    expect(input.widget.controller.text, '沿海');
    expect(input.widget.focusNode.hasFocus, isTrue);
    expect(gateway.requests, isEmpty);
  });

  Finder featureAction(String label) => find.descendant(
    of: find.byType(ListeningFeature),
    matching: find.text(label),
  );

  void expectRecommendation(String title) {
    expect(find.widgetWithText(ListeningFeature, title), findsOneWidget);
    expect(find.widgetWithText(SongRow, title), findsOneWidget);
  }

  Future<ClientConnections> launchPicker(
    WidgetTester tester, {
    Size size = const Size(1152, 720),
    MockClientHandler? handler,
  }) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final services = ClientConnections(
      library,
      client: () => MockClient(handler ?? (request) async => fail('意外联网')),
    );
    await tester.pumpWidget(
      OpenM(
        home: ServiceHome(
          services: services,
          player: player,
          onLeave: player.stop,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('选择音乐来源'), findsOneWidget);
    return services;
  }

  testWidgets('封面随曲目和服务切换，重排以及播放状态更新不重复取图', (tester) async {
    var base = 'https://one.example';
    final first = _Gateway(() => base);
    final second = _Gateway(() => base);
    Future<void> show(
      Gateway source, {
      String id = 'abc',
      double size = 44,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: Cover(
              Track(id: id, title: '声', artist: '听', source: MusicSource.kugou),
              gateway: source,
              size: size,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BrandMark), findsOneWidget);
    }

    await show(first);
    await show(first, size: 160);
    expect(first.coverRequests, 1);
    await show(first, id: 'def');
    expect(first.coverRequests, 2);
    base = 'https://two.example';
    await show(first, id: 'def');
    expect(first.coverRequests, 3);
    await show(second, id: 'def');
    expect(second.coverRequests, 1);
    second.close();
    await show(second);
    expect(second.coverRequests, 1);
  });

  testWidgets('歌曲缺图、取图失败或解码中显示默认封面，首帧就绪才替换', (tester) async {
    final source = _Gateway(() => 'https://music.example');
    addTearDown(source.close);
    final marker = find.byType(BrandMark);
    const large = 240.0;
    Future<void> show(String id, {bool local = false}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: Cover(
              Track(
                id: id,
                title: id,
                artist: '听澜',
                source: local ? MusicSource.local : MusicSource.kugou,
              ),
              gateway: source,
              size: local ? 44 : large,
            ),
          ),
        ),
      );
    }

    await show('本地', local: true);
    expect(marker, findsOneWidget);
    expect(tester.getCenter(marker), tester.getCenter(find.byType(Cover)));
    expect(source.coverRequests, 0);
    final first = Completer<Uint8List?>();
    source.coverResponse = first.future;
    await show('第一首');
    expect(marker, findsOneWidget);
    final second = Completer<Uint8List?>();
    source.coverResponse = second.future;
    await show('第二首');
    expect(source.coverRequests, 2);
    first.complete(Uint8List.fromList([1, 2, 3]));
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
    expect(marker, findsOneWidget);
    second.completeError(StateError('取图失败'));
    await tester.pumpAndSettle();
    expect(marker, findsOneWidget);
    source.coverResponse = Future.value(Uint8List(0));
    await show('第三首');
    await tester.pumpAndSettle();
    expect(source.coverRequests, 3);
    expect(marker, findsOneWidget);
    expect(tester.getCenter(marker), tester.getCenter(find.byType(Cover)));

    // Control the image stream independently of the artwork request.
    Future<Completer<ImageInfo>> decode(String id) async {
      final bytes = Uint8List.fromList([1, 2, 3]);
      final pixels = (large * tester.view.devicePixelRatio).round();
      final key = await ResizeImage(
        MemoryImage(bytes),
        width: pixels,
        height: pixels,
      ).obtainKey(ImageConfiguration.empty);
      final frame = Completer<ImageInfo>();
      imageCache.putIfAbsent(
        key,
        () => OneFrameImageStreamCompleter(frame.future),
      );
      source.coverResponse = Future.value(bytes);
      await show(id);
      await tester.pumpAndSettle();
      expect(marker, findsOneWidget);
      return frame;
    }

    final valid = await decode('有封面');
    valid.complete(ImageInfo(image: (await tester.runAsync(createTestImage))!));
    await tester.pumpAndSettle();
    expect(marker, findsNothing);
    expect(tester.getSize(find.byType(RawImage)), const Size.square(large));
    final broken = await decode('损坏');
    broken.completeError(StateError('解码失败'));
    await tester.pumpAndSettle();
    expect(marker, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Meting 登录后直达聚合搜索，切换本地不会自动请求', (tester) async {
    var requests = 0;
    final services = ClientConnections(
      library,
      client: () => MockClient((request) async {
        requests++;
        return http.Response('[]', 200);
      }),
    );
    final profile = ServiceProfile(ServiceKind.meting, 'https://music.example');
    final verified = await tester.runAsync(() => services.probe(profile));
    services.enter(verified!);
    await tester.pumpWidget(
      OpenM(
        home: ServiceHome(
          services: services,
          player: player,
          onLeave: player.stop,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('输入关键词，在四大音源搜索。'), findsOneWidget);
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse);
    await tap(tester, find.text('晚风'));
    expect(tester.widget<TextField>(field).controller!.text, '晚风');
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    expect(requests, 1);
    await tap(tester, find.byTooltip('清空搜索'));
    expect(find.text('QQ 音乐'), findsNothing);
    await tap(tester, find.text('本地'));
    expect(find.textContaining('音乐库还是空的'), findsOneWidget);
    expect(requests, 1);
    await tap(tester, find.byTooltip('切换音乐服务'));
    expect(find.text('选择音乐来源'), findsOneWidget);
  });

  testWidgets('旧档案进入聚合搜索后逐首展示实际来源', (tester) async {
    final profile = ServiceProfile(
      ServiceKind.meting,
      'https://music.example',
      source: MusicSource.tencent,
    );
    final client = _Gateway(() => profile.address, aggregateMeting: true);
    addTearDown(client.close);
    await tester.pumpWidget(
      OpenM(
        home: Shell(
          library: library,
          gateway: client,
          player: player,
          service: profile,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('四大音源'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '晨光');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    client.requests.single.complete(const [
      Track(id: '42', title: '晨光', artist: '歌手甲', source: MusicSource.netease),
      Track(id: '42', title: '晨光', artist: '歌手乙', source: MusicSource.tencent),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('网易云 · 歌手甲'), findsOneWidget);
    expect(find.text('QQ 音乐 · 歌手乙'), findsOneWidget);
  });

  testWidgets('Meting 桌面缩至小屏并放大文字时，当前音源仍完整可见，不重新搜索', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 760);
    addTearDown(tester.view.reset);
    final profile = ServiceProfile(ServiceKind.meting, 'https://music.example');
    final client = _Gateway(() => profile.address);
    await tester.pumpWidget(
      OpenM(
        home: Shell(
          library: library,
          gateway: client,
          player: player,
          service: profile,
        ),
      ),
    );
    await tester.pumpAndSettle();
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.physicalSize = const Size(320, 568);
    await tester.pumpAndSettle();
    final tab = find.text('酷狗音乐');
    expect(tab.hitTestable(), findsOneWidget);
    final bounds = tester.getRect(find.byType(TabBar));
    expect(tester.getRect(tab).right, lessThanOrEqualTo(bounds.right));
    expect(tester.getRect(tab).left, greaterThanOrEqualTo(bounds.left));
    expect(client.requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('旧在线档案首次启动先选服务，本地库不联网，切换释放当前播放', (tester) async {
    library.rememberService(
      ServiceProfile(ServiceKind.meting, 'https://last.example'),
    );
    final services = await launchPicker(tester);
    expect(find.text('上次使用'), findsOneWidget);
    await tap(tester, find.text('隐私说明'));
    await tap(tester, find.text('知道了'));
    expect(find.text('计划接入'), findsNothing);
    for (final kind in ServiceKind.values) {
      expect(find.text(kind.label), findsOneWidget);
    }
    await tap(tester, find.text('本地音乐'));
    expect(services.current?.profile.kind, ServiceKind.local);
    expect(find.text('导入本地音乐'), findsOneWidget);
    await tap(tester, find.text('搜索'));
    expect(find.byType(TabBar), findsNothing);
    await player.start([const Track(id: '1', title: '本地', artist: '小明')], 0);
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('切换音乐服务'));
    expect(services.current, isNull);
    expect(player.current, isNull);
    expect(find.text('选择音乐来源'), findsOneWidget);
    expect(library.lastService, ServiceKind.local);
  });

  group('Android 车载冷启动', () {
    void lifecycle(WidgetTester tester, AppLifecycleState state) {
      final binding = tester.binding;
      final original = binding.lifecycleState ?? AppLifecycleState.resumed;
      addTearDown(() => binding.handleAppLifecycleStateChanged(original));
      binding.handleAppLifecycleStateChanged(state);
    }

    testWidgets('无 Activity 可先离线选播，手机接入不重建播放或覆盖进度', (tester) async {
      final file = makeWave(dir);
      await tester.runAsync(() => library.importFiles([file.path]));
      final song = library.tracks.single;
      library.rememberService(ServiceProfile.local);
      library.savePlayback([song, song], 1, Duration.zero, RepeatMode.off);
      final services = AndroidConnections(
        library,
        client: () => MockClient((_) async => fail('不应请求网络')),
      );
      addTearDown(services.leave);
      lifecycle(tester, AppLifecycleState.detached);
      var initializations = 0;
      DriftLaunch? launch;
      final catalog = services.catalog;
      final pending = prepareAndroidLaunch(() async {
        initializations++;
        await catalog.restoreLocalForVehicle();
        return ServiceHome(
          services: services,
          player: player,
          onLeave: player.stop,
        );
      }).then((widget) => launch = widget);
      await tester.pump();
      expect(initializations, 1);
      expect(player.current, isNull);
      final gateway = services.current!.gateway;
      final match = catalog.search(song.title).single;
      expect(await catalog.select(match.id, player.start), isTrue);
      const position = Duration(milliseconds: 50);
      await player.seek(position);
      final queue = player.tracks;
      expect(queue.single.key, song.key);
      expect(launch, isNull);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(OpenM(home: await pending));
      await tester.pumpAndSettle();
      expect(find.byType(Shell), findsOneWidget);
      expect(find.text('继续播放'), findsNothing);
      expect(services.current!.gateway, same(gateway));
      expect(player.tracks, same(queue));
      expect(player.playing, isTrue);
      expect(player.position, position);
      expect(initializations, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('手机已可见时立即挂载，不等待音频初始化或窗口焦点', (tester) async {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        lifecycle(tester, state);
        final ready = Completer<Widget>();
        var calls = 0;
        final launch = await prepareAndroidLaunch(() {
          calls++;
          return ready.future;
        });
        const content = SizedBox.shrink();
        ready.complete(content);
        expect(await launch.initialize(), same(content));
        expect(await launch.initialize(), same(content));
        expect(calls, 1);
      }
    });

    testWidgets('后台初始化失败等手机可见后才显示本地化提示', (tester) async {
      lifecycle(tester, AppLifecycleState.paused);
      final preferences = AppPreferences()..setLanguage(AppLanguage.en);
      addTearDown(preferences.dispose);
      DriftLaunch? launch;
      var calls = 0;
      final pending = prepareAndroidLaunch(() {
        calls++;
        throw StateError('/private/fixture?token=test-only');
      }).then((widget) => launch = widget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(launch, isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpWidget(
        OpenM(preferences: preferences, home: await pending),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not start'), findsOneWidget);
      expect(find.textContaining('test-only'), findsNothing);
      expect(calls, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('CarPlay 冷启动', () {
    const car = MethodChannel('app.openm/car-catalog');
    late Completer<void> phone;
    late AppPreferences preferences;
    final reloads = <MethodCall>[];

    void connect(WidgetTester tester) {
      phone = Completer<void>();
      preferences = AppPreferences();
      addTearDown(preferences.dispose);
      reloads.clear();
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(car, (call) async {
        if (call.method == 'waitForPhone') {
          await phone.future;
        } else {
          reloads.add(call);
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(car, null));
    }

    testWidgets('车机先选播，手机晚接入沿用同一服务、队列和进度', (tester) async {
      connect(tester);
      final file = makeWave(dir);
      await tester.runAsync(() => library.importFiles([file.path]));
      final song = library.tracks.single;
      library.rememberService(ServiceProfile.local);
      library.savePlayback(
        [song, song],
        1,
        const Duration(milliseconds: 20),
        RepeatMode.off,
      );
      final services = AndroidConnections(
        library,
        client: () => MockClient((_) async => fail('意外联网')),
      );
      addTearDown(services.leave);
      final catalog = services.catalog;
      addTearDown(catalog.unbindCarPlay);
      var initializations = 0;
      DriftLaunch? launch;
      final pending = prepareIOSLaunch(preferences, () async {
        initializations++;
        await catalog.restoreLocalForVehicle();
        await catalog.bindCarPlay(player.start, preferences: preferences);
        return ServiceHome(
          services: services,
          player: player,
          onLeave: player.stop,
        );
      }).then((widget) => launch = widget);
      await tester.pump();
      expect(launch, isNull);
      expect(initializations, 1);
      expect(reloads.single.method, 'reload');
      expect(reloads.single.arguments['reset'], isTrue);
      expect(player.current, isNull);
      final active = services.current!.gateway;
      final offline = catalog.children('root').last.id;
      final id = catalog.children(offline).single.id;
      final reply = await tester.binding.defaultBinaryMessenger
          .handlePlatformMessage(
            car.name,
            car.codec.encodeMethodCall(MethodCall('play', id)),
            null,
          );
      expect(car.codec.decodeEnvelope(reply!), isTrue);
      const position = Duration(milliseconds: 50);
      await player.seek(position);
      final queue = player.tracks;
      expect(queue.single.key, song.key);
      expect(launch, isNull);

      phone.complete();
      await tester.pumpWidget(
        OpenM(preferences: preferences, home: await pending),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Shell), findsOneWidget);
      expect(find.text('继续播放'), findsNothing);
      expect(
        tester.widget<ServiceHome>(find.byType(ServiceHome)).player,
        same(player),
      );
      expect(services.current!.gateway, same(active));
      expect(player.tracks, same(queue));
      expect(player.playing, isTrue);
      expect(player.position, position);
      expect(initializations, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('初始化失败只通知一次，车机和手机按当前语言提示且不显示原始错误', (tester) async {
      connect(tester);
      preferences.setLanguage(AppLanguage.en);
      final failure = StateError('/private/fixture?token=test-only');
      var initializations = 0;
      final pending = prepareIOSLaunch(preferences, () {
        initializations++;
        throw failure;
      });
      await tester.pump();
      expect(reloads.single.method, 'reload');
      expect(reloads.single.arguments, {
        'reset': true,
        'failed': true,
        'labels': {
          'title': 'Tinglan',
          'error': 'Could not start. When parked, reopen Tinglan on iPhone.',
        },
      });
      phone.complete();
      final launch = await pending;
      await expectLater(launch.initialize(), throwsA(same(failure)));
      await tester.pumpWidget(OpenM(preferences: preferences, home: launch));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not start'), findsOneWidget);
      expect(find.textContaining('test-only'), findsNothing);
      expect(initializations, 1);
      expect(reloads, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('车载通道缺失或异常不阻塞手机启动', (tester) async {
      final preferences = AppPreferences();
      addTearDown(preferences.dispose);
      final messenger = tester.binding.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(car, null));
      const home = SizedBox.shrink();
      for (final missing in [true, false]) {
        messenger.setMockMethodCallHandler(car, (call) async {
          if (missing) throw MissingPluginException();
          throw PlatformException(code: 'unavailable');
        });
        final launch = await prepareIOSLaunch(preferences, () async => home);
        expect(await launch.initialize(), same(home));
      }
    });
  });

  group('冷启动恢复服务', () {
    late _Vault vault;
    late ClientConnections services;
    final requests = <String>[];
    final home = ServiceProfile(
      ServiceKind.navidrome,
      'https://music.example/home',
      rememberLogin: true,
    );
    final login = (username: 'listener', secret: 'test-only');
    final fields = find.byType(TextField);
    String field(int i) =>
        (fields.at(i).evaluate().single.widget as TextField).controller!.text;

    setUp(() {
      vault = _Vault();
      requests.clear();
    });
    tearDown(() => services.leave());

    Future<void> boot(
      WidgetTester tester, {
      MockClientHandler? handler,
      bool settle = true,
    }) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      services = ClientConnections(
        library,
        logins: vault,
        client: () => MockClient((request) async {
          requests.add(request.url.path);
          if (handler != null) return handler(request);
          expect(request.url.host, 'music.example');
          expect(request.url.queryParameters['u'], 'listener');
          return http.Response(
            '{"subsonic-response":{"status":"ok","randomSongs":{"song":[]}}}',
            200,
          );
        }),
      );
      await tester.pumpWidget(
        OpenM(
          home: DriftLaunch(
            initialize: () async => ServiceHome(
              services: services,
              player: player,
              onLeave: player.stop,
            ),
          ),
        ),
      );
      await tester.pump(); // Player ready, launch animation still running.
      if (settle) await tester.pumpAndSettle();
    }

    Future<void> restart(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      services.leave();
      library.dispose();
      library = Library.open(dir);
      requests.clear();
      await boot(tester);
    }

    testWidgets('开场中探测一次，快连接的第一帧直接进入主页', (tester) async {
      library.rememberService(home, startup: StartupAccess.saved);
      vault.values[home.key] = login;
      await boot(tester, settle: false);
      await tester.pump(const Duration(milliseconds: 600));
      expect(vault.reads, [home.key]);
      expect(requests, ['/home/rest/ping.view']);
      // The permanent Wordmark in the home toolbar is not a launch screen.
      final launchMark = find.byElementPredicate(
        (element) =>
            element.widget is BrandMark &&
            element.findAncestorWidgetOfExactType<Wordmark>() == null,
      );
      expect(find.byType(BrandMark), findsOneWidget);
      expect(find.byType(Shell, skipOffstage: false), findsNothing);
      expect(find.byType(ServicePicker, skipOffstage: false), findsNothing);

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pump(const Duration(milliseconds: 760));
      expect(find.byType(Shell), findsOneWidget);
      expect(launchMark, findsOneWidget);
      expect(find.textContaining('正在打开'), findsNothing);
      expect(find.text('选择其他服务'), findsNothing);
      await tester.pumpAndSettle();
      expect(launchMark, findsNothing);
      expect(services.current?.profile.key, home.key);
      expect(vault.reads, [home.key]);
      expect(requests, [
        '/home/rest/ping.view',
        '/home/rest/getRandomSongs.view',
      ]);
      expect(player.playing, isFalse);
      expect(player.current, isNull);
    });

    testWidgets('开场中销毁页面，迟到的探测不激活服务或弹出表单', (tester) async {
      library.rememberService(home, startup: StartupAccess.saved);
      vault.values[home.key] = login;
      final response = Completer<http.Response>();
      await boot(tester, handler: (_) => response.future, settle: false);
      await tester.pump(const Duration(milliseconds: 500));
      expect(requests, ['/home/rest/ping.view']);
      await tester.pumpWidget(const SizedBox.shrink());
      response.complete(
        http.Response('{"subsonic-response":{"status":"ok"}}', 200),
      );
      await tester.pumpAndSettle();
      expect(services.current, isNull);
      expect(library.startupTarget?.profile.key, home.key);
      expect(tester.takeException(), isNull);
    });

    testWidgets('减少动态效果时直接显示登录表单，不读取同地址旧账号', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      library.rememberService(home, startup: StartupAccess.prompt);
      vault.values[home.key] = login;
      await boot(tester, settle: false);
      await tester.pump();
      await tester.pump();
      expect(find.byType(ConnectionForm), findsOneWidget);
      expect(find.byType(BrandMark), findsNothing);
      expect(field(1), isEmpty);
      expect(vault.reads, isEmpty);
      expect(requests, isEmpty);
    });

    testWidgets('本地库直接打开且不播放，手动切换后重启停留在选服页', (tester) async {
      await boot(tester);
      await tap(tester, find.text('本地音乐'));
      await restart(tester);
      expect(find.text('导入本地音乐'), findsOneWidget);
      expect(player.current, isNull);
      await tap(tester, find.byTooltip('切换音乐服务'));
      await restart(tester);
      expect(find.text('选择音乐来源'), findsOneWidget);
      expect(vault.reads, isEmpty);
      expect(requests, isEmpty);
    });

    testWidgets('从记住登录到连续两次重启都只访问原服务器；关闭偏好后不读凭据', (tester) async {
      await boot(tester);
      await tap(tester, find.text('Navidrome'));
      await tester.enterText(fields.first, home.address);
      await tester.enterText(fields.at(1), login.username);
      await tester.enterText(fields.last, login.secret);
      await tap(tester, find.text('记住登录'));
      await tap(tester, find.text('测试连接'));
      expect(library.startupTarget, isNull);
      await tap(tester, find.text('进入'));
      expect(library.startupTarget?.access, StartupAccess.saved);
      for (var i = 1; i <= 2; i++) {
        await restart(tester);
        expect(vault.reads, List.filled(i, home.key));
        expect(services.current?.profile.key, home.key);
        expect(requests, [
          '/home/rest/ping.view',
          '/home/rest/getRandomSongs.view',
        ]);
        expect(player.playing, isFalse);
      }
      await tap(tester, find.text('我的'));
      await tap(tester, find.text('启动时打开上次服务'));
      await restart(tester);
      expect(find.text('选择音乐来源'), findsOneWidget);
      expect(requests, isEmpty);
      expect(vault.reads, hasLength(2));
    });

    testWidgets('临时账号不冒用同地址保存的旧账号，直达表单且可退回选择页', (tester) async {
      vault.values[home.key] = (username: 'previous', secret: 'unused');
      library.rememberService(home);
      await boot(tester);
      await tap(tester, find.text('Navidrome'));
      await tester.enterText(fields.at(1), login.username);
      await tester.enterText(fields.last, login.secret);
      await tap(tester, find.text('连接'));
      expect(library.startupTarget?.access, StartupAccess.prompt);
      await restart(tester);
      expect(field(0), home.address);
      expect(field(1), isEmpty);
      expect(field(2), isEmpty);
      expect(vault.reads, isEmpty);
      expect(requests, isEmpty);
      await tap(tester, find.byType(BackButton));
      expect(find.text('选择音乐来源'), findsOneWidget);
      expect(library.startupTarget, isNull);
    });

    testWidgets('公开 WebDAV 直接打开原目录，不加载旧凭据', (tester) async {
      final dav = ServiceProfile(
        ServiceKind.webdav,
        'https://dav.example/Music/',
        rememberLogin: true,
      );
      library.rememberService(dav, startup: StartupAccess.direct);
      await boot(
        tester,
        handler: (request) async {
          expect(request.headers.containsKey('Authorization'), isFalse);
          return http.Response(
            '<multistatus xmlns="DAV:"><response><href>/Music/</href><propstat><prop>'
            '<resourcetype><collection/></resourcetype></prop><status>HTTP/1.1 200 OK</status>'
            '</propstat></response></multistatus>',
            207,
          );
        },
      );
      expect(requests, ['/Music/']);
      expect(vault.reads, isEmpty);
      expect(services.current?.profile.key, dav.key);
    });

    testWidgets('需要动态验证码时只填入已存登录，不发出缺少验证码的请求', (tester) async {
      final nas = ServiceProfile(
        ServiceKind.audioStation,
        'https://nas.example',
        rememberLogin: true,
      );
      vault.values[nas.key] = login;
      library.rememberService(nas, startup: StartupAccess.otp);
      await boot(tester, settle: false);
      await tester.pump(const Duration(milliseconds: 900));
      expect(find.byType(ConnectionForm, skipOffstage: false), findsNothing);
      expect(vault.reads, isEmpty);
      await tester.tap(find.byType(BrandMark));
      await tester.pump();
      await tester.pump();
      expect(find.byType(ConnectionForm), findsOneWidget);
      await tester.pumpAndSettle();
      expect(field(1), login.username);
      expect(field(3), isEmpty);
      expect(vault.reads, [nas.key]);
      expect(requests, isEmpty);
      expect(services.current, isNull);
    });

    testWidgets('凭据不可用时原表单可重填，不循环尝试也不降级匿名', (tester) async {
      library.rememberService(home, startup: StartupAccess.saved);
      await boot(tester);
      expect(field(0), home.address);
      expect(find.textContaining('无法读取已存登录'), findsOneWidget);
      expect(vault.reads, [home.key]);
      expect(requests, isEmpty);
    });

    testWidgets('系统登录读取超时能回到表单，迟到凭据不触发请求', (tester) async {
      library.rememberService(home, startup: StartupAccess.saved);
      final read = Completer<ServerLogin>();
      vault.pending = read.future;
      await boot(tester, settle: false);
      await tester.pump(const Duration(seconds: 13));
      await tester.pumpAndSettle();
      expect(field(0), home.address);
      expect(find.textContaining('无法读取已存登录'), findsOneWidget);
      read.complete(login);
      await tester.pumpAndSettle();
      expect(field(1), isEmpty);
      expect(requests, isEmpty);
    });

    testWidgets('服务器拒绝访问只尝试一次，允许返回并转入本地音乐', (tester) async {
      library.rememberService(home, startup: StartupAccess.saved);
      vault.values[home.key] = login;
      await boot(
        tester,
        handler: (request) async => http.Response('', 401),
        settle: false,
      );
      await tester.pump(const Duration(milliseconds: 850));
      expect(requests, ['/home/rest/ping.view']);
      expect(find.byType(BrandMark), findsOneWidget);
      expect(find.byType(ConnectionForm, skipOffstage: false), findsNothing);
      await tester.pumpAndSettle();
      expect(find.byType(ConnectionForm, skipOffstage: false), findsOneWidget);
      expect(field(0), home.address);
      expect(requests, ['/home/rest/ping.view']);
      expect(vault.reads, [home.key]);
      expect(find.textContaining('服务器拒绝访问'), findsOneWidget);
      await tap(tester, find.byType(BackButton));
      await tap(tester, find.text('本地音乐'));
      expect(services.current?.profile.kind, ServiceKind.local);
    });

    for (final reading in [true, false]) {
      testWidgets('取消${reading ? "解锁" : "连接"}后迟到结果不覆盖手动选择', (tester) async {
        library.rememberService(home, startup: StartupAccess.saved);
        final pending = Completer<ServerLogin>();
        final response = Completer<http.Response>();
        vault.pending = pending.future;
        if (!reading) pending.complete(login);
        await boot(tester, handler: (_) => response.future, settle: false);
        await tester.pump(const Duration(milliseconds: 550));
        expect(find.text('选择其他服务'), findsNothing);
        expect(vault.reads, [home.key]);
        if (reading) await tester.tap(find.byType(BrandMark));
        await tester.pump(const Duration(milliseconds: 850));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(BrandMark), findsNothing);
        expect(find.text('选择其他服务').hitTestable(), findsOneWidget);
        await tap(tester, find.text('选择其他服务'));
        await tap(tester, find.text('本地音乐'));
        if (reading) pending.complete(login);
        response.complete(
          http.Response('{"subsonic-response":{"status":"ok"}}', 200),
        );
        await tester.pumpAndSettle();
        expect(requests, reading ? isEmpty : hasLength(1));
        expect(services.current?.profile.kind, ServiceKind.local);
        expect(library.startupTarget?.profile.kind, ServiceKind.local);
      });
    }
  });

  testWidgets('连接表单：所有服务的标签在所属行内，不被卡片裁切或压到分隔线', (tester) async {
    await launchPicker(tester);
    for (final kind in ServiceKind.values.where(
      (k) => k != ServiceKind.local,
    )) {
      await tap(tester, find.text(kind.label));
      final rows = find.byType(InputDecorator);
      final fields = find.byType(TextField);
      expect(rows, findsNWidgets(fields.evaluate().length));

      void checkLabels() {
        for (final element in rows.evaluate()) {
          final row = find.byWidget(element.widget);
          final name = (element.widget as InputDecorator).decoration.labelText!;
          final label = find.descendant(of: row, matching: find.text(name));
          final bounds = tester.getRect(row);
          final text = tester.getRect(label);
          final reason = '${kind.label} / $name: $text 不在 $bounds 内';
          expect(
            text.top,
            greaterThanOrEqualTo(bounds.top + 4),
            reason: reason,
          );
          expect(
            text.bottom,
            lessThanOrEqualTo(bounds.bottom - 4),
            reason: reason,
          );
        }
      }

      checkLabels();
      for (var i = 0; i < fields.evaluate().length; i++) {
        await tester.enterText(fields.at(i), 'example');
        await tester.pumpAndSettle();
        checkLabels();
      }
      await tap(tester, find.byType(BackButton));
    }
  });

  testWidgets('连接表单：小窗口显示操作区，窄屏长地址换行，键盘不遮住当前输入', (tester) async {
    await launchPicker(tester, size: const Size(800, 500));
    for (final kind in [ServiceKind.meting, ServiceKind.audioStation]) {
      await tap(tester, find.text(kind.label));
      for (final title in ['测试连接', '连接']) {
        expect(find.text(title).hitTestable(), findsOneWidget);
      }
      await tap(tester, find.byType(BackButton));
    }
    tester.view.physicalSize = const Size(320, 568);
    await tester.pumpAndSettle();
    await tap(tester, find.text('WebDAV'));
    final fields = find.byType(TextField);
    const address = 'https://music.example.com/dav/Music/';
    await tester.enterText(fields.first, address);
    await tester.pumpAndSettle();
    // The hint may already occupy several lines. Inspect the actual URL.
    final editable = tester
        .state<EditableTextState>(find.byType(EditableText).first)
        .renderEditable;
    final start = editable.getLocalRectForCaret(const TextPosition(offset: 0));
    final end = editable.getLocalRectForCaret(
      TextPosition(offset: address.length),
    );
    expect(end.top, greaterThan(start.top));
    expect(tester.widget<TextField>(fields.first).controller!.text, address);
    await tester.showKeyboard(fields.last);
    tester.view.viewInsets = const FakeViewPadding(bottom: 284);
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(fields.last).dy, lessThanOrEqualTo(568 - 284));
    expect(fields.last.hitTestable(), findsOneWidget);
  });

  testWidgets('窄屏超大字可填表；Meting 失败不保存，地址变更清除凭据', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    var count = 0;
    final services = await launchPicker(
      tester,
      size: const Size(320, 568),
      handler: (request) async {
        count++;
        expect(request.url.path, '/api');
        expect(request.url.queryParameters.containsKey('server'), isFalse);
        expect(
          request.headers['authorization'],
          count == 1 ? null : 'Bearer dummy',
        );
        return http.Response('{"code":"OPENMUSIC_AUTH_REQUIRED"}', 401);
      },
    );
    await tap(tester, find.text('Meting'));
    expect(find.text('默认音源'), findsNothing);
    expect(find.byType(DropdownButtonFormField<MusicSource>), findsNothing);
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, 'https://music.example');
    await tap(tester, find.text('测试连接'));
    expect(find.textContaining('未填写 API Token'), findsOneWidget);
    await tester.enterText(fields.last, 'Bearer dummy');
    await tap(tester, find.text('连接'));
    expect(find.textContaining('已携带 API Token'), findsOneWidget);
    expect(find.textContaining('签名'), findsNothing);
    expect(count, 2);
    expect(services.current, isNull);
    expect(library.lastService, isNull);
    await tester.enterText(fields.first, 'http://another.example');
    expect(tester.widget<TextField>(fields.last).controller!.text, isEmpty);
    await tap(tester, find.text('测试连接'));
    expect(find.textContaining('请填写 HTTPS'), findsOneWidget);
    expect(count, 2);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tap(tester, find.text('本地音乐'));
    expect(find.text('选择音乐服务'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('小屏双倍字号下五个服务入口能填表、校验并返回，凭据默认隐藏', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final services = await launchPicker(tester, size: const Size(320, 568));
    for (final kind in const [
      ServiceKind.jellyfin,
      ServiceKind.emby,
      ServiceKind.audioStation,
      ServiceKind.plex,
      ServiceKind.webdav,
    ]) {
      await tap(tester, find.text(kind.label));
      expect(find.text('连接 ${kind.label}'), findsOneWidget);
      final fields = find.byType(TextField);
      final inputs = tester.widgetList<TextField>(fields).toList();
      expect(inputs.map((field) => field.decoration?.labelText), [
        kind == ServiceKind.webdav ? '音乐目录地址' : '服务地址',
        if (kind != ServiceKind.plex) '用户名',
        kind == ServiceKind.plex ? 'X-Plex-Token' : '密码',
        if (kind == ServiceKind.audioStation) '动态验证码（可选）',
      ]);
      final secretIndex = kind == ServiceKind.plex ? 1 : 2;
      for (final input in inputs.skip(secretIndex)) {
        expect(input.obscureText, isTrue);
      }
      await tester.enterText(fields.first, 'http://music.example');
      await tester.enterText(fields.at(secretIndex), 'dummy');
      await tap(tester, find.text('测试连接'));
      expect(find.textContaining('请填写 HTTPS'), findsOneWidget);
      expect(services.current, isNull);
      expect(library.profileFor(kind), isNull);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('选择音乐来源'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  // Distinct titles ensure a recommendation cannot stand in for a library
  // page or a server playlist. All services return the same ordered queue.
  Future<http.Response> catalogFixture(http.Request request) async {
    final path = request.url.path;
    final params = request.url.queryParameters;
    if (path.endsWith('/thumb') || path.endsWith('/Images/Primary')) {
      return http.Response('', 404);
    }
    http.Response json(Map body) =>
        http.Response.bytes(utf8.encode(jsonEncode(body)), 200);
    const titles = ['推荐试听', '全库曲目', '海风', '月色'];
    const order = [2, 3, 2];
    final recommended =
        params['SortBy'] == 'Random' ||
        params['sort'] == 'random' ||
        params['sort_by'] == 'random';
    final index = recommended ? 0 : 1;
    if (path == '/webapi/entry.cgi') {
      Map song(int i) => {'id': 'song_$i', 'title': titles[i]};
      final data = switch (params['api']) {
        'SYNO.API.Info' => {
          // Legacy DSM: login v6, read-only Playlist v2, no privilege API.
          for (final entry in const {
            'SYNO.API.Auth': 6,
            'SYNO.AudioStation.Song': 2,
            'SYNO.AudioStation.Search': 1,
            'SYNO.AudioStation.Playlist': 2,
            'SYNO.AudioStation.Stream': 2,
          }.entries)
            entry.key: {'path': 'entry.cgi', 'maxVersion': entry.value},
        },
        'SYNO.API.Auth' => {'sid': 'fixture'},
        'SYNO.AudioStation.Song' => {
          'songs': [song(index)],
        },
        'SYNO.AudioStation.Playlist' => {
          'playlists': [
            {
              'id': '7',
              'name': '海边散步',
              if (params['id'] == '7')
                'additional': {'songs': order.map(song).toList()},
            },
          ],
        },
        _ => fail('意外的 DSM 接口'),
      };
      return json({'success': true, 'data': data});
    }
    if (request.headers.containsKey('X-Plex-Token')) {
      Map track(int i) => {
        'type': 'track',
        'ratingKey': '$i',
        'title': titles[i],
      };
      final container = switch (path) {
        '/library/sections' => {
          'Directory': [
            {'type': 'artist', 'key': '1'},
          ],
        },
        '/library/sections/1/all' => {
          'Metadata': [track(index)],
        },
        '/playlists' => {
          'Metadata': [
            {'ratingKey': '7', 'playlistType': 'audio', 'title': '海边散步'},
          ],
        },
        '/playlists/7/items' => {'Metadata': order.map(track).toList()},
        '/library/metadata/3' => {
          'Metadata': [
            {
              ...track(3),
              'Media': [
                {
                  'Part': [
                    {'key': '/library/parts/3/1/file.mp3'},
                  ],
                },
              ],
            },
          ],
        },
        _ => fail('意外的 Plex 接口'),
      };
      return json({'MediaContainer': container});
    }
    Map audio(int i) => {'Id': '$i', 'Type': 'Audio', 'Name': titles[i]};
    return json(switch (path.replaceFirst(RegExp(r'^/emby/'), '/')) {
      '/Users/AuthenticateByName' => {
        'User': {'Id': 'u1'},
        'AccessToken': 'fixture',
      },
      '/Items' || '/Users/u1/Items' => {
        'Items': [
          if (params['IncludeItemTypes'] == 'Playlist')
            {'Id': '7', 'Type': 'Playlist', 'Name': '海边散步'}
          else
            audio(index),
        ],
      },
      '/Playlists/7/Items' => {'Items': order.map(audio).toList()},
      _ => fail('意外的媒体服务器接口'),
    });
  }

  for (final kind in const [
    ServiceKind.jellyfin,
    ServiceKind.emby,
    ServiceKind.audioStation,
    ServiceKind.plex,
  ]) {
    testWidgets('${kind.label} 从启动页连接曲库、点播服务器歌单并切换', (tester) async {
      final services = await launchPicker(
        tester,
        size: kind == ServiceKind.jellyfin || kind == ServiceKind.audioStation
            ? const Size(390, 844)
            : const Size(1152, 720),
        handler: catalogFixture,
      );
      await tap(tester, find.text(kind.label));
      final fields = find.byType(TextField);
      await tester.enterText(fields.first, 'https://library.example');
      if (kind != ServiceKind.plex) {
        await tester.enterText(fields.at(1), 'guest');
      }
      await tester.enterText(
        fields.at(kind == ServiceKind.plex ? 1 : 2),
        'fixture',
      );
      await tap(tester, find.text('连接'));
      expect(services.current?.profile.kind, kind);
      expectRecommendation('推荐试听');
      expect(find.text('播放列表'), findsOneWidget);
      await tap(tester, find.text('全部音乐'));
      expect(find.text('全库曲目'), findsOneWidget);
      await tap(tester, find.text('播放列表'));
      await tap(tester, find.text('海边散步'));
      expect(find.text('海风'), findsNWidgets(2));
      await tap(tester, find.text('月色'));
      expect(player.index, 1);
      expect(player.tracks.map((t) => t.title), ['海风', '月色', '海风']);
      final track = player.current!;
      expect(track.source, kind.serverSource);
      final uri = (await services.resolve(track)).uri;
      expect(uri.host, 'library.example');
      expect(services.streamHeaders(track, uri), isNotEmpty);
      await tap(tester, find.byTooltip('切换音乐服务'));
      expect(find.text('选择音乐来源'), findsOneWidget);
      expect(player.current, isNull);
      expect(services.current, isNull);
      await expectLater(services.resolve(track), throwsA(isA<MusicError>()));
    });
  }

  testWidgets('小屏首页可见九个入口，深色放大字体可以滚动访问 WebDAV', (tester) async {
    await launchPicker(tester, size: const Size(375, 667));
    expect(find.text('听澜'), findsOneWidget);
    for (final service in ServiceKind.values) {
      expect(find.text(service.label).hitTestable(), findsOneWidget);
    }
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.physicalSize = const Size(320, 568);
    await tester.pumpAndSettle();
    await tap(tester, find.text('WebDAV'));
    expect(find.text('连接 WebDAV'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('WebDAV 只在打开 M3U8 时取歌单，按原序播放，返回不重扫目录', (tester) async {
    final calls = <String>[];
    final services = await launchPicker(
      tester,
      size: const Size(375, 667),
      handler: (request) async {
        calls.add(request.url.path);
        if (request.method == 'PROPFIND') {
          return http.Response(
            '<multistatus xmlns="DAV:"><response>'
            '<href>/Music/Tide.m3u8</href><propstat><prop><resourcetype/></prop>'
            '<status>HTTP/1.1 200 OK</status></propstat></response></multistatus>',
            207,
          );
        }
        expect(request.url.path, '/Music/Tide.m3u8');
        return http.Response('#EXTM3U\nRain.mp3\nPop/Moon.flac\nRain.mp3', 200);
      },
    );
    await tap(tester, find.text('WebDAV'));
    await tester.enterText(
      find.byType(TextField).first,
      'https://dav.example/Music/',
    );
    await tap(tester, find.text('连接'));
    expect(calls, ['/Music/']);
    await tap(tester, find.text('Tide'));
    expect(find.text('Rain'), findsNWidgets(2));
    await tap(tester, find.byTooltip('刷新歌曲'));
    expect(find.text('Rain'), findsNWidgets(2));
    await tap(tester, find.text('播放全部'));
    expect(player.tracks.map((song) => song.title), ['Rain', 'Moon', 'Rain']);
    expect(
      (await services.resolve(player.tracks[1])).uri.path,
      '/Music/Pop/Moon.flac',
    );
    await tap(tester, find.byTooltip('歌单排序'));
    expect(find.text('此歌单没有音轨号'), findsOneWidget);
    await tap(tester, find.text('按歌曲名排序'));
    await tap(tester, find.text('播放全部'));
    expect(player.tracks.map((song) => song.title), ['Moon', 'Rain', 'Rain']);
    await tap(tester, find.byTooltip('返回播放列表'));
    expect(find.text('WebDAV 音乐目录'), findsOneWidget);
    expect(calls, ['/Music/', '/Music/Tide.m3u8', '/Music/Tide.m3u8']);
  });

  testWidgets('WebDAV 进入时复用目录，逐级浏览、播放本目录、返回上级并切换服务', (tester) async {
    String entry(String path) =>
        '<response><href>$path</href><propstat><prop><resourcetype>'
        '${path.endsWith('/') ? '<collection/>' : ''}'
        '</resourcetype></prop><status>HTTP/1.1 200 OK</status>'
        '</propstat></response>';
    final folders = <String>[];
    final services = await launchPicker(
      tester,
      size: const Size(375, 667),
      handler: (request) async {
        expect(request.method, 'PROPFIND');
        expect(request.headers['Depth'], '1');
        final path = request.url.path;
        folders.add(path);
        final child = switch (path) {
          '/Music/' => '/Music/Pop/',
          '/Music/Pop/' => '/Music/Pop/Rain.mp3',
          _ => throw StateError('Unexpected folder'),
        };
        return http.Response(
          '<multistatus xmlns="DAV:">${entry(path)}${entry(child)}</multistatus>',
          207,
          headers: {'content-type': 'application/xml'},
        );
      },
    );
    await tap(tester, find.text('WebDAV'));
    await tester.enterText(
      find.byType(TextField).first,
      'https://dav.example/Music/',
    );
    await tap(tester, find.text('连接'));
    expect(find.text('WebDAV 音乐目录'), findsOneWidget);
    expect(folders, ['/Music/']);
    await tap(tester, find.text('Pop'));
    expect(find.text('Rain'), findsOneWidget);
    await tap(tester, find.text('播放本目录 · 1 首'));
    final track = player.current!;
    expect(track.source, MusicSource.webdav);
    final playable = await services.resolve(track);
    expect(playable.uri.toString(), 'https://dav.example/Music/Pop/Rain.mp3');
    expect(services.streamHeaders(track, playable.uri), isEmpty);
    await tap(tester, find.byTooltip('上一级目录'));
    expect(folders, ['/Music/', '/Music/Pop/', '/Music/']);
    expect(find.text('WebDAV 音乐目录'), findsOneWidget);
    expect(find.byTooltip('上一级目录'), findsNothing);
    await tap(tester, find.byTooltip('切换音乐服务'));
    expect(find.text('选择音乐来源'), findsOneWidget);
    expect(player.current, isNull);
    expect(services.current, isNull);
    expect(library.lastService, ServiceKind.webdav);
  });

  testWidgets('Plex 试连、推荐、搜索、解析播放，切换服务后不保留令牌', (tester) async {
    final queries = <String?>[];
    final services = await launchPicker(
      tester,
      handler: (request) async {
        expect(request.headers['X-Plex-Token'], 'dummy');
        expect(
          request.url.queryParameters.containsKey('X-Plex-Token'),
          isFalse,
        );
        final path = request.url.path;
        if (path == '/library/metadata/9/thumb') return http.Response('', 404);
        if (path == '/library/sections/2/all') {
          queries.add(request.url.queryParameters['title']);
        }
        final payload = switch (path) {
          '/library/sections' => '"Directory":[{"type":"artist","key":"2"}]',
          '/library/sections/2/all' =>
            '"Metadata":[{"type":"track","ratingKey":"9","title":"Rain","grandparentTitle":"Sun"}]',
          '/library/metadata/9' =>
            '"Metadata":[{"type":"track","ratingKey":"9","Media":[{"Part":[{"key":"/library/parts/8/555/file.mp3"}]}]}]',
          _ => throw StateError('Unexpected request'),
        };
        return http.Response('{"MediaContainer":{$payload}}', 200);
      },
    );
    await tap(tester, find.text('Plex'));
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, 'https://plex.example');
    await tester.enterText(fields.last, 'dummy');
    await tap(tester, find.text('测试连接'));
    expect(find.text('连接成功'), findsOneWidget);
    expect(services.current, isNull);
    await tap(tester, find.text('进入'));
    expectRecommendation('Rain');
    await tap(tester, find.text('搜索曲库'));
    await tester.enterText(fields, 'Ra');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(queries, [null, 'Ra']);
    await tap(tester, find.text('Rain'));
    final track = player.current!;
    expect(track.source, MusicSource.plex);
    final playable = await services.resolve(track);
    expect(
      playable.uri.toString(),
      'https://plex.example/library/parts/8/555/file.mp3',
    );
    expect(
      services.streamHeaders(track, playable.uri)['X-Plex-Token'],
      'dummy',
    );
    await tap(tester, find.byTooltip('切换音乐服务'));
    expect(
      () => services.streamHeaders(track, playable.uri),
      throwsA(isA<MusicError>()),
    );
    await tap(tester, find.text('Plex'));
    expect(
      tester.widget<TextField>(fields.first).controller!.text,
      'https://plex.example',
    );
    expect(tester.widget<TextField>(fields.last).controller!.text, isEmpty);
  });

  testWidgets('Navidrome 试连不保存，进入后复用验证、推荐、搜索、播放、忘记', (tester) async {
    final methods = <String>[];
    final services = await launchPicker(
      tester,
      size: const Size(375, 667),
      handler: (request) async {
        final method = request.url.pathSegments.last;
        methods.add(method);
        const row = '{"id":"109","title":"Rain","artist":"Sun"}';
        final payload = switch (method) {
          'ping.view' => '',
          'getRandomSongs.view' => ',"randomSongs":{"song":[$row]}',
          'search3.view' => ',"searchResult3":{"song":[$row]}',
          _ => throw StateError('Unexpected request'),
        };
        return http.Response(
          '{"subsonic-response":{"status":"ok"$payload}}',
          200,
        );
      },
    );
    await tap(tester, find.text('Navidrome'));
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, 'https://demo.example/nav');
    await tester.enterText(fields.at(1), 'guest');
    await tester.enterText(fields.last, 'dummy');
    await tap(tester, find.text('测试连接'));
    expect(find.text('连接成功'), findsOneWidget);
    expect(services.current, isNull);
    expect(library.lastService, isNull);
    await tap(tester, find.text('进入'));
    expect(methods, ['ping.view', 'getRandomSongs.view']);
    expectRecommendation('Rain');
    await tap(tester, find.text('搜索曲库'));
    expect(find.text('Navidrome'), findsOneWidget);
    await tester.enterText(fields, 'Ra');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(methods.last, 'search3.view');
    await tap(tester, find.text('Rain'));
    final track = player.current!;
    final playable = await services.resolve(track);
    expect(playable.uri.path, '/nav/rest/stream.view');
    expect(playable.uri.queryParameters['id'], '109');
    await tap(tester, find.byTooltip('切换音乐服务'));
    await expectLater(services.resolve(track), throwsA(isA<MusicError>()));
    await tap(tester, find.text('Navidrome'));
    expect(
      tester.widget<TextField>(fields.first).controller!.text,
      'https://demo.example/nav',
    );
    expect(tester.widget<TextField>(fields.at(1)).controller!.text, isEmpty);
    expect(tester.widget<TextField>(fields.last).controller!.text, isEmpty);
    await tap(tester, find.text('忘记地址'));
    expect(library.profileFor(ServiceKind.navidrome), isNull);
    expect(library.lastService, isNull);
  });

  Future<void> signInNavidrome(WidgetTester tester, String username) async {
    await tap(tester, find.text('Navidrome'));
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, 'https://demo.example/nav');
    await tester.enterText(fields.at(1), username);
    await tester.enterText(fields.last, 'dummy');
    await tap(tester, find.text('连接'));
    expectRecommendation('随机试听');
  }

  Future<ClientConnections> connectNavidrome(
    WidgetTester tester,
    FutureOr<Map<String, Object>> Function(Uri uri) onLibraryRequest, {
    Map<String, Object> Function()? onRecommendations,
    String username = 'guest',
    Size size = const Size(375, 667),
  }) async {
    final services = await launchPicker(
      tester,
      size: size,
      handler: (request) async {
        final payload = switch (request.url.pathSegments.last) {
          'ping.view' => const <String, Object>{},
          'getRandomSongs.view' =>
            onRecommendations?.call() ??
                const {
                  'randomSongs': {
                    'song': [
                      {'id': 'preview', 'title': '随机试听'},
                    ],
                  },
                },
          _ => await onLibraryRequest(request.url),
        };
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'subsonic-response': {'status': 'ok', ...payload},
            }),
          ),
          200,
        );
      },
    );
    await signInNavidrome(tester, username);
    return services;
  }

  Map<String, Object> songsPage(int start, int end) => {
    'searchResult3': {
      'song': [
        for (var i = start; i < end; i++) {'id': 's$i', 'title': '歌曲 $i'},
      ],
    },
  };

  testWidgets('Navidrome 首页点最近添加才查最新专辑，返回不重新请求推荐', (tester) async {
    final requests = <String>[];
    var recommendations = 0;
    await connectNavidrome(
      tester,
      (uri) {
        requests.add(uri.pathSegments.last);
        if (uri.pathSegments.last == 'getAlbum.view') {
          expect(uri.queryParameters['id'], 'latest');
          return {
            'album': {
              'id': 'latest',
              'name': '最新专辑',
              'song': [
                {'id': 'song', 'title': '新曲'},
              ],
            },
          };
        }
        expect(uri.queryParameters['type'], 'newest');
        return {
          'albumList2': {
            'album': [
              {'id': 'latest', 'name': '最新专辑'},
            ],
          },
        };
      },
      onRecommendations: () {
        recommendations++;
        return {
          'randomSongs': {
            'song': [
              {'id': 'preview', 'title': '随机试听'},
            ],
          },
        };
      },
    );
    expect(requests, isEmpty);
    await tap(tester, find.text('最近添加'));
    expect(find.text('最新专辑'), findsOneWidget);
    expect(requests, ['getAlbumList2.view']);
    await tap(tester, find.byType(BackButton));
    expectRecommendation('随机试听');
    expect(recommendations, 1);
    expect(player.current, isNull);
    expect(requests, ['getAlbumList2.view']);
    await tap(tester, find.text('最新专辑'));
    expect(requests, ['getAlbumList2.view', 'getAlbum.view']);
    expect(player.current?.title, '新曲');
  });

  Map<String, Object> commutePlaylist(
    Uri uri, {
    List<String> titles = const ['B', 'A', 'B'],
  }) {
    final list = {'id': 'p', 'name': '晨间通勤', 'songCount': titles.length};
    if (uri.pathSegments.last == 'getPlaylists.view') {
      return {
        'playlists': {
          'playlist': [list],
        },
      };
    }
    expect(uri.pathSegments.last, 'getPlaylist.view');
    expect(uri.queryParameters['id'], 'p');
    return {
      'playlist': {
        ...list,
        'entry': [
          for (final title in titles)
            {'id': title, 'title': title, 'track': title == 'B' ? 1 : 2},
        ],
      },
    };
  }

  Iterable<String> songTitles(WidgetTester tester) => tester
      .widgetList<SongRow>(find.byType(SongRow))
      .map((row) => row.song.title);

  testWidgets('Navidrome 歌单排序在刷新、重新进入和首页播放中沿用', (tester) async {
    var titles = ['B', 'A', 'B'];
    await connectNavidrome(
      tester,
      (uri) => commutePlaylist(uri, titles: titles),
    );
    await tap(tester, find.text('播放列表'));
    await tap(tester, find.text('晨间通勤'));
    expect(songTitles(tester), titles);
    await tap(tester, find.byTooltip('歌单排序'));
    await tap(tester, find.text('按歌曲名排序'));
    expect(songTitles(tester), ['A', 'B', 'B']);

    titles = ['B', 'C', 'B'];
    await tap(tester, find.byTooltip('刷新歌曲'));
    expect(songTitles(tester), ['B', 'B', 'C']);
    await tap(tester, find.byTooltip('返回播放列表'));
    await tap(tester, find.text('晨间通勤'));
    expect(songTitles(tester), ['B', 'B', 'C']);

    // Play directly from home in a new session, before opening the detail.
    await tap(tester, find.byTooltip('切换音乐服务'));
    await signInNavidrome(tester, 'guest');
    expect(player.current, isNull);
    await tap(tester, find.text('晨间通勤'));
    expect(player.tracks.map((song) => song.title), ['B', 'B', 'C']);
    expect(player.index, 0);
  });

  testWidgets('Navidrome 服务器歌单排序按账号隔离', (tester) async {
    Future<void> openPlaylist() async {
      await tap(tester, find.text('播放列表'));
      await tap(tester, find.text('晨间通勤'));
    }

    await connectNavidrome(tester, commutePlaylist, username: 'alice');
    await openPlaylist();
    await tap(tester, find.byTooltip('歌单排序'));
    await tap(tester, find.text('按歌曲名排序'));
    expect(songTitles(tester), ['A', 'B', 'B']);

    await tap(tester, find.byTooltip('切换音乐服务'));
    await signInNavidrome(tester, 'bob');
    await openPlaylist();
    expect(songTitles(tester), ['B', 'A', 'B']);
    await tap(tester, find.byTooltip('歌单排序'));
    await tap(tester, find.text('按音轨号排序'));
    expect(songTitles(tester), ['B', 'B', 'A']);

    await tap(tester, find.byTooltip('切换音乐服务'));
    await signInNavidrome(tester, 'alice');
    await openPlaylist();
    expect(songTitles(tester), ['A', 'B', 'B']);
    expect(player.current, isNull);
  });

  testWidgets('Navidrome 首页歌单取消后不抢播，再点按排序保留重复项', (tester) async {
    final pending = Completer<void>();
    var reads = 0;
    final services = await connectNavidrome(tester, (uri) async {
      if (uri.pathSegments.last == 'getPlaylist.view' && ++reads == 2) {
        await pending.future;
      }
      return commutePlaylist(uri);
    });
    expect(find.text('最近歌单'), findsNothing);
    await tap(tester, find.text('播放列表'));
    await tap(tester, find.text('晨间通勤'));
    await tap(tester, find.byTooltip('歌单排序'));
    await tap(tester, find.text('按歌曲名排序'));
    await tap(tester, find.text('首页'));
    expect(services.current!.gateway.history!.recentLists.single.id, 'p');
    expect(reads, 1);
    await tester.tap(find.text('晨间通勤'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(reads, 2);
    await tester.tap(find.text('晨间通勤'));
    pending.complete();
    await tester.pumpAndSettle();
    expect(player.current, isNull);
    await tap(tester, find.text('晨间通勤'));
    expect(player.tracks.map((e) => e.title), ['A', 'B', 'B']);
    expect(reads, 3);
  });

  testWidgets('Meting 双倍字号可清空账号历史，保留上次进度，点击后才出声', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final profile = ServiceProfile(ServiceKind.meting, 'https://demo.example');
    library.gateway = profile.address;
    const first = Track(
      id: 'm1',
      source: MusicSource.kugou,
      title: '旧时光',
      artist: '小明',
    );
    const other = Track(
      id: 'm2',
      source: MusicSource.netease,
      title: '一起听海',
      artist: '小溪',
    );
    final history = library.openHistory('session', gateway.canAccess);
    gateway.history = history;
    history.markPlayed(first);
    history.markPlayed(other);
    history.resume.save(
      [first, other],
      1,
      const Duration(seconds: 75),
      RepeatMode.one,
    );
    await tester.pumpWidget(
      OpenM(
        home: Shell(
          library: library,
          gateway: gateway,
          player: player,
          service: profile,
          onSwitch: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('听到 1:15 · 在线队列 2 首'), findsOneWidget);
    expect(player.current, isNull);
    expect(gateway.requests, isEmpty);
    expect(history.recent, hasLength(2));
    await tester.scrollUntilVisible(
      find.text('全部 2 首'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('全部 2 首').hitTestable(), findsOneWidget);
    await tester.tap(find.text('全部 2 首'));
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('清空最近播放'));
    await tap(tester, find.text('清空'));
    expect(history.recent, isEmpty);
    await tap(tester, find.byType(BackButton));
    expect(player.current, isNull);
    await tester.scrollUntilVisible(
      find.text('继续播放'),
      -140,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续播放'));
    await tester.pumpAndSettle();
    expect(player.current?.key, other.key);
    expect(player.position.inSeconds, 75);
    expect(player.repeat, RepeatMode.one);
    expect(player.playing, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('随心听只在点播时启动，浏览和刷新不会替换队列，缩窗不重新取歌', (tester) async {
    var requests = 0;
    await connectNavidrome(
      tester,
      (_) => fail('浏览推荐不应请求其他接口'),
      size: const Size(1152, 720),
      onRecommendations: () => {
        'randomSongs': {
          'song': [
            {'id': 'a', 'title': ++requests == 1 ? '随机试听' : '新推荐'},
            if (requests == 1) {'id': 'b', 'title': '落日'},
            if (requests == 1) {'id': 'c', 'title': '微风'},
          ],
        },
      },
    );
    final feature = find.byType(ListeningFeature);
    final ahead = find.byTooltip('浏览下一首推荐');
    final back = find.byTooltip('浏览上一首推荐');
    expect(find.byType(MusicSidebar), findsOneWidget);
    await tap(tester, back);
    expect(find.widgetWithText(ListeningFeature, '微风'), findsOneWidget);
    await tap(tester, ahead);
    expectRecommendation('随机试听');
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(find.byType(MusicSidebar), findsNothing);
    expect(find.text('播放列表').hitTestable(), findsOneWidget);
    await tester.fling(feature, const Offset(-180, 0), 850);
    await tester.pumpAndSettle();
    expectRecommendation('落日');
    expect(player.current, isNull);
    await tap(tester, featureAction('播放'));
    expect(player.index, 1);
    expect(player.tracks.map((song) => song.title), ['随机试听', '落日', '微风']);
    await player.seek(const Duration(seconds: 5));
    await tap(tester, featureAction('暂停'));
    expect(player.playing, isFalse);
    await tap(tester, featureAction('播放'));
    expect(player.position.inSeconds, 5);
    await tap(tester, ahead);
    expectRecommendation('微风');
    expect(player.current?.title, '落日');
    await tap(tester, find.text('搜索曲库'));
    expect(
      tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
      isTrue,
    );
    await tap(tester, find.text('首页'));
    expectRecommendation('微风');
    expect(requests, 1);
    await tap(tester, find.widgetWithText(SongRow, '随机试听'));
    expect(featureAction('暂停'), findsOneWidget);
    await tap(tester, find.text('换一批'));
    expect(requests, 2);
    expectRecommendation('新推荐');
    expect(ahead, findsNothing);
    expect(player.current?.title, '随机试听');
    expect(player.tracks, hasLength(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('推荐失败或为空仍可进入服务器曲库，重试不打断原队列', (tester) async {
    var calls = 0;
    await connectNavidrome(
      tester,
      (_) => songsPage(0, 1),
      onRecommendations: () => switch (++calls) {
        1 => {
          'randomSongs': {
            'song': [
              {'id': '1', 'title': '随机试听'},
            ],
          },
        },
        2 => {
          'status': 'failed',
          'error': {'code': 50},
        },
        _ => {'randomSongs': <String, Object>{}},
      },
    );
    await tap(tester, featureAction('播放'));
    await tap(tester, find.text('换一批'));
    expect(find.byType(ListeningFeature), findsNothing);
    await tap(tester, find.text('重试'));
    expect(find.text('暂无推荐，试试搜索曲库。'), findsOneWidget);
    expect(find.text('搜索曲库'), findsOneWidget);
    await tap(tester, find.text('全部音乐'));
    expect(find.text('歌曲 0'), findsOneWidget);
    expect(player.current?.title, '随机试听');
    expect(player.playing, isTrue);
    expect(calls, 3);
  });

  testWidgets('本机侧栏支持直接打开分区，切换为窄屏后仍停在原分区', (tester) async {
    await launch(tester, seed: true, size: const Size(960, 620));
    final sidebar = find.byType(MusicSidebar);
    await tap(tester, find.descendant(of: sidebar, matching: find.text('歌单')));
    expect(find.text('新建歌单'), findsOneWidget);
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(sidebar, findsNothing);
    expect(find.text('新建歌单'), findsOneWidget);
    await tap(tester, find.text('首页'));
    expect(find.text('新加入'), findsOneWidget);
    await tap(tester, featureAction('播放'));
    expect(player.playing, isTrue);
    expect(find.text('当前曲目'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  Finder songScroll() => find
      .ancestor(
        of: find.byType(SongRow).first,
        matching: find.byType(Scrollable),
      )
      .first;

  testWidgets('Navidrome 收藏会刷新列表；取消收藏不改变本机和当前队列', (tester) async {
    var starred = false;
    const song = {'id': 'a', 'title': '潮汐'};
    await connectNavidrome(tester, (uri) {
      switch (uri.pathSegments.last) {
        case 'search3.view':
          return {
            'searchResult3': {
              'song': [song],
            },
          };
        case 'getStarred2.view':
          return {
            'starred2': {
              'song': [if (starred) song],
            },
          };
        case 'star.view':
        case 'unstar.view':
          expect(uri.queryParameters['id'], 'a');
          starred = uri.pathSegments.last == 'star.view';
          return {};
        default:
          fail('意外请求');
      }
    }, size: const Size(1024, 760));
    await tap(tester, find.text('全部音乐'));
    await tap(tester, find.byTooltip('收藏到服务器'));
    expect(starred, isTrue);
    await tap(tester, find.text('我的收藏'));
    expect(find.text('潮汐'), findsOneWidget);
    await tap(tester, find.byType(SongRow));
    await tap(tester, find.byTooltip('取消服务器收藏').first);
    expect(starred, isFalse);
    expect(find.textContaining('还没有收藏歌曲'), findsOneWidget);
    expect(player.tracks.single.title, '潮汐');
    expect(library.tracks, isEmpty);
  });

  testWidgets('Navidrome 排序后只移除所选重复项，确认前不提交，播放队列不变', (tester) async {
    final tracks = ['Beach', 'Air', 'Beach'];
    int? removed;
    await connectNavidrome(tester, (uri) {
      final playlist = {
        'name': '通勤',
        'id': 'p',
        'owner': 'guest',
        'songCount': tracks.length,
      };
      switch (uri.pathSegments.last) {
        case 'getPlaylists.view':
          return {
            'playlists': {
              'playlist': [playlist],
            },
          };
        case 'getPlaylist.view':
          return {
            'playlist': {
              ...playlist,
              'entry': [
                for (final title in tracks) {'id': title, 'title': title},
              ],
            },
          };
        case 'updatePlaylist.view':
          removed = int.parse(uri.queryParameters['songIndexToRemove']!);
          tracks.removeAt(removed!);
          return {};
        default:
          fail('意外请求');
      }
    }, size: const Size(1100, 780));
    await tap(tester, find.text('播放列表'));
    await tap(tester, find.text('通勤'));
    await tap(tester, find.text('播放全部'));
    await tap(tester, find.byTooltip('歌单排序'));
    await tap(tester, find.text('按歌曲名排序'));
    await tap(tester, find.byTooltip('歌曲选项').at(1));
    await tap(tester, find.text('从服务器歌单移除'));
    expect(removed, isNull);
    await tap(tester, find.text('移除'));
    expect(removed, 0);
    expect(tracks, ['Air', 'Beach']);
    expect(find.byType(SongRow), findsNWidgets(2));
    expect(player.tracks.map((t) => t.title), ['Beach', 'Air', 'Beach']);
    await tap(tester, find.byTooltip('返回播放列表'));
    expect(find.textContaining('2 首'), findsOneWidget);
  });

  testWidgets('Navidrome 歌单增改删明确区分本机和当前账号，取消删除不写入', (tester) async {
    String? name;
    var count = 0;
    final writes = <String>[];
    await connectNavidrome(tester, (uri) {
      final args = uri.queryParameters;
      switch (uri.pathSegments.last) {
        case 'getPlaylists.view':
          return {
            'playlists': {
              'playlist': [
                if (name != null)
                  {
                    'name': name,
                    'owner': 'guest',
                    'id': 'p',
                    'songCount': count,
                  },
                {'name': '只读歌单', 'owner': 'other', 'id': 'q'},
              ],
            },
          };
        case 'createPlaylist.view':
          name = args['name'];
        case 'updatePlaylist.view':
          if (args.containsKey('name')) name = args['name'];
          if (args['songIdToAdd'] == 's0') count++;
        case 'deletePlaylist.view':
          name = null;
        case 'search3.view':
          return songsPage(0, 1);
        default:
          fail('意外请求');
      }
      writes.add(uri.pathSegments.last);
      return {};
    }, size: const Size(1024, 720));
    await tap(tester, find.text('播放列表'));
    expect(find.byTooltip('管理服务器歌单'), findsNothing);
    await tap(tester, find.byTooltip('新建服务器歌单'));
    await tester.enterText(find.byType(TextField), '午间');
    await tap(tester, find.text('创建'));
    await tap(tester, find.byTooltip('管理服务器歌单'));
    await tap(tester, find.text('重命名服务器歌单'));
    await tester.enterText(find.byType(TextField), '轻音乐');
    await tap(tester, find.text('保存'));
    expect(find.text('轻音乐'), findsOneWidget);
    await tap(tester, find.text('全部音乐'));
    await tap(tester, find.byTooltip('歌曲选项'));
    await tap(tester, find.text('加入服务器歌单'));
    expect(find.text('只读歌单'), findsNothing);
    await tap(tester, find.text('轻音乐'));
    expect(count, 1);
    await tap(tester, find.text('播放列表'));
    for (final label in ['取消', '删除']) {
      await tap(tester, find.byTooltip('管理服务器歌单'));
      await tap(tester, find.text('删除服务器歌单'));
      expect(name, '轻音乐');
      await tap(tester, find.text(label));
    }
    expect(writes, [
      'createPlaylist.view',
      'updatePlaylist.view',
      'updatePlaylist.view',
      'deletePlaylist.view',
    ]);
    expect(name, isNull);
    expect(library.playlists, isEmpty);
    expect(find.text('只读歌单'), findsOneWidget);
  });

  testWidgets('Navidrome 索引手动同步后本地筛选，清除不动在线列表', (tester) async {
    var calls = 0;
    await connectNavidrome(tester, (uri) {
      calls++;
      return songsPage(0, 3);
    }, size: const Size(320, 568));
    await tap(tester, find.text('全部音乐'));
    await tap(tester, find.byTooltip('同步曲库'));
    expect(calls, 1);
    await tap(tester, find.text('开始同步'));
    expect(calls, 2);
    await tester.enterText(find.byType(TextField), '歌曲 1');
    await tester.pumpAndSettle();
    expect(find.text('共 1 首'), findsOneWidget);
    // At 320px the result sits below the index status and search controls.
    await tester.drag(
      find.byType(CustomScrollView).first,
      const Offset(0, -240),
    );
    await tester.pumpAndSettle();
    expect(find.text('歌曲 2'), findsNothing);
    expect(find.byType(SongRow), findsOneWidget);
    expect(
      find.descendant(of: find.byType(SongRow), matching: find.text('歌曲 1')),
      findsOneWidget,
    );
    await tester.drag(
      find.byType(CustomScrollView).first,
      const Offset(0, 320),
    );
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('清除本机索引'));
    await tap(tester, find.text('清除'));
    await tap(tester, find.byTooltip('返回在线曲库'));
    expect(find.text('歌曲 2'), findsOneWidget);
    expect(calls, 2);
  });

  testWidgets('Navidrome 全部音乐按需分页，播放全部自动补齐后续页并去重', (tester) async {
    final offsets = <int>[];
    final services = await connectNavidrome(tester, (uri) {
      expect(uri.path, '/nav/rest/search3.view');
      expect(uri.queryParameters['query'], '""');
      expect(uri.queryParameters['songCount'], '100');
      final offset = int.parse(uri.queryParameters['songOffset']!);
      offsets.add(offset);
      return switch (offset) {
        0 => songsPage(0, 100),
        100 => songsPage(99, 199),
        200 => songsPage(199, 201),
        _ => fail('错误的分页位置'),
      };
    });
    expect(offsets, isEmpty);
    await tap(tester, find.text('全部音乐'));
    expect(offsets, [0]);
    expect(find.text('歌曲 0'), findsOneWidget);
    expect(find.text('随机试听'), findsNothing);
    await tap(tester, find.textContaining('播放全部'));
    expect(offsets, [0, 100, 200]);
    expect(player.tracks.map((t) => t.title), [
      for (var i = 0; i < 201; i++) '歌曲 $i',
    ]);
    expect(player.index, 0);
    final last = await services.resolve(player.tracks.last);
    expect(last.uri.queryParameters['id'], 's200');
    expect(library.tracks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Navidrome 音乐库默认显示服务器歌曲，手动加载下一页后能直接选歌', (tester) async {
    final offsets = <int>[];
    await connectNavidrome(tester, (uri) {
      expect(uri.path, '/nav/rest/search3.view');
      final offset = int.parse(uri.queryParameters['songOffset']!);
      offsets.add(offset);
      return offset == 0 ? songsPage(0, 100) : songsPage(100, 102);
    });
    await tap(tester, find.text('音乐库'));
    expect(find.text('歌曲 0'), findsOneWidget);
    final more = find.textContaining('加载更多');
    final scroll = songScroll();
    await tester.scrollUntilVisible(more, 400, scrollable: scroll);
    await tap(tester, more);
    expect(offsets, [0, 100]);
    final position = tester.state<ScrollableState>(scroll).position;
    expect(position.extentBefore, greaterThan(1000), reason: '翻页不能跳回开头');
    await tester.scrollUntilVisible(
      find.text('歌曲 101'),
      160,
      scrollable: scroll,
      maxScrolls: 4,
    );
    await tap(tester, find.text('歌曲 101'));
    expect(player.current?.title, '歌曲 101');
    expect(player.index, 101);
    expect(player.tracks, hasLength(102));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Navidrome 播放全部加载中切换服务，不追加旧曲目或打断本机播放', (tester) async {
    final second = Completer<Map<String, Object>>();
    final offsets = <int>[];
    final services = await connectNavidrome(tester, (uri) {
      final offset = int.parse(uri.queryParameters['songOffset']!);
      offsets.add(offset);
      return offset == 0 ? songsPage(0, 100) : second.future;
    });
    await tap(tester, find.text('全部音乐'));
    await tester.tap(find.textContaining('播放全部'));
    await tester.pump();
    expect(offsets, [0, 100]);
    await tap(tester, find.byTooltip('切换音乐服务'));
    await tap(tester, find.text('本地音乐'));
    await player.start([const Track(id: '1', title: '本地', artist: '小明')], 0);
    second.complete(songsPage(100, 200));
    await tester.pumpAndSettle();
    expect(offsets, [0, 100]);
    expect(services.current?.profile.kind, ServiceKind.local);
    expect(player.tracks.single.source, MusicSource.local);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Navidrome 搜索分页过程中取消播放全部，不抢播或加载第三页', (tester) async {
    final pending = Completer<Map<String, Object>>();
    final offsets = <int>[];
    await connectNavidrome(tester, (uri) {
      expect(uri.queryParameters['query'], '星 & 海');
      final offset = int.parse(uri.queryParameters['songOffset']!);
      offsets.add(offset);
      return offset == 0 ? songsPage(0, 100) : pending.future;
    });
    await tap(tester, find.text('搜索曲库'));
    await tester.enterText(find.byType(TextField), ' 星 & 海 ');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(offsets, [0]);
    await tester.tap(find.text('播放全部'));
    await tester.pump();
    await tester.tap(find.text('取消'));
    await tester.pump();
    pending.complete(songsPage(100, 200));
    await tester.pumpAndSettle();
    expect(offsets, [0, 100]);
    expect(player.tracks, isEmpty);
    expect(find.text('已加载 200 首'), findsOneWidget);
  });

  testWidgets('Navidrome 自动翻页遇到整页不可播放数据会暂停，仍可手动翻页', (tester) async {
    final offsets = <int>[];
    await connectNavidrome(tester, (uri) {
      final offset = int.parse(uri.queryParameters['songOffset']!);
      offsets.add(offset);
      if (offset == 0) return songsPage(0, 100);
      if (offset > 100) return songsPage(200, 201);
      return {
        'searchResult3': {
          'song': List.generate(
            100,
            (i) => {'id': 'video-$i', 'isVideo': true},
          ),
        },
      };
    });
    await tap(tester, find.text('全部音乐'));
    await tap(tester, find.text('播放全部'));
    expect(offsets, [0, 100]);
    expect(player.tracks, isEmpty);
    expect(find.textContaining('请手动加载更多'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    final scroll = songScroll();
    await tester.scrollUntilVisible(find.text('加载更多'), 400, scrollable: scroll);
    await tap(tester, find.text('加载更多'));
    expect(offsets, [0, 100, 200]);
    await tester.scrollUntilVisible(
      find.text('播放全部'),
      -400,
      scrollable: scroll,
    );
    await tap(tester, find.text('播放全部'));
    expect(player.tracks, hasLength(101));
    expect(player.tracks.last.title, '歌曲 200');
  });

  testWidgets('Navidrome 窄屏大字：权限失败、重试、空列表与空歌单可区分', (tester) async {
    var attempts = 0;
    await connectNavidrome(tester, (uri) {
      if (uri.path.endsWith('search3.view')) return songsPage(0, 1);
      if (uri.path.endsWith('getPlaylist.view')) {
        return {
          'playlist': {'id': '7', 'songCount': 0},
        };
      }
      attempts++;
      if (attempts == 1) {
        return {
          'status': 'failed',
          'error': {'code': 50, 'message': 'private'},
        };
      }
      if (attempts == 2) return {'playlists': <String, Object>{}};
      return {
        'playlists': {
          'playlist': [
            {'id': '7', 'name': '夜晚', 'songCount': 0},
          ],
        },
      };
    }, size: const Size(320, 568));
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    await tap(tester, find.text('全部音乐'));
    expect(find.text('播放全部'), findsOneWidget);
    await tap(tester, find.text('播放列表'));
    expect(find.textContaining('权限'), findsOneWidget);
    await tap(tester, find.text('重试'));
    expect(find.textContaining('没有可见的播放列表'), findsOneWidget);
    await tap(tester, find.byTooltip('刷新播放列表'));
    await tap(tester, find.text('夜晚'));
    expect(find.textContaining('还没有歌曲'), findsOneWidget);
    expect(find.text('播放全部'), findsNothing);
  });

  testWidgets('桌面歌单排序：重复歌曲高亮随排序移动，不改播放中的队列，刷新后沿用', (tester) async {
    var loads = 0;
    await connectNavidrome(tester, (uri) {
      if (uri.path.endsWith('getPlaylists.view')) {
        return {
          'playlists': {
            'playlist': [
              {'id': '7', 'name': '周末'},
            ],
          },
        };
      }
      expect(uri.path, endsWith('/getPlaylist.view'));
      loads++;
      return {
        'playlist': {
          'id': '7',
          'entry': [
            for (final name in ['Beach', 'Air', 'Beach'])
              {'id': name, 'title': name, 'track': name == 'Air' ? 10 : 2},
          ],
        },
      };
    }, size: const Size(1024, 664));
    await tap(tester, find.text('播放列表'));
    await tap(tester, find.text('周末'));
    final rows = find.byType(SongRow);
    Iterable<String> titles() =>
        tester.widgetList<SongRow>(rows).map((row) => row.song.title);
    await tap(tester, rows.first);
    await tap(tester, find.byTooltip('歌单排序'));
    expect(tester.getTopLeft(find.text('请选择排序方式')).dx, greaterThan(512));
    await tap(tester, find.text('按歌曲名排序'));
    expect(titles(), ['Air', 'Beach', 'Beach']);
    expect(player.tracks.map((t) => t.title), ['Beach', 'Air', 'Beach']);
    expect(tester.widgetList<SongRow>(rows).map((r) => r.selected), [
      false,
      true,
      false,
    ]);
    await tap(tester, rows.last);
    expect(player.tracks.map((t) => t.title), ['Air', 'Beach', 'Beach']);
    expect(player.index, 2);
    expect(loads, 1);
    await tap(tester, find.byTooltip('刷新歌曲'));
    expect(titles(), ['Air', 'Beach', 'Beach']);
    expect(tester.widgetList<SongRow>(rows).map((r) => r.selected), [
      false,
      false,
      true,
    ]);
    await tap(tester, find.byTooltip('返回播放列表'));
    await tap(tester, find.text('周末'));
    expect(titles(), ['Air', 'Beach', 'Beach']);
    await tap(tester, find.byTooltip('歌单排序'));
    await tap(tester, find.text('按音轨号排序'));
    await tap(tester, find.text('播放全部'));
    expect(player.tracks.map((t) => t.title), ['Beach', 'Beach', 'Air']);
    await tap(tester, find.byTooltip('歌单排序'));
    await tap(tester, find.text('原始顺序'));
    expect(titles(), ['Beach', 'Air', 'Beach']);
    expect(loads, 3);
  });

  testWidgets('Navidrome 服务器播放列表可刷新，播放保序且不与本机歌单混用', (tester) async {
    library.createPlaylist('只在本机');
    var revision = 0;
    final requests = <String>[];
    await connectNavidrome(tester, (uri) {
      final method = uri.pathSegments.last;
      requests.add(method);
      final playlist = {
        'id': 'list&1',
        'name': revision == 0 ? '每日通勤' : '周末出游',
        'owner': 'guest',
        'songCount': 3,
      };
      if (method == 'getPlaylists.view') {
        return {
          'playlists': {
            'playlist': [playlist],
          },
        };
      }
      expect(method, 'getPlaylist.view');
      expect(uri.queryParameters['id'], 'list&1');
      return {
        'playlist': {
          ...playlist,
          'entry': [
            for (final title in ['潮汐', '夜色', '潮汐'])
              {'id': title, 'title': title},
          ],
        },
      };
    }, size: const Size(1152, 720));
    expect(requests, isEmpty);
    await tap(tester, find.text('播放列表'));
    expect(requests, ['getPlaylists.view']);
    expect(find.text('只在本机'), findsNothing);
    await tap(tester, find.text('每日通勤'));
    expect(requests.last, 'getPlaylist.view');
    expect(find.text('潮汐'), findsNWidgets(2));
    await tap(tester, find.byType(SongRow).last);
    expect(player.index, 2);
    final rows = tester.widgetList<SongRow>(find.byType(SongRow));
    expect(rows.map((r) => r.selected), [false, false, true]);
    await tap(tester, find.textContaining('播放全部'));
    expect(player.index, 0);
    expect(player.tracks.map((t) => t.title), ['潮汐', '夜色', '潮汐']);
    await tap(tester, find.byTooltip('返回播放列表'));
    revision++;
    await tap(tester, find.byTooltip('刷新播放列表'));
    expect(find.text('周末出游'), findsOneWidget);
    expect(find.text('每日通勤'), findsNothing);
    await tap(tester, find.text('本机'));
    await tap(tester, find.text('歌单'));
    expect(find.text('只在本机'), findsOneWidget);
    expect(find.text('周末出游'), findsNothing);
    expect(library.playlists.single.count, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('退出连接页后的延迟响应不能覆盖本地会话', (tester) async {
    final response = Completer<http.Response>();
    final services = await launchPicker(
      tester,
      handler: (_) => response.future,
    );
    await tap(tester, find.text('Subsonic'));
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, 'https://host.example');
    await tester.enterText(fields.at(1), 'guest');
    await tester.enterText(fields.last, 'dummy');
    await tester.tap(find.text('连接'));
    await tester.pump();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tap(tester, find.text('本地音乐'));
    response.complete(
      http.Response('{"subsonic-response":{"status":"ok"}}', 200),
    );
    await tester.pumpAndSettle();
    expect(services.current?.profile.kind, ServiceKind.local);
    expect(library.profileFor(ServiceKind.subsonic), isNull);
    expect(tester.takeException(), isNull);
  });

  test('迁移旧 JSON 地址，直连规范化，拒绝携带凭据的 URL', () {
    library.gateway = 'https://old.example/openm.json';
    expect(library.profileFor(ServiceKind.meting)?.compatible, isTrue);
    expect(library.lastService, ServiceKind.meting);
    library.forgetService(ServiceKind.meting);
    expect(library.gateway, isEmpty);
    final profile = ServiceProfile(
      ServiceKind.meting,
      ' https://music.example/ ',
    );
    expect(profile.address, 'https://music.example/api');
    library.rememberService(profile);
    expect(library.profileFor(ServiceKind.meting)?.source, MusicSource.kugou);
    for (final invalid in [
      'https://guest@x.example',
      'https://x.example/?key=x',
      'https://x.example/#x',
      'https://x.example:0',
      'http://x.example',
    ]) {
      expect(
        () => ServiceProfile(ServiceKind.meting, invalid),
        throwsA(isA<MusicError>()),
      );
    }
  });

  test('Meting 试连忽略旧档案音源，成功后才允许进入并保存', () async {
    final services = ClientConnections(
      library,
      client: () => MockClient((request) async {
        expect(request.url.queryParameters.containsKey('server'), isFalse);
        expect(request.url.queryParameters['type'], 'search');
        return http.Response('[]', 200);
      }),
    );
    final profile = ServiceProfile(
      ServiceKind.meting,
      'https://music.example/api',
      source: MusicSource.tencent,
    );
    final connection = await services.probe(profile);
    expect(connection.gateway.meting, isNotNull);
    expect(library.lastService, isNull);
    services.enter(connection);
    expect(library.profileFor(ServiceKind.meting)?.source, MusicSource.tencent);
  });

  for (final size in [
    const Size(320, 568),
    const Size(375, 667),
    const Size(1152, 720),
  ]) {
    testWidgets('首次启动无需滚动即可看到完整搜索入口 $size', (tester) async {
      tester.view.padding = const FakeViewPadding(top: 20);
      await launch(tester, size: size);
      final entry = find.ancestor(
        of: find.text('搜索在线音乐'),
        matching: find.bySubtype<TextButton>(),
      );
      final bottom = size.width >= 760
          ? size.height
          : tester.getTopLeft(find.byType(NavigationBar)).dy;
      expect(tester.getBottomLeft(entry).dy, lessThanOrEqualTo(bottom));
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.text('设置授权网关'), findsOneWidget);
    });
  }

  testWidgets('小屏超大字体保留滚动和两个首屏操作', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await launch(tester, size: const Size(320, 568));
    expect(find.text('导入本地音乐'), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pumpAndSettle();
    await tester.tap(find.text('搜索在线音乐'));
    await tester.pumpAndSettle();
    expect(find.text('设置授权网关'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏无曲库可导入，网关表单拒绝 HTTP，支持关闭', (tester) async {
    await launch(tester, size: const Size(320, 568));
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('导入本地音乐'), findsOneWidget);
    expect(player.current, isNull);
    await tap(tester, find.text('搜索在线音乐'));
    await tap(tester, find.text('设置授权网关'));
    await tester.enterText(find.byType(TextFormField), 'http://example.org');
    await tap(tester, find.text('保存'));
    expect(library.gateway, isEmpty);
    expect(find.textContaining('不含用户信息'), findsOneWidget);
    await tester.enterText(
      find.byType(TextFormField),
      'https://example.org/api',
    );
    await tap(tester, find.text('保存'));
    expect(gateway.configured, isTrue);
    await tap(tester, find.text('我的'));
    await tap(tester, find.text('授权网关'));
    await tester.enterText(find.byType(TextFormField), '');
    await tap(tester, find.text('保存'));
    expect(gateway.configured, isFalse);
  });

  testWidgets('本地搜索、收藏和移除只影响应用副本', (tester) async {
    await launch(tester, seed: true);
    await tap(tester, find.text('搜索'));
    await tester.enterText(find.byType(TextField), '小明');
    await tester.pumpAndSettle();
    expect(find.text('晨光'), findsOneWidget);
    expect(find.text('归途'), findsNothing);
    expect(gateway.requests, isEmpty);
    await tap(tester, find.text('音乐库'));
    await tap(tester, find.byTooltip('喜欢').first);
    await tap(tester, find.text('我喜欢'));
    expect(find.byType(SongRow), findsOneWidget);
    await tap(tester, find.byTooltip('歌曲选项'));
    await tap(tester, find.text('从音乐库移除'));
    await tap(tester, find.text('移除'));
    expect(library.tracks.length, 1);
    expect(File('${dir.path}/新月 - 归途.wav').existsSync(), isTrue);
  });

  testWidgets('首页常听按播放次数出现，离线快捷播放跳过失效文件', (tester) async {
    await launch(tester, seed: true);
    final song = library.tracks.first;
    expect(find.text('最近常听'), findsNothing);
    expect(find.text('重温旧爱'), findsNothing);
    library.markPlayed(song);
    library.markPlayed(song);
    await tester.pumpAndSettle();
    expect(player.current, isNull);
    await tap(tester, find.text('最近常听'));
    expect(player.tracks.single.key, song.key);
    File(song.path!).deleteSync();
    await tap(tester, find.text('离线可听'));
    expect(player.tracks.single.key, library.tracks.last.key);
    library.clearRecentTracks();
    await tester.pumpAndSettle();
    expect(find.text('最近常听'), findsNothing);
  });

  testWidgets('本机首页小屏双倍字号快捷播放歌单，空歌单和删除的歌单不占位', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await launch(tester, size: const Size(320, 568), seed: true);
    final id = library.createPlaylist('晚间散步');
    library.addToPlaylist(id, library.tracks.last);
    library.markList(id);
    library.markList(library.createPlaylist('空白'));
    await tester.pumpAndSettle();
    expect(find.text('空白'), findsNothing);
    expect(player.current, isNull);
    await tap(tester, find.text('晚间散步'));
    expect(player.tracks.single.key, library.tracks.last.key);
    library.deletePlaylist(id);
    await tester.pumpAndSettle();
    expect(find.text('最近歌单'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('重开后首页仅在点击时续播，小屏大字体显示离线队列和进度', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const song = Track(
      id: '42',
      title: '漫长的通勤旅途和早晨第一缕温暖阳光',
      artist: '小明',
      source: MusicSource.netease,
      duration: Duration(minutes: 3),
    );
    final copy = File(library.cachePath(song))..writeAsBytesSync([1]);
    library.cacheTrack(song, copy.path);
    const position = Duration(seconds: 65);
    library.savePlayback([song], 0, position, RepeatMode.one);
    library.dispose();
    library = Library.open(dir);
    final prefs = AppPreferences();
    addTearDown(prefs.dispose);
    await launch(
      tester,
      size: const Size(320, 568),
      seed: true,
      preferences: prefs,
    );
    expect(player.current, isNull);
    expect(find.byType(MiniPlayer), findsNothing);
    expect(find.text('听到 1:05 · 离线队列 1 首'), findsOneWidget);
    final bar = find.descendant(
      of: find.byType(ListeningFeature),
      matching: find.byType(LinearProgressIndicator),
    );
    expect(tester.widget<LinearProgressIndicator>(bar).value, 65 / 180);
    for (final entry in {
      AppLanguage.zhHant: '繼續播放',
      AppLanguage.en: 'Resume',
      AppLanguage.ja: '再生を再開',
      AppLanguage.zhHans: '继续播放',
    }.entries) {
      prefs.setLanguage(entry.key);
      await tester.pumpAndSettle();
      expect(player.current, isNull);
      expect(find.text(entry.value).hitTestable(), findsOneWidget);
    }
    await tester.tap(find.text('继续播放'));
    await tester.pumpAndSettle();
    expect(player.tracks.single.path, copy.path);
    expect(player.position, position);
    expect(player.repeat, RepeatMode.one);
    expect(player.playing, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提交后才请求，切换来源不显示过期结果；可重试和处理空结果', (tester) async {
    library.gateway = 'https://example.org';
    await launch(tester);
    await tap(tester, find.text('搜索在线音乐'));
    await tester.enterText(find.byType(TextField), '心');
    await tester.pump();
    expect(gateway.requests, isEmpty);
    await tester.tap(find.text('搜索网易云'));
    await tester.pump();
    expect(gateway.requests, hasLength(1));
    await tester.tap(find.text('QQ 音乐'));
    gateway.requests.first.complete([
      const Track(id: 'old', title: '过期', artist: 'A'),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('过期'), findsNothing);
    await tester.tap(find.text('搜索QQ 音乐'));
    await tester.pump();
    gateway.requests.last.completeError(const MusicError('网络不通'));
    await tester.pumpAndSettle();
    expect(find.text('网络不通'), findsOneWidget);
    await tester.tap(find.text('重新搜索'));
    await tester.pump();
    gateway.requests.last.complete([]);
    await tester.pumpAndSettle();
    expect(find.textContaining('没有找到歌曲'), findsOneWidget);
  });

  testWidgets('空曲库可创建、校验、重命名和删除歌单', (tester) async {
    await launch(tester, size: const Size(320, 568));
    await tap(tester, find.text('音乐库'));
    await tap(tester, find.text('歌单'));
    await tap(tester, find.text('新建歌单'));
    await tap(tester, find.text('创建'));
    expect(find.text('请输入歌单名称'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), ' 通勤 ');
    await tap(tester, find.text('创建'));
    expect(library.playlists.single.name, '通勤');
    await tap(tester, find.byTooltip('歌单选项'));
    await tap(tester, find.text('重命名'));
    await tester.enterText(find.byType(TextFormField), '清晨');
    await tap(tester, find.text('保存'));
    expect(find.text('清晨'), findsOneWidget);
    await tap(tester, find.byTooltip('歌单选项'));
    await tap(tester, find.text('删除歌单'));
    await tap(tester, find.text('删除'));
    expect(library.playlists, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本机歌单排序：窄屏选中、重开记忆、播放顺序、移除与双倍字号', (tester) async {
    final id = library.createPlaylist('通勤');
    for (final name in ['A', 'B', 'C']) {
      library.addToPlaylist(
        id,
        Track(id: name, title: name, artist: '歌手', source: MusicSource.netease),
      );
    }
    await launch(tester, size: const Size(320, 568));
    await tap(tester, find.text('音乐库'));
    await tap(tester, find.text('歌单'));
    await tap(tester, find.text('通勤'));
    await tap(tester, find.byTooltip('歌单排序'));
    await tap(tester, find.text('按添加时间倒序'));
    await tap(tester, find.text('播放全部 · 3 首'));
    expect(player.tracks.map((t) => t.id), ['C', 'B', 'A']);
    expect(library.playlistTracks(id).map((t) => t.id), ['A', 'B', 'C']);
    await tap(tester, find.byType(BackButton));
    await tap(tester, find.text('通勤'));
    expect(tester.widget<SongRow>(find.byType(SongRow).first).song.id, 'C');
    await tap(tester, find.byTooltip('歌曲选项').first);
    await tap(tester, find.text('从歌单移除'));
    expect(library.playlistTracks(id).map((t) => t.id), ['A', 'B']);
    await tap(tester, find.byTooltip('歌单排序'));
    final checked = find.ancestor(
      of: find.text('按添加时间倒序'),
      matching: find.byType(ListTile),
    );
    expect(tester.widget<ListTile>(checked).selected, isTrue);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('按艺术家倒序'),
      140,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('按艺术家倒序').hitTestable(), findsOneWidget);
    await tap(tester, find.text('按艺术家倒序'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('在线歌曲无需下载即可从歌单播放，移除立即更新', (tester) async {
    const song = Track(
      id: 'online',
      title: '在线歌曲',
      artist: 'A',
      source: MusicSource.netease,
    );
    final id = library.createPlaylist('通勤');
    library.addToPlaylist(id, song);
    await launch(tester, size: const Size(320, 568));
    await tap(tester, find.text('音乐库'));
    await tap(tester, find.text('歌单'));
    await tap(tester, find.text('通勤'));
    await tap(tester, find.text('播放全部 · 1 首'));
    expect(player.current?.key, song.key);
    await tap(tester, find.byTooltip('歌曲选项'));
    await tap(tester, find.text('从歌单移除'));
    expect(find.byType(SongRow), findsNothing);
    expect(library.playlists.single.count, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('快速切歌忽略过期歌词响应，点击时间歌词可定位', (tester) async {
    library.gateway = 'https://gateway.example/api';
    gateway.captureLyrics = true;
    const first = Track(
      id: 'a',
      title: '第一首',
      artist: 'A',
      source: MusicSource.netease,
    );
    const second = Track(
      id: 'b',
      title: '第二首',
      artist: 'B',
      source: MusicSource.netease,
    );
    await player.start([first, second], 0);
    await launch(tester);
    await tap(
      tester,
      find.descendant(of: find.byType(MiniPlayer), matching: find.text('第一首')),
    );
    expect(gateway.lyricRequests.keys, contains(first.key));
    await tap(tester, find.byTooltip('下一首'));
    gateway.lyricRequests[first.key]!.complete('[00:00]过期歌词');
    gateway.lyricRequests[second.key]!.complete('[00:00]新的歌词\n[00:05]后半句');
    await tester.pumpAndSettle();
    expect(find.text('过期歌词'), findsNothing);
    expect(library.lyric(first.key), isNull);
    expect(library.lyric(second.key), contains('新的歌词'));
    await tap(tester, find.text('后半句'));
    expect(player.position, const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('深色大字模式下小屏歌曲操作和播放器正常布局', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await launch(tester, size: const Size(320, 568), seed: true);
    await tap(tester, find.text('音乐库'));
    await tap(tester, find.byTooltip('歌曲选项').first);
    expect(find.text('加入歌单'), findsOneWidget);
    await tester.tapAt(const Offset(8, 80));
    await tester.pumpAndSettle();
    await tap(tester, find.text('播放全部 · 2 首'));
    await tap(
      tester,
      find.descendant(of: find.byType(MiniPlayer), matching: find.text('归途')),
    );
    expect(find.byType(Slider), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(320, 568), const Size(1152, 720)]) {
    testWidgets('底栏和完整播放器共用模式按钮，随机时首尾都可切歌 $size', (tester) async {
      if (size.width == 320) {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      }
      const songs = [
        Track(id: 'a', title: '漫长的夏日午后', artist: '第一位歌手'),
        Track(id: 'b', title: '夜曲', artist: '第二位歌手'),
      ];
      await player.start(songs, 0);
      await launch(tester, size: size);
      final mini = find.byType(MiniPlayer);
      final title = find.descendant(
        of: mini,
        matching: find.text(songs.first.title),
      );
      expect(tester.getSize(title).width, greaterThanOrEqualTo(96));
      final button = find.descendant(
        of: mini,
        matching: find.widgetWithIcon(IconButton, Icons.trending_flat_rounded),
      );
      expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(48));
      final target = tester.getCenter(button);
      await tap(tester, button);
      expect(player.repeat, RepeatMode.all);
      expect(tester.getCenter(find.byIcon(Icons.repeat_rounded)), target);
      await tap(tester, find.byTooltip('列表循环'));
      expect(player.repeat, RepeatMode.one);
      expect(tester.getCenter(find.byIcon(Icons.repeat_one_rounded)), target);
      await tap(tester, find.byTooltip('单曲循环'));
      expect(player.repeat, RepeatMode.shuffle);
      expect(tester.getCenter(find.byIcon(Icons.shuffle_rounded)), target);
      expect(player.index, 0);
      expect(player.playing, isTrue);
      expect(player.positions.hasListener, isFalse);

      await tap(tester, title);
      expect(find.byTooltip('随机播放'), findsOneWidget);
      IconButton skip(IconData icon) =>
          tester.widget<IconButton>(find.widgetWithIcon(IconButton, icon));
      expect(skip(Icons.skip_previous_rounded).onPressed, isNotNull);
      await player.skipToQueueItem(1);
      await tester.pumpAndSettle();
      expect(skip(Icons.skip_next_rounded).onPressed, isNotNull);
      await tap(tester, find.byTooltip('随机播放'));
      expect(player.repeat, RepeatMode.off);
      expect(skip(Icons.skip_next_rounded).onPressed, isNull);
      await tap(tester, find.byTooltip('收起播放器'));
      expect(button.hitTestable(), findsOneWidget);
      expect(player.index, 1);
      expect(player.playing, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('播放、拖动、切歌、队列与进度订阅 $size', (tester) async {
      await launch(tester, size: size, seed: true);
      expect(
        find.byType(size.width >= 760 ? MusicSidebar : NavigationBar),
        findsOneWidget,
      );
      await tap(tester, find.text('音乐库'));
      await tap(tester, find.text('播放全部 · 2 首'));
      expect(player.playing, isTrue);
      expect(player.positions.hasListener, size.width >= 760);
      await tap(
        tester,
        find.descendant(of: find.byType(MiniPlayer), matching: find.text('归途')),
      );
      expect(find.byType(Slider), findsOneWidget);
      expect(player.positions.hasListener, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      // The OS can suspend frames before the next pump.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(player.positions.hasListener, isFalse);
      expect(player.playing, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(player.positions.hasListener, isTrue);
      await tap(tester, find.byTooltip('暂停'));
      expect(player.playing, isFalse);
      await tap(tester, find.byType(Slider));
      expect(player.position.inMilliseconds, closeTo(500, 10));
      await tap(tester, find.byTooltip('顺序播放'));
      expect(player.repeat, RepeatMode.all);
      await tap(tester, find.byTooltip('下一首'));
      expect(player.index, 1);
      await tap(tester, find.byTooltip('播放队列'));
      expect(player.positions.hasListener, isFalse);
      await tap(tester, find.text('归途'));
      expect(player.index, 0);
      expect(player.positions.hasListener, isTrue);
      await tap(tester, find.byTooltip('收起播放器'));
      expect(player.positions.hasListener, size.width >= 760);
      await tap(tester, find.byTooltip('播放队列'));
      await tap(tester, find.byTooltip('停止并清空'));
      expect(player.tracks, hasLength(2));
      await tap(tester, find.text('停止并清空'));
      expect(find.byType(MiniPlayer), findsNothing);
    });
  }
}
