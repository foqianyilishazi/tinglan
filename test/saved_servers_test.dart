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
import 'package:openm/ui/connection_form.dart';
import 'package:openm/ui/service_home.dart';
import 'package:sqlite3/sqlite3.dart';

class _Player extends Fake implements Player {}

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
  late ClientConnections services;
  final requests = <Uri>[];
  final store = <String, String>{};
  final calls = <String>[];
  const kind = ServiceKind.navidrome;
  final a = ServiceProfile(kind, 'https://host.example/a');
  final b = ServiceProfile(kind, 'https://host.example/b');
  var locked = false;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('openm-servers-');
    db = Library.open(dir);
    locked = false;
    store.clear();
    calls.clear();
    requests.clear();
    services = ClientConnections(
      db,
      logins: _Logins(),
      client: () => MockClient((request) async {
        requests.add(request.url);
        return http.Response('{"subsonic-response":{"status":"ok"}}', 200);
      }),
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      final key = args['key'] as String;
      calls.add(call.method);
      if (locked) throw PlatformException(code: 'LOCKED');
      switch (call.method) {
        case 'write':
          store[key] = args['value'] as String;
        case 'read':
          return store[key];
        case 'delete':
          store.remove(key);
        default:
          fail('unexpected method');
      }
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    services.leave();
    db.dispose();
    dir.deleteSync(recursive: true);
  });

  test('旧版单条记录无损迁移，重命名不重排；同协议多地址重开后独立忘记', () {
    final sqlite = sqlite3.open('${dir.path}/library.sqlite');
    sqlite.execute("INSERT INTO settings VALUES('service.navidrome', ?)", [
      jsonEncode({
        'address': a.address,
        'source': 'subsonic',
        'compatible': false,
      }),
    ]);
    sqlite.dispose();
    expect(db.profileFor(kind)?.key, a.key);
    db.rememberService(b);
    db.renameProfile(a, '家中');
    expect(db.profileFor(kind)?.key, b.key);
    db.rememberService(a);
    db.dispose();
    db = Library.open(dir);
    expect(db.profilesFor(kind).map((p) => p.key), [a.key, b.key]);
    expect(db.profileFor(kind)?.name, '家中');
    db.forgetProfile(a);
    expect(db.profileFor(kind)?.key, b.key);
    expect(db.lastService, kind);
    db.forgetProfile(b);
    expect(db.lastService, isNull);
    expect(db.savedProfiles, isEmpty);
  });

  test('同一地址隔离协议、子路径、接口与端口，改默认音源不新增服务器', () {
    final meting = ServiceProfile(ServiceKind.meting, 'https://host.example');
    final compatible = ServiceProfile(
      ServiceKind.meting,
      meting.address,
      compatible: true,
    );
    final other = ServiceProfile(
      ServiceKind.meting,
      meting.address,
      source: MusicSource.tencent,
    );
    expect(meting.key, other.key);
    expect({
      meting.key,
      compatible.key,
      a.key,
      b.key,
      ServiceProfile(ServiceKind.subsonic, a.address).key,
      ServiceProfile(kind, 'https://host.example:8080/a').key,
    }, hasLength(6));
    db.rememberService(meting);
    db.rememberService(compatible);
    db.rememberService(other);
    expect(db.savedProfiles, hasLength(2));
    expect(db.profileFor(ServiceKind.meting)?.source, MusicSource.tencent);
  });

  test('密文调包、存储不可用时不能读出或丢失已存记录；忘记时删除对应登录', () async {
    final first = a.copyWith(rememberLogin: true);
    final second = b.copyWith(rememberLogin: true);
    await services.logins.write(first, (username: 'user', secret: 'fake'));
    store[b.key] = store[a.key]!;
    await expectLater(services.logins.read(second), throwsA(isA<MusicError>()));
    db.rememberService(first);
    locked = true;
    await expectLater(services.forget(first), throwsA(isA<MusicError>()));
    expect(db.profileFor(kind)?.rememberLogin, isTrue);
    locked = false;
    await services.forget(first);
    expect(store.keys, [b.key]);
    expect(db.savedProfiles, isEmpty);
  });

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> launchForm(WidgetTester tester, {bool nas = false}) async {
    await tester.pumpWidget(
      OpenM(
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () async {
                final result = await Navigator.push<MusicConnection>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ConnectionForm(
                      kind: nas ? ServiceKind.audioStation : kind,
                      services: services,
                    ),
                  ),
                );
                if (result != null) services.enter(result);
              },
              child: const Text('添加'),
            ),
          ),
        ),
      ),
    );
    await tap(tester, find.text('添加'));
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, a.address);
    await tester.enterText(fields.at(1), 'test-user');
    await tester.enterText(fields.at(2), 'test-secret');
    if (nas) await tester.enterText(fields.last, '123456');
    expect(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
      isFalse,
    );
    await tap(tester, find.text('记住登录'));
  }

  testWidgets('DSM 动态验证码只发送给登录接口，不进入系统密钥库', (tester) async {
    services = ClientConnections(
      db,
      logins: _Logins(),
      client: () => MockClient((request) async {
        final query = request.url.queryParameters;
        final data = switch (query['api']) {
          'SYNO.API.Info' => {
            for (final entry in const {
              'SYNO.API.Auth': 6,
              'SYNO.AudioStation.Song': 2,
              'SYNO.AudioStation.Search': 1,
              'SYNO.AudioStation.Stream': 2,
            }.entries)
              entry.key: {'path': 'entry.cgi', 'maxVersion': entry.value},
          },
          'SYNO.API.Auth' => {'sid': 'fixture'},
          'SYNO.AudioStation.Song' => {'songs': []},
          _ => fail('unexpected API'),
        };
        expect(request.url.toString(), isNot(contains('123456')));
        if (query['api'] == 'SYNO.API.Auth') {
          expect(request.bodyFields['otp_code'], '123456');
        } else {
          expect(request.body, isNot(contains('123456')));
        }
        return http.Response(jsonEncode({'success': true, 'data': data}), 200);
      }),
    );
    await launchForm(tester, nas: true);
    await tap(tester, find.text('连接'));
    expect(calls, ['write']);
    expect(db.startupTarget?.access, StartupAccess.otp);
    expect(jsonDecode(store.values.single), {
      'key': db.profileFor(ServiceKind.audioStation)?.key,
      'username': 'test-user',
      'secret': 'test-secret',
    });
  });

  testWidgets('试连不保存；进入后仅以系统接口写入，不保存到 SQLite', (tester) async {
    await launchForm(tester);
    await tap(tester, find.text('测试连接'));
    expect(store, isEmpty);
    expect(db.savedProfiles, isEmpty);
    await tap(tester, find.text('进入'));
    expect(calls, ['write']);
    expect(requests, hasLength(1));
    expect(db.profileFor(kind)?.rememberLogin, isTrue);
    expect(await services.logins.read(db.profileFor(kind)!), (
      username: 'test-user',
      secret: 'test-secret',
    ));
    final sqlite = sqlite3.open('${dir.path}/library.sqlite');
    final payload = sqlite.select('SELECT value FROM settings').toString();
    sqlite.dispose();
    expect(payload, isNot(contains('test-user')));
    expect(payload, isNot(contains('test-secret')));
    services.leave();
    await tap(tester, find.text('添加'));
    await tap(tester, find.text('填入已存登录'));
    await tap(tester, find.text('记住登录'));
    await tap(tester, find.text('连接'));
    expect(calls.last, 'delete');
    expect(store, isEmpty);
    expect(db.profileFor(kind)?.rememberLogin, isFalse);
  });

  testWidgets('密钥库不可用时可取消勾选复用试连，不降级保存', (tester) async {
    locked = true;
    await launchForm(tester);
    await tap(tester, find.text('连接'));
    expect(find.textContaining('无法安全保存'), findsOneWidget);
    expect(db.savedProfiles, isEmpty);
    await tap(tester, find.text('记住登录'));
    await tap(tester, find.text('进入'));
    expect(services.current?.profile.key, a.key);
    expect(db.profileFor(kind)?.rememberLogin, isFalse);
    expect(calls, ['write']);
    expect(requests, hasLength(1));
  });

  testWidgets('选服不联网，显式选服务器才读取，改账号或地址清空凭据', (tester) async {
    final profile = a.copyWith(name: '家庭音乐', rememberLogin: true);
    db.rememberService(b);
    db.rememberService(profile);
    await services.logins.write(profile, (username: 'user', secret: 'fake'));
    calls.clear();
    await tester.pumpWidget(
      OpenM(
        home: ServiceHome(
          services: services,
          player: _Player(),
          onLeave: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    String value(int index) =>
        tester.widget<TextField>(fields.at(index)).controller!.text;
    await tap(tester, find.text('Navidrome'));
    expect(value(0), a.address);
    expect(value(2), isEmpty);
    await tap(tester, find.byType(BackButton));
    await tap(tester, find.text('已存服务器'));
    expect(calls, isEmpty);
    await tap(tester, find.text('家庭音乐'));
    expect(calls, ['read']);
    expect(value(1), 'user');
    expect(value(2), 'fake');
    await tester.enterText(fields.at(1), 'other');
    await tester.pumpAndSettle();
    expect(value(2), isEmpty);
    await tap(tester, find.text('填入已存登录'));
    await tester.enterText(fields.first, b.address);
    await tester.pumpAndSettle();
    expect(value(1), isEmpty);
    expect(value(2), isEmpty);
    expect(find.text('填入已存登录'), findsNothing);
    expect(requests, isEmpty);
    expect(store.keys, [a.key]);
  });
}
