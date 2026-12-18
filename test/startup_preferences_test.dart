import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:openm/core/connections.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/service.dart';
import 'package:openm/core/track.dart';
import 'package:sqlite3/sqlite3.dart';

class _PendingClient extends http.BaseClient {
  final response = Completer<http.StreamedResponse>();
  final started = Completer<void>();
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    started.complete();
    return response.future;
  }

  @override
  void close() {
    closed = true;
  }
}

void main() {
  late Directory dir;
  late Library db;
  late Database sql;
  final first = ServiceProfile(
    ServiceKind.navidrome,
    'https://music.example/first',
    rememberLogin: true,
  );
  final second = ServiceProfile(
    ServiceKind.navidrome,
    'https://music.example/second',
    rememberLogin: true,
  );

  void reopen() {
    db.dispose();
    db = Library.open(dir);
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('openm-startup-');
    db = Library.open(dir);
    sql = sqlite3.open('${dir.path}/library.sqlite');
  });

  tearDown(() {
    sql.dispose();
    db.dispose();
    dir.deleteSync(recursive: true);
  });

  test('首次启动和旧在线档案不自动连接；旧版本机标记可以恢复，手动退出后不再恢复', () {
    expect(db.resumeLastService, isTrue);
    expect(db.startupTarget, isNull);
    db.rememberService(first);
    sql.execute("DELETE FROM settings WHERE name='startupTarget'");
    expect(db.startupTarget, isNull);
    sql.execute("UPDATE settings SET value='local' WHERE name='lastService'");
    reopen();
    expect(db.startupTarget, (
      profile: ServiceProfile.local,
      access: StartupAccess.direct,
    ));
    db.clearStartupTarget();
    reopen();
    expect(db.startupTarget, isNull);
    expect(db.lastService, ServiceKind.local);
    db.rememberService(ServiceProfile.local);
    expect(db.startupTarget?.profile, ServiceProfile.local);
    db.rememberService(first);
    expect(db.startupTarget, isNull);
  });

  test('精确恢复同协议的最后服务并跟随改名，关闭偏好后仍可手动进入', () {
    db.rememberService(second, startup: StartupAccess.saved);
    db.rememberService(first, startup: StartupAccess.saved);
    db.renameProfile(first, '家中');
    var changes = 0;
    db.addListener(() => changes++);
    db.resumeLastService = false;
    expect(changes, 1);
    reopen();
    expect(db.resumeLastService, isFalse);
    expect(db.startupTarget, isNull);
    expect(db.profileFor(first.kind)?.key, first.key);
    db.resumeLastService = true;
    reopen();
    final target = db.startupTarget!;
    expect(target.profile.name, '家中');
    expect(target.profile.key, first.key);
    expect(target.access, StartupAccess.saved);
    db.forgetProfile(second);
    expect(db.startupTarget?.profile.key, first.key);
    db.forgetService(first.kind);
    expect(db.startupTarget, isNull);
  });

  test('关闭状态下忘记当前配置也不转连其余同类服务器', () {
    db.rememberService(first, startup: StartupAccess.saved);
    db.rememberService(second, startup: StartupAccess.saved);
    db.resumeLastService = false;
    db.forgetProfile(second);
    db.resumeLastService = true;
    reopen();
    expect(db.profileFor(first.kind)?.key, first.key);
    expect(db.lastService, first.kind);
    expect(db.startupTarget, isNull);
  });

  test('仅允许显式匿名服务，登录与动态验证码模式不能越过配置限制', () {
    for (final kind in ServiceKind.values) {
      final profile = ServiceProfile(kind, 'https://music.example');
      db.rememberService(profile, startup: StartupAccess.direct);
      expect(
        db.startupTarget != null,
        const {
          ServiceKind.meting,
          ServiceKind.webdav,
          ServiceKind.local,
        }.contains(kind),
      );
      db.rememberService(profile, startup: StartupAccess.saved);
      expect(db.startupTarget, isNull);
      db.rememberService(profile, startup: StartupAccess.otp);
      expect(db.startupTarget, isNull);
      db.rememberService(
        profile.copyWith(rememberLogin: true),
        startup: StartupAccess.otp,
      );
      expect(db.startupTarget != null, kind == ServiceKind.audioStation);
    }
    db.rememberService(first, startup: StartupAccess.prompt);
    expect(db.startupTarget?.access, StartupAccess.prompt);
    final meting = ServiceProfile(
      ServiceKind.meting,
      'https://music.example',
      source: MusicSource.tencent,
    );
    db.rememberService(meting, startup: StartupAccess.direct);
    reopen();
    expect(db.startupTarget?.profile.source, MusicSource.tencent);
  });

  test('鉴权模式、档案引用损坏或协议不匹配时拒绝自动选择', () {
    db.rememberService(first, startup: StartupAccess.saved);
    final record =
        sql
                .select("SELECT value FROM settings WHERE name='startupTarget'")
                .single['value']
            as String;
    expect(record, isNot(contains(first.address)));
    for (final invalid in [
      'invalid',
      record.replaceAll(first.key, second.key),
      record.replaceAll(first.kind.name, ServiceKind.subsonic.name),
      record.replaceAll('saved', 'unknown'),
    ]) {
      sql.execute("UPDATE settings SET value=? WHERE name='startupTarget'", [
        invalid,
      ]);
      expect(db.startupTarget, isNull);
    }
    db.rememberService(ServiceProfile.local);
    sql.execute("UPDATE settings SET value=x'ff' WHERE name='startupTarget'");
    expect(db.startupTarget, isNull);
    sql.execute("UPDATE settings SET value=NULL WHERE name='startupTarget'");
    expect(db.startupTarget, isNull);
  });

  for (final compatible in [false, true]) {
    test('取消 Meting ${compatible ? "JSON" : "直连"} 立即关闭试搜请求', () async {
      final httpClient = _PendingClient();
      final services = ClientConnections(db, client: () => httpClient);
      final profile = ServiceProfile(
        ServiceKind.meting,
        'https://fixture.example',
        compatible: compatible,
      );
      late void Function() cancel;
      final probe = services.probe(profile, onStart: (close) => cancel = close);
      await httpClient.started.future;
      cancel();
      expect(httpClient.closed, isTrue);
      httpClient.response.complete(
        http.StreamedResponse(const Stream.empty(), 500),
      );
      await expectLater(probe, throwsA(isA<MusicError>()));
      expect(db.startupTarget, isNull);
    });
  }

  test('保存启动目标失败时不能留下半写入的服务列表', () {
    db.rememberService(first, startup: StartupAccess.saved);
    sql.execute('''CREATE TRIGGER failTarget BEFORE INSERT ON settings
      WHEN NEW.name='startupTarget' BEGIN SELECT RAISE(ABORT, 'full'); END''');
    expect(
      () => db.rememberService(second, startup: StartupAccess.saved),
      throwsA(isA<SqliteException>()),
    );
    reopen();
    expect(db.savedProfiles.single.key, first.key);
    expect(db.startupTarget?.profile.key, first.key);
  });
}
