import 'package:flutter/material.dart';

import 'library.dart';
import 'track.dart';

/// Supported interface languages. Default stays Simplified Chinese so offline
/// launches and existing expectations remain consistent until changed.
enum AppLanguage {
  zhHans('zh_CN', Locale('zh', 'CN')),
  zhHant('zh_TW', Locale('zh', 'TW')),
  en('en_US', Locale('en', 'US')),
  ja('ja_JP', Locale('ja', 'JP')),
  system('system', null);

  const AppLanguage(this.storageKey, this.locale);

  final String storageKey;
  final Locale? locale;

  static AppLanguage fromKey(String? raw) =>
      AppLanguage.values.where((l) => l.storageKey == raw).firstOrNull ??
      AppLanguage.zhHans;
}

/// Curated full-theme color schemes across the entire player.
enum AppThemePreset {
  ocean(
    id: 'ocean',
    seed: Color(0xff285bfa),
    lightPrimary: Color(0xff2857ed),
    darkPrimary: Color(0xff90bcff),
    lightSecondary: Color(0xff007878),
    darkSecondary: Color(0xff5fe1d4),
    lightPrimaryContainer: Color(0xffdfeaff),
    darkPrimaryContainer: Color(0xff213864),
    lightOnPrimaryContainer: Color(0xff1746c4),
    darkOnPrimaryContainer: Color(0xffdceaff),
    lightSurface: Color(0xfffcfcfe),
    darkSurface: Color(0xff111216),
  ),
  pine(
    id: 'pine',
    seed: Color(0xff0e7c6b),
    lightPrimary: Color(0xff0e7c6b),
    darkPrimary: Color(0xff67e5cf),
    lightSecondary: Color(0xff2a6f97),
    darkSecondary: Color(0xff84c8f2),
    lightPrimaryContainer: Color(0xffd3f5ee),
    darkPrimaryContainer: Color(0xff143d36),
    lightOnPrimaryContainer: Color(0xff084c41),
    darkOnPrimaryContainer: Color(0xffcef7ef),
    lightSurface: Color(0xfff8fbfa),
    darkSurface: Color(0xff0f1514),
  ),
  sunset(
    id: 'sunset',
    seed: Color(0xffd9532f),
    lightPrimary: Color(0xffcf4b27),
    darkPrimary: Color(0xffffa285),
    lightSecondary: Color(0xff9c4a6b),
    darkSecondary: Color(0xfff3a3c0),
    lightPrimaryContainer: Color(0xffffe2d8),
    darkPrimaryContainer: Color(0xff522316),
    lightOnPrimaryContainer: Color(0xff7d260f),
    darkOnPrimaryContainer: Color(0xffffe4db),
    lightSurface: Color(0xfffffbf9),
    darkSurface: Color(0xff171211),
  ),
  violet(
    id: 'violet',
    seed: Color(0xff6a4cd8),
    lightPrimary: Color(0xff6243d4),
    darkPrimary: Color(0xffc3b0ff),
    lightSecondary: Color(0xff2d7d9a),
    darkSecondary: Color(0xff7dd3ef),
    lightPrimaryContainer: Color(0xffe9e2ff),
    darkPrimaryContainer: Color(0xff2e2159),
    lightOnPrimaryContainer: Color(0xff3b2194),
    darkOnPrimaryContainer: Color(0xffeae4ff),
    lightSurface: Color(0xfffcfaff),
    darkSurface: Color(0xff13111a),
  ),
  sakura(
    id: 'sakura',
    seed: Color(0xffc93b6b),
    lightPrimary: Color(0xffc23464),
    darkPrimary: Color(0xffff9fbc),
    lightSecondary: Color(0xff6e57a8),
    darkSecondary: Color(0xffc7b5f8),
    lightPrimaryContainer: Color(0xffffdfe9),
    darkPrimaryContainer: Color(0xff52192d),
    lightOnPrimaryContainer: Color(0xff7f183c),
    darkOnPrimaryContainer: Color(0xffffe1eb),
    lightSurface: Color(0xfffffafc),
    darkSurface: Color(0xff181114),
  ),
  amber(
    id: 'amber',
    seed: Color(0xffb86b11),
    lightPrimary: Color(0xffaa5f08),
    darkPrimary: Color(0xfff8c06b),
    lightSecondary: Color(0xff2e7668),
    darkSecondary: Color(0xff79d6c2),
    lightPrimaryContainer: Color(0xffffebd0),
    darkPrimaryContainer: Color(0xff4a2d0b),
    lightOnPrimaryContainer: Color(0xff6d3b02),
    darkOnPrimaryContainer: Color(0xffffecd4),
    lightSurface: Color(0xfffffcf7),
    darkSurface: Color(0xff16130e),
  );

  const AppThemePreset({
    required this.id,
    required this.seed,
    required this.lightPrimary,
    required this.darkPrimary,
    required this.lightSecondary,
    required this.darkSecondary,
    required this.lightPrimaryContainer,
    required this.darkPrimaryContainer,
    required this.lightOnPrimaryContainer,
    required this.darkOnPrimaryContainer,
    required this.lightSurface,
    required this.darkSurface,
  });

  final String id;
  final Color seed;
  final Color lightPrimary;
  final Color darkPrimary;
  final Color lightSecondary;
  final Color darkSecondary;
  final Color lightPrimaryContainer;
  final Color darkPrimaryContainer;
  final Color lightOnPrimaryContainer;
  final Color darkOnPrimaryContainer;
  final Color lightSurface;
  final Color darkSurface;

  static AppThemePreset fromId(String? raw) =>
      AppThemePreset.values.where((p) => p.id == raw).firstOrNull ??
      AppThemePreset.ocean;
}

class BackgroundPreset {
  const BackgroundPreset({
    required this.id,
    required this.color,
    required this.dark,
  });

  final String id;
  final Color color;
  final bool dark;
}

/// Curated artistic background surfaces spanning light paper tints and dark night tones.
const List<BackgroundPreset> backgroundPresets = [
  BackgroundPreset(id: 'rice_paper', color: Color(0xfff9f6f0), dark: false),
  BackgroundPreset(id: 'morning_mist', color: Color(0xffeef6f5), dark: false),
  BackgroundPreset(id: 'glacier', color: Color(0xffeef4fc), dark: false),
  BackgroundPreset(id: 'soft_blush', color: Color(0xfffdf2f6), dark: false),
  BackgroundPreset(id: 'warm_linen', color: Color(0xfffcf5e8), dark: false),
  BackgroundPreset(id: 'lavender', color: Color(0xfff3f0fc), dark: false),
  BackgroundPreset(id: 'midnight_ink', color: Color(0xff0e1117), dark: true),
  BackgroundPreset(id: 'pure_oled', color: Color(0xff000000), dark: true),
  BackgroundPreset(id: 'deep_teal', color: Color(0xff0d1a1c), dark: true),
  BackgroundPreset(id: 'twilight_plum', color: Color(0xff161224), dark: true),
  BackgroundPreset(id: 'espresso', color: Color(0xff1a1512), dark: true),
  BackgroundPreset(id: 'forest_slate', color: Color(0xff101a14), dark: true),
];

/// App-wide user preferences backed by SQLite's `settings` table when bound.
class AppPreferences extends ChangeNotifier {
  AppPreferences({
    AppLanguage language = AppLanguage.zhHans,
    ThemeMode themeMode = ThemeMode.system,
    AppThemePreset themePreset = AppThemePreset.ocean,
    Color? backgroundColor,
    bool dynamicPlayerBackdrop = true,
    double lyricFontScale = 1.0,
    RepeatMode defaultRepeatMode = RepeatMode.all,
    bool preferImmersiveLyrics = false,
  }) : _language = language,
       _themeMode = themeMode,
       _themePreset = themePreset,
       _backgroundColor = backgroundColor,
       _dynamicPlayerBackdrop = dynamicPlayerBackdrop,
       _lyricFontScale = lyricFontScale.clamp(minLyricScale, maxLyricScale),
       _defaultRepeatMode = defaultRepeatMode,
       _preferImmersiveLyrics = preferImmersiveLyrics;

  static const double minLyricScale = 0.85;
  static const double maxLyricScale = 1.40;

  static const _kLanguage = 'language';
  static const _kThemeMode = 'themeMode';
  static const _kThemePreset = 'themePreset';
  static const _kBackgroundColor = 'backgroundColor';
  static const _kDynamicBackdrop = 'dynamicPlayerBackdrop';
  static const _kLyricFontScale = 'lyricFontScale';
  static const _kDefaultRepeat = 'defaultRepeatMode';
  static const _kPreferImmersive = 'preferImmersiveLyrics';

  Library? _library;
  AppLanguage _language;
  ThemeMode _themeMode;
  AppThemePreset _themePreset;
  Color? _backgroundColor;
  bool _dynamicPlayerBackdrop;
  double _lyricFontScale;
  RepeatMode _defaultRepeatMode;
  bool _preferImmersiveLyrics;

  AppLanguage get language => _language;
  ThemeMode get themeMode => _themeMode;
  AppThemePreset get themePreset => _themePreset;
  Color? get backgroundColor => _backgroundColor;
  bool get dynamicPlayerBackdrop => _dynamicPlayerBackdrop;
  double get lyricFontScale => _lyricFontScale;
  RepeatMode get defaultRepeatMode => _defaultRepeatMode;
  bool get preferImmersiveLyrics => _preferImmersiveLyrics;

  /// Effective theme mode: when an explicit custom background color is chosen,
  /// derive light/dark mode from the background luminance so controls and text
  /// always match the chosen canvas immediately.
  ThemeMode get effectiveThemeMode {
    final bg = _backgroundColor;
    if (bg == null) return _themeMode;
    return ThemeData.estimateBrightnessForColor(bg) == Brightness.dark
        ? ThemeMode.dark
        : ThemeMode.light;
  }

  void bind(Library library) {
    if (identical(_library, library)) return;
    _library = library;
    _loadFromLibrary(library);
    notifyListeners();
  }

  void _loadFromLibrary(Library library) {
    _language = AppLanguage.fromKey(library.readPreference(_kLanguage));
    _themeMode = _parseThemeMode(library.readPreference(_kThemeMode));
    _themePreset = AppThemePreset.fromId(library.readPreference(_kThemePreset));
    _backgroundColor = parseHexColor(library.readPreference(_kBackgroundColor));
    _dynamicPlayerBackdrop = switch (library.readPreference(
      _kDynamicBackdrop,
    )) {
      '0' => false,
      _ => true,
    };
    final rawScale = double.tryParse(
      library.readPreference(_kLyricFontScale) ?? '',
    );
    _lyricFontScale = (rawScale ?? 1.0).clamp(minLyricScale, maxLyricScale);
    _defaultRepeatMode =
        RepeatMode.values
            .where((m) => m.name == library.readPreference(_kDefaultRepeat))
            .firstOrNull ??
        RepeatMode.all;
    _preferImmersiveLyrics = library.readPreference(_kPreferImmersive) == '1';
  }

  void setLanguage(AppLanguage value) {
    if (_language == value) return;
    _persist(_kLanguage, value.storageKey);
    _language = value;
    notifyListeners();
  }

  void setThemeMode(ThemeMode value) {
    if (_themeMode == value && _backgroundColor == null) return;
    _persist(_kThemeMode, value.name);
    _themeMode = value;
    final bg = _backgroundColor;
    if (bg != null && value != ThemeMode.system) {
      final bgDark =
          ThemeData.estimateBrightnessForColor(bg) == Brightness.dark;
      final wantsDark = value == ThemeMode.dark;
      if (bgDark != wantsDark) {
        _persist(_kBackgroundColor, null);
        _backgroundColor = null;
      }
    }
    notifyListeners();
  }

  void setThemePreset(AppThemePreset value) {
    if (_themePreset == value) return;
    _persist(_kThemePreset, value.id);
    _themePreset = value;
    notifyListeners();
  }

  void setBackgroundColor(Color? color) {
    final normalized = color == null
        ? null
        : Color(color.toARGB32() | 0xff000000);
    if (_backgroundColor == normalized) return;
    _persist(
      _kBackgroundColor,
      normalized == null ? null : formatHexColor(normalized),
    );
    _backgroundColor = normalized;
    notifyListeners();
  }

  void setDynamicPlayerBackdrop(bool value) {
    if (_dynamicPlayerBackdrop == value) return;
    _persist(_kDynamicBackdrop, value ? '1' : '0');
    _dynamicPlayerBackdrop = value;
    notifyListeners();
  }

  void setLyricFontScale(double value) {
    final clamped =
        (value.clamp(minLyricScale, maxLyricScale) * 20).round() / 20;
    if ((_lyricFontScale - clamped).abs() < 0.001) return;
    _persist(_kLyricFontScale, clamped.toStringAsFixed(2));
    _lyricFontScale = clamped;
    notifyListeners();
  }

  void setDefaultRepeatMode(RepeatMode value) {
    if (_defaultRepeatMode == value) return;
    _persist(_kDefaultRepeat, value.name);
    _defaultRepeatMode = value;
    notifyListeners();
  }

  void setPreferImmersiveLyrics(bool value) {
    if (_preferImmersiveLyrics == value) return;
    _persist(_kPreferImmersive, value ? '1' : '0');
    _preferImmersiveLyrics = value;
    notifyListeners();
  }

  void resetAppearance() {
    _persist(_kThemeMode, ThemeMode.system.name);
    _persist(_kThemePreset, AppThemePreset.ocean.id);
    _persist(_kBackgroundColor, null);
    _persist(_kDynamicBackdrop, '1');
    _themeMode = ThemeMode.system;
    _themePreset = AppThemePreset.ocean;
    _backgroundColor = null;
    _dynamicPlayerBackdrop = true;
    notifyListeners();
  }

  void _persist(String key, String? value) {
    _library?.writePreference(key, value);
  }
}

ThemeMode _parseThemeMode(String? raw) =>
    ThemeMode.values.where((m) => m.name == raw).firstOrNull ??
    ThemeMode.system;

/// Format an opaque RGB color as `#RRGGBB`.
String formatHexColor(Color color) {
  final rgb = color.toARGB32() & 0x00ffffff;
  return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

/// Parse `#RRGGBB` or `RRGGBB` into an opaque [Color].
Color? parseHexColor(String? raw) {
  if (raw == null) return null;
  final clean = raw.trim().replaceFirst('#', '');
  if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(clean)) return null;
  final rgb = int.tryParse(clean, radix: 16);
  if (rgb == null) return null;
  return Color(0xff000000 | rgb);
}

class AppPreferencesScope extends InheritedNotifier<AppPreferences> {
  const AppPreferencesScope({
    super.key,
    required AppPreferences preferences,
    required super.child,
  }) : super(notifier: preferences);

  static AppPreferences? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<AppPreferencesScope>()
      ?.notifier;

  static AppPreferences of(BuildContext context) =>
      maybeOf(context) ?? _fallbackPreferences;
}

final AppPreferences _fallbackPreferences = AppPreferences();

extension AppPreferencesContext on BuildContext {
  AppPreferences get prefs => AppPreferencesScope.of(this);
}
