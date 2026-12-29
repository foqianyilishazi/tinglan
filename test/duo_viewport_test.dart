import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/ui/duo_viewport.dart';

const _outer = Size(466, 678);
const _book = Size(951, 669);
const _desk = Size(669, 951);

void main() {
  late StreamController<Object?> events;
  setUp(() => events = StreamController<Object?>.broadcast());
  tearDown(() => events.close());

  Future<void> start(WidgetTester t, Size size) async {
    t.view.devicePixelRatio = 3;
    t.view.physicalSize = size * 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        builder: (_, child) => DuoViewport(
          regions: events.stream,
          companion: const Text('cover'),
          child: child!,
        ),
        home: const Scaffold(body: SafeArea(child: TextField())),
      ),
    );
  }

  Future<void> pose(
    WidgetTester t,
    Size size,
    List<num> fold, {
    List<List<num>> cameras = const [],
  }) async {
    events.add({
      'width': size.width,
      'height': size.height,
      'division': fold,
      'occlusions': cameras,
    });
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  testWidgets('outer camera, rotation and stale geometry preserve input', (
    t,
  ) async {
    await start(t, _outer);
    final field = find.byType(TextField);
    await t.enterText(field, '海边');
    await pose(
      t,
      _outer,
      [],
      cameras: [
        [420, 0, 466, 68],
      ],
    );
    expect(t.getRect(field).right, 420);
    t.view.physicalSize = _book * 3;
    await pose(t, _outer, [211, 0, 245, 678]);
    expect(t.getSize(find.byType(Navigator)), _book);
    await pose(t, _book, [433, 0, 475, 669]);
    expect(t.getRect(field).left, 475);
    expect(t.getRect(find.text('cover')).right, lessThanOrEqualTo(433));
    await pose(t, _book, []);
    expect(find.text('cover'), findsNothing);
    expect(find.text('海边'), findsOneWidget);
    expect(t.getSize(find.byType(Navigator)), _book);
  });

  testWidgets(
    'camera inside the existing safe area does not inset a second edge',
    (t) async {
      await start(t, _outer);
      const safe = FakeViewPadding(right: 150, bottom: 63);
      t.view.viewPadding = safe;
      t.view.padding = safe;
      await pose(
        t,
        _outer,
        [],
        cameras: [
          [420, -2, 472, 30],
        ],
      );
      final field = t.getRect(find.byType(TextField));
      expect(field.top, 0);
      expect(field.right, 416);
    },
  );

  testWidgets(
    'desk pose moves text input above keyboard without losing focus',
    (t) async {
      await start(t, _desk);
      const fold = [0, 462, 669, 495];
      await pose(t, _desk, fold);
      final field = find.byType(TextField);
      expect(t.getRect(field).top, 495);
      await t.enterText(field, '折叠前');
      final state = t.state<EditableTextState>(find.byType(EditableText));
      t.view.viewInsets = const FakeViewPadding(bottom: 930);
      await t.pumpAndSettle();
      expect(t.getRect(find.byType(Navigator)).bottom, 462);
      expect(state.widget.focusNode.hasFocus, isTrue);
      expect(state.widget.controller.text, '折叠前');
      t.view.resetViewInsets();
      await t.pumpAndSettle();
      expect(t.getRect(field).top, 495);
      expect(t.state(find.byType(EditableText)), same(state));
    },
  );

  testWidgets('dialog follows safe pane, disconnect restores single window', (
    t,
  ) async {
    await start(t, _book);
    final nav = t.state<NavigatorState>(find.byType(Navigator));
    final dialog = showDialog<void>(
      context: nav.overlay!.context,
      builder: (_) => const AlertDialog(title: Text('确认')),
    );
    await t.pumpAndSettle();
    await pose(t, _book, [445, 0, 480, 669]);
    expect(t.getRect(find.text('确认')).left, greaterThan(480));
    events.add({});
    await t.pumpAndSettle();
    expect(t.getSize(find.byType(Navigator)), _book);
    expect(t.state(find.byType(Navigator)), same(nav));
    nav.pop();
    await t.pumpAndSettle();
    await dialog;
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('narrow trailing fragment cannot steal primary content', (
    t,
  ) async {
    await start(t, _book);
    await pose(t, _book, [887, 0, 907, 669]);
    expect(t.getSize(find.byType(Navigator)), const Size(887, 669));
    expect(find.text('cover'), findsNothing);
    await pose(t, _book, [0, 0, double.infinity, 1]);
    expect(t.getSize(find.byType(Navigator)), _book);
  });
}
