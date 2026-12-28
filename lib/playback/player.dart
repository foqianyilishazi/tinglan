import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';

import '../core/track.dart';
import 'android_catalog.dart';
import 'src/handler.dart';
import 'src/protected_audio.dart';

export '../core/track.dart' show RepeatMode;
export 'src/handler.dart'
    show
        Player,
        PlaybackStatus,
        QueuePlayer,
        RestorablePlayer,
        PagedPlayer,
        ReplayGainPlayer,
        VolumePlayer;

Future<PlaybackHandler>? _instance;

const playbackServiceConfig = AudioServiceConfig(
  androidNotificationChannelId: 'openm.playback',
  androidNotificationChannelName: '听澜音乐播放',
  androidNotificationIcon: 'drawable/ic_stat_tinglan',
  androidStopForegroundOnPause: false,
  fastForwardInterval: PlaybackHandler.seekInterval,
  rewindInterval: PlaybackHandler.seekInterval,
  androidBrowsableRootExtras: {'android.media.browse.SEARCH_SUPPORTED': true},
);

/// Call once at app startup. Concurrent callers share the first resolver.
Future<PlaybackHandler> createPlayer(
  Future<Playable> Function(Track) resolve, {
  StreamHeaders? headers,
  String? Function(Track)? offlineFile,
  Future<AndroidCatalog?>? androidCatalog,
}) => _instance ??= _initialize(resolve, headers, offlineFile, androidCatalog);

Future<PlaybackHandler> _initialize(
  Future<Playable> Function(Track) resolve,
  StreamHeaders? headers,
  String? Function(Track)? offlineFile,
  Future<AndroidCatalog?>? androidCatalog,
) async {
  if (Platform.isWindows || Platform.isLinux) {
    JustAudioMediaKit.ensureInitialized();
    return PlaybackHandler(
      AudioPlayer(),
      resolve,
      headers: headers,
      prepareAhead: const Duration(seconds: 12),
    );
  }
  if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) {
    throw UnsupportedError('当前平台不支持音频播放');
  }

  final handler = await AudioService.init(
    // Only the handler below may resume playback after an interruption.
    builder: () => PlaybackHandler(
      AudioPlayer(handleInterruptions: false),
      resolve,
      offlineFile: offlineFile,
      createDeck: () => AudioPlayer(handleInterruptions: false),
      headers: headers,
      prepareAhead: const Duration(seconds: 12),
    )..androidCatalog = androidCatalog,
    config: playbackServiceConfig,
  );
  final session = await AudioSession.instance;
  await session.configure(const AudioSessionConfiguration.music());
  session.interruptionEventStream.listen(handler.onInterruption);
  session.becomingNoisyEventStream.listen((_) => handler.onBecomingNoisy());
  return handler;
}
