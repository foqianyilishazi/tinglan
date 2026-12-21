import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path_provider/path_provider.dart';
import 'core/app_preferences.dart';
import 'core/connections.dart';
import 'core/desktop_panels.dart';
import 'core/l10n.dart';
import 'core/library.dart';
import 'playback/android_catalog.dart';
import 'playback/lan_audio.dart';
import 'playback/history.dart';
import 'playback/player.dart';
import 'ui/drift_launch.dart';
import 'ui/service_home.dart';
import 'ui/style.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final preferences = AppPreferences();
  runApp(
    OpenM(
      preferences: preferences,
      home: DriftLaunch(initialize: () => _preparePlayer(preferences)),
    ),
  );
}

Future<Widget> _preparePlayer(AppPreferences preferences) async {
  final home = await getApplicationSupportDirectory();
  final library = Library.open(home);
  try {
    preferences.bind(library);
    final services = Platform.isAndroid || Platform.isIOS
        ? AndroidConnections(library)
        : ClientConnections(library);
    final catalog = services is AndroidConnections ? services.catalog : null;
    final player = await createPlayer(
      catalog?.resolve ?? services.resolve,
      headers: services.streamHeaders,
      offlineFile: (song) => shareableAudio(library, song),
    );
    if (catalog != null) {
      if (Platform.isIOS) {
        catalog.bindQuick(
          player.start,
          player.pause,
          resume: (songs, index, position) =>
              player.start(songs, index, initialPosition: position),
        );
        unawaited(catalog.bindCarPlay(player.start));
      } else {
        player.attachCatalog(catalog);
      }
    }
    player.applyDefaultRepeat(preferences.defaultRepeatMode);
    preferences.addListener(
      () => player.applyDefaultRepeat(preferences.defaultRepeatMode),
    );
    PlaybackHistory(
      player,
      library,
      currentHistory: () => services.current?.gateway.history,
    );
    final desktopPanels = DesktopPanels(
      player: player,
      library: library,
      currentGateway: () => services.current?.gateway,
    );
    return ServiceHome(
      services: services,
      player: player,
      onLeave: player.endSession,
      desktopPanels: desktopPanels,
    );
  } catch (_) {
    library.dispose();
    rethrow;
  }
}

class OpenM extends StatefulWidget {
  const OpenM({super.key, required this.home, this.preferences});
  final Widget home;
  final AppPreferences? preferences;

  @override
  State<OpenM> createState() => _OpenMState();
}

class _OpenMState extends State<OpenM> {
  AppPreferences? _owned;

  AppPreferences get _preferences =>
      widget.preferences ?? (_owned ??= AppPreferences());

  @override
  void dispose() {
    _owned?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final prefs = _preferences;
    return AppPreferencesScope(
      preferences: prefs,
      child: ListenableBuilder(
        listenable: prefs,
        builder: (context, _) => MaterialApp(
          onGenerateTitle: (context) => context.l10n.appName,
          debugShowCheckedModeBanner: false,
          themeMode: prefs.effectiveThemeMode,
          theme: playerTheme(
            Brightness.light,
            preset: prefs.themePreset,
            backgroundColor: prefs.backgroundColor,
          ),
          darkTheme: playerTheme(
            Brightness.dark,
            preset: prefs.themePreset,
            backgroundColor: prefs.backgroundColor,
          ),
          locale: prefs.language.locale,
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: widget.home,
        ),
      ),
    );
  }
}
