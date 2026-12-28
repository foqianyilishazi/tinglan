import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../core/app_preferences.dart';
import '../core/connections.dart';
import '../core/l10n.dart';
import '../core/service.dart';
import '../core/track.dart';

final _random = Random.secure();
String _token() => List.generate(
  4,
  (_) => _random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0'),
).join();
final _unsafe = RegExp(
  r'[\\/:@=?%\x00-\x1f]|bearer\s|password|token|authorization|api[_-]?key',
  caseSensitive: false,
);
String _text(String value, String fallback) =>
    value.trim().isEmpty || value.length > 120 || _unsafe.hasMatch(value)
    ? fallback
    : value.trim();

/// Mobile system metadata must not expose service IDs or server paths.
MediaItem androidQueueItem(Track track, {String? id, String fallback = '歌曲'}) =>
    MediaItem(
      id: id ?? _token(),
      title: _text(track.title, fallback),
      artist: _text(track.artist, ''),
      album: _text(track.album, ''),
      duration: track.duration,
      playable: true,
    );

/// Only these queue entries bypass the normal (potentially online) resolver.
class _Offline extends Track {
  _Offline(Track song, this.session)
    : super(
        id: song.id,
        source: song.source,
        title: song.title,
        artist: song.artist,
        album: song.album,
        path: song.path,
        duration: song.duration,
      );
  final Object session;
}

typedef StartOffline = Future<void> Function(List<Track>, int);

/// App-scoped. Notify already connected browsers even when the last request
/// was made before the user chose a service on the phone.
class AndroidConnections extends ClientConnections {
  AndroidConnections(super.library, {super.client, super.logins});
  late final catalog = AndroidCatalog(this);

  @override
  void enter(MusicConnection connection) {
    super.enter(connection);
    catalog.invalidate();
  }

  @override
  void leave() {
    super.leave();
    catalog.invalidate();
  }
}

class AndroidCatalog with WidgetsBindingObserver {
  AndroidCatalog(this.services);
  final ClientConnections services;
  final _ids = <(String, String), String>{};
  final _issued = <String, (String, String)>{};
  Object? _session;
  Object _epoch = Object();
  Timer? _refresh;
  final _pending = <String>{};

  void _changed() {
    if (_carBound) {
      // enter() can also call leave(); publish only the final session.
      _refresh ??= Timer(Duration.zero, () {
        _refresh = null;
        if (_carBound) unawaited(_reloadCar());
      });
      return;
    }
    final notify = _notifyAndroid;
    if (notify == null) return;
    _pending.addAll([AudioService.browsableRootId, AudioService.recentRootId]);
    for (final entry in _ids.entries) {
      if (entry.key.$1 == 'root' || entry.key.$1 == 'lists') {
        _pending.add(entry.value);
      }
    }
    _refresh ??= Timer(const Duration(milliseconds: 250), () {
      _refresh = null;
      for (final parent in _pending) {
        notify(parent);
      }
      _pending.clear();
    });
  }

  AppStrings _strings = AppStrings.fromLocale(null);
  Map<String, String> get _sections => {
    'recent': _strings.carRecent,
    'favorites': _strings.carFavorites,
    'lists': _strings.localPlaylists,
    'offline': _strings.queueOffline,
  };
  static const _limit = 100;
  static const _channel = MethodChannel('app.openm.openm/quick');

  void invalidate() {
    _resetCar = true;
    _changed();
    _epoch = Object();
    _session = null;
    _ids.clear();
    _issued.clear();
  }

  MusicConnection? _active() {
    final current = services.current;
    if (!identical(current?.gateway, _session)) {
      if (_session != null) invalidate();
      _session = current?.gateway;
    }
    return current;
  }

  String _issue(String parent, String key) {
    final entry = (parent, key);
    final id = _ids.putIfAbsent(entry, _token);
    _issued[id] = entry;
    return id;
  }

  // Device playlists and imports are local-mode data. Server downloads need
  // authenticated ownership; unscoped provider IDs cannot prove this.
  bool _available(Track song, MusicConnection active) {
    final path = song.path;
    if (path == null || !path.startsWith('/')) return false;
    if (active.profile.kind == ServiceKind.local) {
      if (song.source != MusicSource.local) return false;
    } else if (active.gateway.server?.owns(song) != true) {
      return false;
    }
    return FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.file;
  }

  Future<Playable> resolve(Track song) async {
    if (song is! _Offline) return services.resolve(song);
    final active = _active();
    if (active != null &&
        identical(_epoch, song.session) &&
        _available(song, active) &&
        services.library.hasOfflineCopy(song)) {
      return (uri: Uri.file(song.path!), duration: song.duration);
    }
    throw const MusicError('离线歌曲不可用');
  }

  Iterable<Track> _songs(String parent, MusicConnection active) {
    final db = services.library;
    final local = active.profile.kind == ServiceKind.local;
    final Iterable<Track> tracks;
    switch (parent) {
      case 'recent':
        tracks = local
            ? db.recentTracks
            : (active.gateway.history?.recent ?? const <Track>[])
                  .map((t) => db.find(t.key))
                  .whereType<Track>();
      case 'favorites':
        tracks = local ? db.tracks.where(db.favorite) : const [];
      case 'offline':
        tracks = db.tracks;
      default:
        final list = _issued[parent];
        if (!local || list == null || list.$1 != 'lists') return const [];
        final id = int.parse(list.$2);
        if (!db.playlists.any((p) => p.id == id)) return const [];
        tracks = db.playlistTracks(id);
    }
    return tracks.where((t) => _available(t, active)).take(_limit);
  }

  List<MediaItem> children(String id) {
    final active = _active();
    if (active == null) return const [];
    MediaItem folder(String parent, String key, String title) =>
        MediaItem(id: _issue(parent, key), title: title, playable: false);
    if (id == AudioService.browsableRootId) {
      return [
        for (final e in _sections.entries) folder('root', e.key, e.value),
      ];
    }
    final entry = _issued[id];
    final parent = id == AudioService.recentRootId
        ? 'recent'
        : entry?.$1 == 'root'
        ? entry!.$2
        : entry?.$1 == 'lists'
        ? id
        : null;
    if (parent == null) return const [];
    if (parent == 'lists') {
      if (active.profile.kind != ServiceKind.local) return const [];
      return [
        for (final list in services.library.playlists.take(_limit))
          folder(
            'lists',
            '${list.id}',
            _text(list.name, _strings.localPlaylists),
          ),
      ];
    }
    return [for (final song in _songs(parent, active)) _item(parent, song)];
  }

  MediaItem _item(String parent, Track song) => androidQueueItem(
    song,
    id: _issue(parent, song.key),
    fallback: _strings.carTrack,
  );

  // A search result need not be on the first browse page. Re-read the
  // indexed offline copy, not a path supplied by a controller or a stale ID.
  Track? _offline(String key, MusicConnection active) {
    final db = services.library;
    final song = db.find(key);
    if (song == null || !db.hasOfflineCopy(song)) return null;
    return _available(song, active) ? song : null;
  }

  List<MediaItem> search(String query) {
    final active = _active();
    if (active == null || query.length > 120 || query.trim().isEmpty) {
      return const [];
    }
    final needle = query.trim().toLowerCase();
    // Match only displayable tags. Don't stat files or mint IDs for misses.
    bool matches(String value) => value.toLowerCase().contains(needle);
    final songs = services.library.tracks
        .where((song) {
          return matches(_text(song.title, _strings.carTrack)) ||
              matches(_text(song.artist, '')) ||
              matches(_text(song.album, ''));
        })
        .where((song) => _available(song, active));
    return [for (final song in songs.take(_limit)) _item('offline', song)];
  }

  MediaItem? item(String id) {
    final active = _active();
    if (active == null) return null;
    final entry = _issued[id];
    if (entry == null) return null;
    if (entry.$1 == 'offline') {
      final song = _offline(entry.$2, active);
      return song == null ? null : _item('offline', song);
    }
    final parent = _sections.containsKey(entry.$1)
        ? _ids[('root', entry.$1)] ?? entry.$1
        : entry.$1;
    return children(parent).where((m) => m.id == id).firstOrNull;
  }

  Future<bool> select(String id, StartOffline start) async {
    final active = _active();
    final entry = _issued[id];
    if (active == null ||
        entry == null ||
        entry.$1 == 'root' ||
        entry.$1 == 'lists') {
      return false;
    }
    return _start(active, entry.$1, entry.$2, start);
  }

  Future<bool> _start(
    MusicConnection active,
    String parent,
    String? key,
    StartOffline start,
  ) async {
    final songs = [
      for (final song in _songs(parent, active)) _Offline(song, _epoch),
    ];
    var index = key == null ? 0 : songs.indexWhere((s) => s.key == key);
    if (index < 0 && parent == 'offline' && key != null) {
      final match = _offline(key, active);
      if (match == null) return false;
      // A result beyond the browse page must not enqueue unrelated tracks.
      songs
        ..clear()
        ..add(_Offline(match, _epoch));
      index = 0;
    }
    if (index < 0 || songs.isEmpty) return false;
    await start(List<Track>.unmodifiable(songs), index);
    return identical(songs[index].session, _epoch);
  }

  Future<bool> quick(String action, StartOffline start) async {
    final active = _active();
    if (active == null ||
        !const {'recent', 'offline', 'favorites'}.contains(action)) {
      return false;
    }
    return _start(active, action, null, start);
  }

  static const _car = MethodChannel('app.openm/car-catalog');
  bool _carBound = false;
  bool _resetCar = true;
  AppPreferences? _preferences;

  static Future<void> waitForPhone() async {
    try {
      await _car.invokeMethod<void>('waitForPhone');
    } on MissingPluginException {
      // Older hosts have no independent dashboard scene.
    } on PlatformException {
      // A broken dashboard channel must not block the phone's first frame.
    }
  }

  static void startupFailed(AppPreferences preferences) {
    final strings = _language(preferences);
    _car.invokeMethod<void>('reload', {
      'reset': true,
      'failed': true,
      'labels': {'title': strings.appName, 'error': strings.carStartupError},
    }).ignore();
  }

  /// Only the phone can resume an online target or access a saved login.
  Future<void> restoreLocalForVehicle() async {
    final target = services.library.startupTarget;
    if (services.current != null ||
        target?.profile.kind != ServiceKind.local ||
        target?.access != StartupAccess.direct) {
      return;
    }
    final epoch = _epoch;
    try {
      final local = await services.probe(ServiceProfile.local);
      if (epoch != _epoch ||
          services.current != null ||
          services.library.startupTarget != target) {
        local.gateway.close();
        return;
      }
      services.enter(local);
    } catch (_) {
      // Leave recovery to ServiceHome when the phone is visible.
    }
  }

  static AppStrings _language(AppPreferences? preferences) =>
      AppStrings.fromLocale(
        preferences?.language == AppLanguage.system
            ? basicLocaleListResolution(
                WidgetsBinding.instance.platformDispatcher.locales,
                AppStrings.supportedLocales,
              )
            : preferences?.language.locale,
      );

  void _languageChanged() {
    final strings = _language(_preferences);
    if (strings == _strings) return;
    _strings = strings;
    _trackLabel?.call(strings.carTrack);
    _resetCar = true;
    _changed();
  }

  @override
  void didChangeLocales(List<Locale>? locales) => _languageChanged();

  ValueChanged<String>? _notifyAndroid;
  ValueChanged<String>? _trackLabel;

  static void _notifyChildren(String parent) {
    // The stream override in audio_service 0.18 requires a direct RxDart dependency.
    // ignore: deprecated_member_use
    AudioServiceBackground.notifyChildrenChanged(parent).ignore();
  }

  void bindAndroid(
    AppPreferences preferences,
    ValueChanged<String> trackLabel, {
    ValueChanged<String> notify = _notifyChildren,
  }) {
    if (_notifyAndroid != null) return;
    _notifyAndroid = notify;
    _trackLabel = trackLabel;
    _observe(preferences);
    trackLabel(_strings.carTrack);
    _changed();
  }

  void unbindAndroid() {
    if (_notifyAndroid == null) return;
    _notifyAndroid = null;
    _trackLabel = null;
    _pending.clear();
    _unobserve();
  }

  void _observe(AppPreferences? preferences) {
    _preferences = preferences;
    _strings = _language(preferences);
    preferences?.addListener(_languageChanged);
    WidgetsBinding.instance.addObserver(this);
    services.library.addListener(_changed);
  }

  Future<void> _reloadCar() async {
    try {
      final reset = _resetCar;
      _resetCar = false;
      await _car.invokeMethod<void>('reload', {
        'reset': reset,
        'labels': {
          'title': _strings.appName,
          'loading': _strings.loadingAudio,
          'choose': _strings.carChooseLibrary,
          'empty': _strings.carEmpty,
          'error': _strings.carUnavailable,
          'done': _strings.done,
        },
      });
    } on MissingPluginException {
      unbindCarPlay();
    } on PlatformException {
      _resetCar = true;
      // A failed refresh must not disrupt the phone session.
    }
  }

  void unbindCarPlay() {
    if (!_carBound) return;
    _carBound = false;
    _resetCar = true;
    _car.setMethodCallHandler(null);
    _unobserve();
  }

  void _unobserve() {
    _refresh?.cancel();
    _refresh = null;
    services.library.removeListener(_changed);
    _preferences?.removeListener(_languageChanged);
    _preferences = null;
    WidgetsBinding.instance.removeObserver(this);
  }

  Future<void> bindCarPlay(
    StartOffline start, {
    AppPreferences? preferences,
    bool Function(Track)? started,
  }) async {
    if (_carBound) return;
    _carBound = true;
    _observe(preferences);
    _car.setMethodCallHandler((call) async {
      final id = call.arguments;
      if (id is! String) return false;
      try {
        if (call.method == 'children') {
          if (id != AudioService.browsableRootId && !_issued.containsKey(id)) {
            return const [];
          }
          return [
            for (final item in children(id))
              {
                'id': item.id,
                'title': item.title,
                'artist': item.artist,
                'playable': item.playable,
              },
          ];
        }
        if (call.method == 'play') {
          // PlaybackHandler can report a decoder failure without throwing.
          var accepted = false;
          final valid = await select(id, (songs, index) async {
            await start(songs, index);
            accepted = started?.call(songs[index]) ?? true;
          });
          return valid && accepted;
        }
      } catch (_) {
        // Never encode a resolver exception (which could contain a path).
      }
      return false;
    });
    await _reloadCar();
  }

  Future<bool> resumeOffline(
    Future<void> Function(List<Track>, int, Duration) play,
  ) async {
    final active = _active();
    if (active == null) return false;
    final db = services.library;
    final saved = active.profile.kind == ServiceKind.local
        ? db.bookmark
        : active.gateway.history?.resume.read();
    if (saved == null) return false;
    final songs = <Track>[];
    int? cursor;
    for (final (i, item) in saved.tracks.indexed) {
      final song = _offline(item.key, active);
      if (song == null) {
        if (i == saved.index) return false;
        continue;
      }
      if (i == saved.index) cursor = songs.length;
      songs.add(_Offline(song, _epoch));
    }
    if (cursor == null) return false;
    await play(List.unmodifiable(songs), cursor, saved.position);
    return true;
  }

  void bindQuick(
    StartOffline start,
    Future<void> Function() pause, {
    Future<void> Function(List<Track>, int, Duration)? resume,
  }) {
    _channel.setMethodCallHandler((call) async {
      if (call.arguments != null || _active() == null) return false;
      try {
        if (call.method == 'resume' && resume != null) {
          return await resumeOffline(resume);
        }
        if (call.method == 'pause') {
          await pause();
          return true;
        }
        return await quick(call.method, start);
      } catch (_) {
        return false;
      }
    });
  }
}

mixin AndroidCatalogHandler on BaseAudioHandler {
  // AudioService can deliver requests before AudioSession, history, and
  // the local session are ready. A failed startup resolves to null.
  FutureOr<AndroidCatalog?> androidCatalog;
  Future<void> start(List<Track> tracks, int index);

  // A browser can queue a selection before there is a track to pause.
  // Browsing is independent: only a newer playback intent supersedes it.
  int _selection = 0;
  void cancelPendingAndroidPlay() => ++_selection;

  Future<void> _select(String? Function(AndroidCatalog) findId) async {
    final request = ++_selection;
    final catalog = await androidCatalog;
    if (catalog == null || request != _selection) return;
    final id = findId(catalog);
    if (id != null) await catalog.select(id, start);
  }

  @override
  Future<List<MediaItem>> search(
    String query, [
    Map<String, dynamic>? extras,
  ]) async => (await androidCatalog)?.search(query) ?? const [];

  @override
  Future<void> playFromSearch(String query, [Map<String, dynamic>? extras]) =>
      _select((catalog) => catalog.search(query).firstOrNull?.id);

  @override
  Future<List<MediaItem>> getChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) async => (await androidCatalog)?.children(parentMediaId) ?? const [];
  @override
  Future<MediaItem?> getMediaItem(String mediaId) async =>
      (await androidCatalog)?.item(mediaId);
  @override
  Future<void> playFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) => _select((_) => mediaId);
}
