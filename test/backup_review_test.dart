import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/ui/backup_tile.dart';

void main() {
  for (final missing in [0, 2]) {
    testWidgets('backup review on narrow screen: missing $missing', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(1.6)),
              child: BackupReviewDialog((
                songs: 23,
                favorites: 4,
                playlists: 2,
                audioBytes: 1048576,
                missingSongs: missing,
                canRestore: missing == 0,
                manifestDigest: 'digest',
              )),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.textContaining('23 首本地歌曲'), findsOneWidget);
      if (missing == 0) {
        expect(find.text('确认恢复'), findsOneWidget);
        expect(find.text('取消'), findsOneWidget);
      } else {
        expect(find.textContaining('暂勿卸载'), findsOneWidget);
        expect(find.text('确认恢复'), findsNothing);
      }
    });
  }
}
