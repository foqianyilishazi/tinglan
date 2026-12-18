import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path_provider/path_provider.dart';
import 'core/connections.dart';
import 'core/library.dart';
import 'playback/history.dart';
import 'playback/player.dart';
import 'ui/drift_launch.dart';
import 'ui/service_home.dart';
import 'ui/style.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const OpenM(home: DriftLaunch(initialize: _preparePlayer)));
}

Future<Widget> _preparePlayer() async {
  final home = await getApplicationSupportDirectory();
  final library = Library.open(home);
  try {
    final services = ClientConnections(library);
    final player = await createPlayer(
      services.resolve,
      headers: services.streamHeaders,
    );
    PlaybackHistory(
      player,
      library,
      currentHistory: () => services.current?.gateway.history,
    );
    return ServiceHome(
      services: services,
      player: player,
      onLeave: player.endSession,
    );
  } catch (_) {
    library.dispose();
    rethrow;
  }
}

class OpenM extends StatelessWidget {
  const OpenM({super.key, required this.home});
  final Widget home;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '听澜',
    debugShowCheckedModeBanner: false,
    theme: playerTheme(Brightness.light),
    darkTheme: playerTheme(Brightness.dark),
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: home,
  );
}
