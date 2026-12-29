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
import 'ui/duo_viewport.dart';
import 'ui/service_home.dart';
import 'ui/style.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final preferences = AppPreferences();
  Future<Widget> initialize() => _preparePlayer(preferences);
  final Widget home;
  Future<ServiceHome>? phoneSession;
  if (Platform.isIOS) {
    final ready = _preparePlayer(preferences);
    phoneSession = ready;
    home = await prepareIOSLaunch(preferences, () => ready);
  } else if (Platform.isAndroid) {
    home = await prepareAndroidLaunch(initialize);
  } else {
    home = DriftLaunch(initialize: initialize);
  }
  runApp(
    OpenM(preferences: preferences, home: home, phoneSession: phoneSession),
  );
}

/// A MediaBrowser may start the cached engine without a phone Activity.
/// Start audio immediately. Only mount the login UI once the Activity is
/// visible (it may not yet have window focus when its first frame is due).
Future<DriftLaunch> prepareAndroidLaunch(
  Future<Widget> Function() initialize,
) async {
  final prepared = Future.sync(initialize);
  prepared.ignore(); // DriftLaunch still receives the original error.
  bool visible(AppLifecycleState? state) =>
      state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
  if (!visible(WidgetsBinding.instance.lifecycleState)) {
    final phone = Completer<void>();
    final listener = AppLifecycleListener(
      onStateChange: (state) {
        if (visible(state) && !phone.isCompleted) phone.complete();
      },
    );
    try {
      await phone.future;
    } finally {
      listener.dispose();
    }
  }
  return DriftLaunch(initialize: () => prepared);
}

/// CarPlay can be the only scene. Prepare audio without a frame, but don't
/// mount ServiceHome (login prompts and network probes) until the phone opens.
Future<DriftLaunch> prepareIOSLaunch(
  AppPreferences preferences,
  Future<Widget> Function() initialize,
) async {
  final prepared = Future.sync(initialize);
  // Observe early failures without consuming the phone's original error.
  unawaited(
    prepared.then<void>(
      (_) {},
      onError: (Object _) => AndroidCatalog.startupFailed(preferences),
    ),
  );
  await AndroidCatalog.waitForPhone();
  return DriftLaunch(initialize: () => prepared);
}

Future<ServiceHome> _preparePlayer(AppPreferences preferences) async {
  final home = await getApplicationSupportDirectory();
  final library = Library.open(home);
  final browser = Platform.isAndroid ? Completer<AndroidCatalog?>() : null;
  try {
    preferences.bind(library);
    final services = Platform.isAndroid || Platform.isIOS
        ? AndroidConnections(library)
        : ClientConnections(library);
    final catalog = services is AndroidConnections ? services.catalog : null;
    final player = await createPlayer(
      catalog?.resolve ?? services.resolve,
      headers: services.streamHeaders,
      androidCatalog: browser?.future,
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
      }
      await catalog.restoreLocalForVehicle();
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
    if (Platform.isIOS && catalog != null) {
      unawaited(
        catalog.bindCarPlay(
          player.start,
          preferences: preferences,
          started: (song) =>
              identical(player.current, song) &&
              player.playing &&
              player.error == null,
        ),
      );
    }
    if (browser != null && catalog != null) {
      catalog.bindAndroid(preferences, player.updateAndroidTrackLabel);
      catalog.bindQuick(player.start, player.pause);
    }
    browser?.complete(catalog);
    return ServiceHome(
      services: services,
      player: player,
      onLeave: player.endSession,
      desktopPanels: desktopPanels,
    );
  } catch (_) {
    if (browser != null && !browser.isCompleted) browser.complete(null);
    library.dispose();
    rethrow;
  }
}

class OpenM extends StatefulWidget {
  const OpenM({
    super.key,
    required this.home,
    this.preferences,
    this.phoneSession,
  });
  final Future<ServiceHome>? phoneSession;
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
          builder: widget.phoneSession == null
              ? null
              : (context, navigator) => DuoViewport(
                  companion: FutureBuilder<ServiceHome>(
                    future: widget.phoneSession,
                    builder: (_, snapshot) {
                      final session = snapshot.data;
                      if (session == null) return const SizedBox.shrink();
                      return DuoArtwork(
                        player: session.player,
                        gateway: () => session.services.current?.gateway,
                      );
                    },
                  ),
                  child: navigator!,
                ),
          home: widget.home,
        ),
      ),
    );
  }
}
