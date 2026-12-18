import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/service.dart';
import 'package:openm/ui/settings.dart';
import 'package:openm/ui/style.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory home;
  late Library library;
  const title = '启动时打开上次服务';
  final server = ServiceProfile(ServiceKind.navidrome, 'https://music.example');

  setUp(() {
    home = Directory.systemTemp.createTempSync('tinglan-settings-');
    library = Library.open(home);
  });

  tearDown(() {
    library.dispose();
    home.deleteSync(recursive: true);
  });

  Future<void> show(WidgetTester tester, ServiceProfile? service) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: ListenableBuilder(
              listenable: library,
              builder: (_, _) => SettingsPage(library, service: service),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> toggle(WidgetTester tester) async {
    final label = find.text(title);
    await tester.scrollUntilVisible(label, 160);
    await tester.pumpAndSettle();
    await tester.tap(label);
    await tester.pumpAndSettle();
  }

  testWidgets('小屏双倍字号下可切换启动偏好，重开后仍生效', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await show(tester, server);
    expect(library.resumeLastService, isTrue);
    await toggle(tester);
    expect(library.resumeLastService, isFalse);
    expect(find.textContaining('手动选择音乐来源'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    library.dispose();
    library = Library.open(home);
    await show(tester, ServiceProfile.local);
    expect(library.resumeLastService, isFalse);
    await toggle(tester);
    expect(library.resumeLastService, isTrue);
    expect(find.textContaining('不会自动播放'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('保存偏好失败时显示提示并保留原值', (tester) async {
    await show(tester, server);
    final other = sqlite3.open('${home.path}/library.sqlite');
    try {
      other.execute('BEGIN IMMEDIATE');
      await toggle(tester);
      expect(find.textContaining('启动偏好保存失败'), findsOneWidget);
      expect(library.resumeLastService, isTrue);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue,
      );
    } finally {
      other.dispose();
    }
  });

  testWidgets('旧网关页不显示启动开关，关于页显示当前版本', (tester) async {
    await show(tester, null);
    expect(find.text('授权网关'), findsOneWidget);
    expect(find.text(title), findsNothing);
    await tester.tap(find.text('关于 听澜'));
    await tester.pumpAndSettle();
    final version = File('pubspec.yaml')
        .readAsLinesSync()
        .singleWhere((line) => line.startsWith('version:'))
        .split(':')
        .last
        .split('+')
        .first
        .trim();
    expect(find.text(version), findsOneWidget);
  });
}
