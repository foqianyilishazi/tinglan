import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/service.dart';
import 'package:openm/main.dart';
import 'package:openm/ui/drift_launch.dart';
import 'package:openm/ui/service_picker.dart';
import 'package:openm/ui/style.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('iOS 启动首帧跟随系统底色并仅显示一个品牌图标 $brightness', (tester) async {
      final ready = Completer<Widget>();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: MediaQuery(
            data: MediaQueryData(platformBrightness: brightness),
            child: DriftLaunch(initialize: () => ready.future),
          ),
        ),
      );
      expect(find.byType(BrandMark), findsOneWidget);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
        brightness == Brightness.dark
            ? const Color(0xff1f2027)
            : const Color(0xfff8f5f2),
      );
      ready.complete(const SizedBox());
      await tester.pumpAndSettle();
    });
  }

  testWidgets('漂流只在冷启动播放；服务由用户选择，换视图与调整窗口不重新初始化', (tester) async {
    var opens = 0;
    final selections = <ServiceKind>[];
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 667);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      OpenM(
        home: DriftLaunch(
          initialize: () async {
            opens++;
            return ServicePicker(
              onPick: selections.add,
              saved: ServiceKind.navidrome,
            );
          },
        ),
      ),
    );
    final mark = find.byType(BrandMark);
    final center = tester.getCenter(mark);
    expect(find.byType(ServicePicker), findsNothing);
    await tester.pump(const Duration(milliseconds: 720));
    expect(tester.getCenter(mark).dy, lessThan(center.dy));
    expect(find.text('听澜'), findsOneWidget);
    expect(find.byType(ServicePicker), findsNothing);
    await tester.pump(const Duration(milliseconds: 650));
    // The first frame of the transition must not clear the launch surface.
    expect(find.text('TINGLAN'), findsOneWidget);
    expect(find.byType(ServicePicker), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('TINGLAN'), findsNothing);
    expect(find.text('上次使用'), findsOneWidget);
    expect(selections, isEmpty);
    await tester.tap(find.byTooltip('切换为列表视图'));
    await tester.pumpAndSettle();
    expect(find.text('个人音乐库'), findsNothing);
    expect(find.text('开源媒体中心'), findsOneWidget);
    await tester.tap(find.text('Navidrome'));
    await tester.pumpAndSettle();
    expect(selections, [ServiceKind.navidrome]);
    tester.view.physicalSize = const Size(1024, 664);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('切换为唱片视图'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('切换为列表视图'), findsOneWidget);
    expect(find.text('TINGLAN'), findsNothing);
    expect(opens, 1);
  });

  testWidgets('轻触可以提前进入，但不会越过初始化', (tester) async {
    final ready = Completer<Widget>();
    await tester.pumpWidget(
      OpenM(home: DriftLaunch(initialize: () => ready.future)),
    );
    await tester.tap(find.byType(BrandMark));
    await tester.pump();
    expect(find.text('正在准备音乐库…'), findsOneWidget);
    ready.complete(const Text('ready'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.text('ready'), findsOneWidget);
    expect(find.byType(BrandMark), findsNothing);
  });

  testWidgets('减少动态效果时没有品牌页等待，且切换该设置不重置已打开的页面', (tester) async {
    Widget app(bool reduced) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: DriftLaunch(
          initialize: () async => ServicePicker(onPick: (_) {}),
        ),
      ),
    );
    await tester.pumpWidget(app(true));
    await tester.pump();
    await tester.pump();
    expect(find.byType(ServicePicker), findsOneWidget);
    expect(find.text('TINGLAN'), findsNothing);
    await tester.tap(find.byTooltip('切换为列表视图'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(app(false));
    await tester.pumpAndSettle();
    expect(find.byTooltip('切换为唱片视图'), findsOneWidget);
  });

  testWidgets('初始化失败显示安全提示，迟到结果不会在卸载后更新页面', (tester) async {
    await tester.pumpWidget(
      OpenM(
        home: DriftLaunch(
          initialize: () => throw StateError('private diagnostic'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('启动失败'), findsOneWidget);
    expect(find.textContaining('private diagnostic'), findsNothing);
    final pending = Completer<Widget>();
    await tester.pumpWidget(
      OpenM(
        home: DriftLaunch(key: UniqueKey(), initialize: () => pending.future),
      ),
    );
    await tester.pumpWidget(const SizedBox());
    pending.complete(const Text('late'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
