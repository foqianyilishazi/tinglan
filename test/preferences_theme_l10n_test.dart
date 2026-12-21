import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/app_preferences.dart';
import 'package:openm/core/gateway.dart';
import 'package:openm/core/l10n.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/track.dart';
import 'package:openm/main.dart';
import 'package:openm/ui/appearance_settings.dart';
import 'package:openm/ui/player_backdrop.dart';
import 'package:openm/ui/settings.dart';
import 'package:openm/ui/style.dart';

double _contrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  return (math.max(l1, l2) + 0.05) / (math.min(l1, l2) + 0.05);
}

File _makeWave(Directory dir, {String name = '听澜 - 晨光'}) {
  final bytes = ByteData(16044);
  void word(int pos, String s) =>
      bytes.buffer.asUint8List().setAll(pos, s.codeUnits);
  void u32(int pos, int n) => bytes.setUint32(pos, n, Endian.little);
  word(0, 'RIFF');
  u32(4, 16036);
  word(8, 'WAVEfmt ');
  u32(16, 16);
  u32(20, 65537);
  u32(24, 8000);
  u32(28, 16000);
  u32(32, 16 * 65536 + 2);
  word(36, 'data');
  u32(40, 16000);
  return File('${dir.path}/$name.wav')
    ..writeAsBytesSync(bytes.buffer.asUint8List());
}

void main() {
  group('AppPreferences 与 SQLite 持久化', () {
    test('所有偏好写入 SQLite 并在重新打开后完整恢复', () async {
      final dir = await Directory.systemTemp.createTemp('openm_prefs_test_');
      addTearDown(() => dir.delete(recursive: true));

      final lib1 = Library.open(dir);
      final prefs1 = AppPreferences()..bind(lib1);

      prefs1.setLanguage(AppLanguage.ja);
      prefs1.setThemeMode(ThemeMode.dark);
      prefs1.setThemePreset(AppThemePreset.sunset);
      prefs1.setBackgroundColor(const Color(0xff101a14));
      prefs1.setDynamicPlayerBackdrop(false);
      prefs1.setLyricFontScale(1.26); // 步长 0.05 -> 1.25
      prefs1.setDefaultRepeatMode(RepeatMode.shuffle);
      prefs1.setPreferImmersiveLyrics(true);
      lib1.dispose();

      final lib2 = Library.open(dir);
      addTearDown(lib2.dispose);
      final prefs2 = AppPreferences()..bind(lib2);

      expect(prefs2.language, AppLanguage.ja);
      expect(prefs2.themeMode, ThemeMode.dark);
      expect(prefs2.themePreset, AppThemePreset.sunset);
      expect(prefs2.backgroundColor, const Color(0xff101a14));
      expect(prefs2.effectiveThemeMode, ThemeMode.dark);
      expect(prefs2.dynamicPlayerBackdrop, isFalse);
      expect(prefs2.lyricFontScale, closeTo(1.25, 0.001));
      expect(prefs2.defaultRepeatMode, RepeatMode.shuffle);
      expect(prefs2.preferImmersiveLyrics, isTrue);

      // 恢复默认外观只重置主题/背景/动态背景，保留语言与播放偏好
      prefs2.resetAppearance();
      expect(prefs2.themeMode, ThemeMode.system);
      expect(prefs2.themePreset, AppThemePreset.ocean);
      expect(prefs2.backgroundColor, isNull);
      expect(prefs2.dynamicPlayerBackdrop, isTrue);
      expect(prefs2.language, AppLanguage.ja);
      expect(prefs2.defaultRepeatMode, RepeatMode.shuffle);
    });

    test('自定义背景色自动推导明暗模式，切换冲突明暗模式时清除旧背景', () {
      final prefs = AppPreferences();

      prefs.setBackgroundColor(const Color(0xff000000));
      expect(prefs.effectiveThemeMode, ThemeMode.dark);

      // 切到浅色模式时清除深色自定义背景，避免明暗冲突
      prefs.setThemeMode(ThemeMode.light);
      expect(prefs.themeMode, ThemeMode.light);
      expect(prefs.backgroundColor, isNull);
      expect(prefs.effectiveThemeMode, ThemeMode.light);

      // 设置浅色自定义背景后保持浅色推导
      prefs.setBackgroundColor(const Color(0xfff9f6f0));
      expect(prefs.effectiveThemeMode, ThemeMode.light);

      // 切换回跟随系统保留背景并按亮度推导
      prefs.setThemeMode(ThemeMode.system);
      expect(prefs.backgroundColor, const Color(0xfff9f6f0));
      expect(prefs.effectiveThemeMode, ThemeMode.light);
    });

    test('Hex 颜色解析与格式化覆盖正常与非法输入', () {
      expect(formatHexColor(const Color(0xff285bfa)), '#285BFA');
      expect(parseHexColor('#285bfa'), const Color(0xff285bfa));
      expect(parseHexColor('  0E1117 '), const Color(0xff0e1117));
      expect(parseHexColor('#123'), isNull);
      expect(parseHexColor('#GGGGGG'), isNull);
      expect(parseHexColor(''), isNull);
      expect(parseHexColor(null), isNull);
    });
  });

  group('多语言 AppStrings 映射与兼容', () {
    test('fromLocale 正确覆盖简中、繁中、英文、日文及未知语种', () {
      expect(AppStrings.fromLocale(null).appName, '听澜');
      expect(AppStrings.fromLocale(const Locale('zh', 'CN')).appName, '听澜');
      expect(AppStrings.fromLocale(const Locale('zh', 'TW')).appName, '聽瀾');
      expect(
        AppStrings.fromLocale(
          const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
        ).appName,
        '聽瀾',
      );
      expect(
        AppStrings.fromLocale(const Locale('en', 'US')).appName,
        'Tinglan',
      );
      expect(AppStrings.fromLocale(const Locale('ja', 'JP')).appName, '聴瀾');
      expect(
        AppStrings.fromLocale(const Locale('fr', 'FR')).appName,
        'Tinglan',
      );
    });

    testWidgets('无 AppPreferencesScope 时稳定回退简体中文', (tester) async {
      late AppStrings resolved;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en', 'US'),
          home: Builder(
            builder: (context) {
              resolved = context.l10n;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(resolved.appName, '听澜');
      expect(resolved.settingsTitle, '设置');
    });
  });

  group('全局主题引擎与自定义背景色对比度', () {
    test('全部主题方案、预设背景与极端自定义背景均保持可读对比度', () {
      final customCanvases = <Color>[
        ...backgroundPresets.map((p) => p.color),
        const Color(0xff1e3a8a), // 饱和深蓝
        const Color(0xfffde68a), // 暖黄
        const Color(0xffffffff), // 纯白
        const Color(0xff000000), // 纯黑
      ];

      for (final preset in AppThemePreset.values) {
        for (final brightness in Brightness.values) {
          final theme = playerTheme(brightness, preset: preset);
          expect(theme.brightness, brightness);
          expect(
            _contrastRatio(
              theme.colorScheme.onSurface,
              theme.colorScheme.surface,
            ),
            greaterThanOrEqualTo(7.0),
          );
          expect(
            _contrastRatio(
              theme.colorScheme.primary,
              theme.colorScheme.surface,
            ),
            greaterThanOrEqualTo(3.0),
          );
        }
      }

      for (final canvas in customCanvases) {
        final brightness = ThemeData.estimateBrightnessForColor(canvas);
        for (final preset in AppThemePreset.values) {
          final theme = playerTheme(
            brightness,
            preset: preset,
            backgroundColor: canvas,
          );
          expect(theme.scaffoldBackgroundColor, canvas);
          expect(
            _contrastRatio(theme.colorScheme.onSurface, canvas),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            _contrastRatio(theme.colorScheme.primary, canvas),
            greaterThanOrEqualTo(3.0),
          );
        }
      }
    });
  });

  group('设置页多语言、外观主题与背景色、播放偏好及缓存清理交互', () {
    testWidgets('多语言实时切换覆盖中/英/日/繁中并正确持久化', (tester) async {
      final dir = Directory.systemTemp.createTempSync('openm_l10n_ui_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final library = Library.open(dir);
      addTearDown(library.dispose);
      final prefs = AppPreferences()..bind(library);

      await tester.pumpWidget(
        OpenM(
          preferences: prefs,
          home: Scaffold(body: SettingsPage(library)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('外观与主题'), findsOneWidget);
      expect(find.text('语言'), findsOneWidget);

      // 切换为 English
      await tester.tap(find.text('语言'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();

      expect(prefs.language, AppLanguage.en);
      expect(find.text('Appearance & Theme'), findsOneWidget);
      expect(find.text('Language'), findsOneWidget);

      // 切换为 日本語
      await tester.tap(find.text('Language'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('日本語'));
      await tester.pumpAndSettle();

      expect(prefs.language, AppLanguage.ja);
      expect(find.text('外観とテーマ'), findsOneWidget);

      // 切换为 繁體中文
      await tester.tap(find.text('言語'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('繁體中文'));
      await tester.pumpAndSettle();

      expect(prefs.language, AppLanguage.zhHant);
      expect(find.text('外觀與主題'), findsOneWidget);
    });

    testWidgets('外观定制页支持切换明暗模式、6 套主题、预设背景、自定义 Hex 背景与恢复默认', (tester) async {
      final dir = Directory.systemTemp.createTempSync('openm_theme_ui_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final library = Library.open(dir);
      addTearDown(library.dispose);
      final prefs = AppPreferences()..bind(library);

      await tester.pumpWidget(
        OpenM(
          preferences: prefs,
          home: AppearanceSettingsPage(preferences: prefs),
        ),
      );
      await tester.pumpAndSettle();

      // 切换主题配色为落霞橙
      await tester.scrollUntilVisible(find.text('落霞橙'), 180);
      await tester.tap(find.text('落霞橙'));
      await tester.pumpAndSettle();
      expect(prefs.themePreset, AppThemePreset.sunset);

      // 点击纯黑 OLED 预设背景，验证全局主题画布同步变为纯黑
      await tester.scrollUntilVisible(find.text('纯黑 OLED'), 180);
      await tester.tap(find.text('纯黑 OLED'));
      await tester.pumpAndSettle();
      expect(prefs.backgroundColor, const Color(0xff000000));
      final scaffoldCtx = tester.element(find.byType(Scaffold));
      expect(
        Theme.of(scaffoldCtx).scaffoldBackgroundColor,
        const Color(0xff000000),
      );
      expect(Theme.of(scaffoldCtx).brightness, Brightness.dark);

      // 打开自定义颜色弹窗，测试非法 Hex 校验与合法 Hex 应用
      await tester.scrollUntilVisible(find.text('自定义背景色'), -180);
      await tester.tap(find.text('自定义背景色'));
      await tester.pumpAndSettle();

      final hexField = find.byType(TextField);
      await tester.enterText(hexField, '#ZZZZZZ');
      await tester.pumpAndSettle();
      expect(find.text('请输入 6 位十六进制色值，例如 #F6F1E9'), findsOneWidget);
      final disabledBtn = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '应用背景色'),
      );
      expect(disabledBtn.onPressed, isNull);

      await tester.enterText(hexField, '#22303C');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '应用背景色'));
      await tester.pumpAndSettle();

      expect(prefs.backgroundColor, const Color(0xff22303c));
      expect(
        Theme.of(tester.element(find.byType(Scaffold))).scaffoldBackgroundColor,
        const Color(0xff22303c),
      );

      // 关闭动态封面背景开关
      await tester.scrollUntilVisible(find.text('播放页动态封面背景'), 180);
      await tester.tap(find.text('播放页动态封面背景'));
      await tester.pumpAndSettle();
      expect(prefs.dynamicPlayerBackdrop, isFalse);

      // 恢复默认
      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();
      expect(prefs.themeMode, ThemeMode.system);
      expect(prefs.themePreset, AppThemePreset.ocean);
      expect(prefs.backgroundColor, isNull);
      expect(prefs.dynamicPlayerBackdrop, isTrue);
    });

    testWidgets('播放与歌词设置页和存储缓存清理页工作正常', (tester) async {
      final dir = Directory.systemTemp.createTempSync('openm_storage_ui_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final library = Library.open(dir);
      addTearDown(library.dispose);
      final prefs = AppPreferences()..bind(library);

      // 写入测试封面缓存文件（匹配 artwork/<scope>/<id>.art 结构）
      final artScopeDir = Directory('${dir.path}/artwork/scope_sample')
        ..createSync(recursive: true);
      final artFile = File('${artScopeDir.path}/sample.art')
        ..writeAsBytesSync(List<int>.filled(2048, 7));

      final audioFile = _makeWave(dir);
      final imported = await tester.runAsync(
        () => library.importFiles([audioFile.path]),
      );
      expect(imported?.added, 1);
      library.markPlayed(library.tracks.first);
      expect(library.recentTracks.length, 1);

      await tester.pumpWidget(
        OpenM(
          preferences: prefs,
          home: Scaffold(body: SettingsPage(library)),
        ),
      );
      await tester.pumpAndSettle();

      // 1) 播放与歌词偏好
      await tester.tap(find.text('播放与歌词'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('单曲循环'));
      await tester.pumpAndSettle();
      expect(prefs.defaultRepeatMode, RepeatMode.one);

      await tester.tap(find.text('默认展开沉浸歌词'));
      await tester.pumpAndSettle();
      expect(prefs.preferImmersiveLyrics, isTrue);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      // 2) 存储与缓存管理
      await tester.scrollUntilVisible(find.text('存储与缓存管理'), 180);
      await tester.tap(find.text('存储与缓存管理'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 10 && find.text('...').evaluate().isNotEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }

      expect(
        await tester.runAsync(() => library.artworkCache.totalBytes()),
        2048,
      );

      // 清理封面缓存（第一个“清理”按钮）
      final clearButtons = find.widgetWithText(TextButton, '清理');
      await tester.tap(clearButtons.first);
      for (var i = 0; i < 20 && artFile.existsSync(); i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pumpAndSettle();
      expect(await tester.runAsync(() => library.artworkCache.totalBytes()), 0);
      expect(artFile.existsSync(), isFalse);
      // 清理最近播放记录（第二个“清理”按钮，需二次确认）
      await tester.tap(clearButtons.last);
      await tester.pumpAndSettle();
      expect(find.text('确认清理'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '清理'));
      await tester.pumpAndSettle();
      expect(library.recentTracks, isEmpty);
    });

    testWidgets('关闭播放页动态封面背景时直接使用当前主题纯色背景', (tester) async {
      final prefs = AppPreferences(
        backgroundColor: const Color(0xff101a14),
        dynamicPlayerBackdrop: false,
      );
      const track = Track(
        id: 'online:1',
        title: '夜航',
        artist: '听澜',
        album: '星海',
        duration: Duration(minutes: 4),
        source: MusicSource.netease,
        artworkId: 'cover-1',
      );

      await tester.pumpWidget(
        OpenM(
          preferences: prefs,
          home: Scaffold(
            body: SizedBox(
              width: 300,
              height: 300,
              child: PlayerBackdrop(
                track: track,
                gateway: Gateway(() => ''),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final containers = tester
          .widgetList<AnimatedContainer>(
            find.descendant(
              of: find.byType(PlayerBackdrop),
              matching: find.byType(AnimatedContainer),
            ),
          )
          .toList();
      expect(containers.length, 2);
      final outerDecoration = containers.first.decoration! as BoxDecoration;
      final innerDecoration = containers.last.decoration! as BoxDecoration;
      expect(outerDecoration.color, const Color(0xff101a14));
      expect(outerDecoration.gradient, isNull);
      expect(innerDecoration.gradient, isNull);
    });
  });
}
