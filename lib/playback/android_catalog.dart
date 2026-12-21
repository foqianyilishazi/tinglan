import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';

import '../core/connections.dart';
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

/// Use for the Android session queue too: source IDs can contain server paths.
MediaItem androidQueueItem(Track track, {String? id}) => MediaItem(
  id: id ?? _token(),
  title: _text(track.title, '歌曲'),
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

class AndroidCatalog {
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
    if (!Platform.isAndroid) return;
    _pending.addAll([AudioService.browsableRootId, AudioService.recentRootId]);
    for (final entry in _ids.entries) {
      if (entry.key.$1 == 'root' || entry.key.$1 == 'lists') {
        _pending.add(entry.value);
      }
    }
    _refresh ??= Timer(const Duration(milliseconds: 250), () {
      _refresh = null;
      for (final parent in _pending) {
        unawaited(
          // audio_service 0.18's stream override needs a direct RxDart dependency.
          // ignore: deprecated_member_use
          AudioServiceBackground.notifyChildrenChanged(
            parent,
          ).catchError((_) {}),
        );
      }
      _pending.clear();
    });
  }

  static const _sections = {
    'recent': '最近',
    'favorites': '收藏',
    'lists': '歌单',
    'offline': '离线',
  };
  static const _limit = 100;
  static const _channel = MethodChannel('app.openm.openm/quick');

  void invalidate() {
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
          folder('lists', '${list.id}', _text(list.name, '歌单')),
      ];
    }
    return [
      for (final song in _songs(parent, active))
        androidQueueItem(song, id: _issue(parent, song.key)),
    ];
  }

  List<MediaItem> search(String query) {
    if (query.length > 120 || query.trim().isEmpty || _active() == null) {
      return const [];
    }
    final needle = query.trim().toLowerCase();
    return children(_issue('root', 'offline'))
        .where(
          (item) => [
            item.title,
            item.artist,
            item.album,
          ].any((value) => value?.toLowerCase().contains(needle) == true),
        )
        .toList();
  }

  MediaItem? item(String id) {
    if (_active() == null) return null;
    final entry = _issued[id];
    if (entry == null) return null;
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
    final index = key == null ? 0 : songs.indexWhere((s) => s.key == key);
    if (index < 0 || songs.isEmpty) return false;
    await start(List<Track>.unmodifiable(songs), index);
    return true;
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

  Future<void> _reloadCar() async {
    try {
      await _car.invokeMethod<void>('reload');
    } on MissingPluginException {
      // The standard iOS build does not register a CarPlay data source.
      _carBound = false;
      _car.setMethodCallHandler(null);
      services.library.removeListener(_changed);
    } on PlatformException {
      // A failed refresh must not disrupt the phone session.
    }
  }

  Future<void> bindCarPlay(StartOffline start) async {
    if (_carBound) return;
    _carBound = true;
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
        if (call.method == 'play') return await select(id, start);
      } catch (_) {
        // Never encode a resolver exception (which could contain a path).
      }
      return false;
    });
    services.library.addListener(_changed);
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
      final song = db.find(item.key);
      if (song == null ||
          !_available(song, active) ||
          !db.hasOfflineCopy(song)) {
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
  AndroidCatalog? androidCatalog;
  Future<void> start(List<Track> tracks, int index);

  void attachCatalog(AndroidCatalog catalog) {
    androidCatalog = catalog;
    catalog.services.library.addListener(catalog._changed);
    catalog._changed();
    catalog.bindQuick(start, pause);
  }

  @override
  Future<List<MediaItem>> search(
    String query, [
    Map<String, dynamic>? extras,
  ]) async => androidCatalog?.search(query) ?? const [];

  @override
  Future<void> playFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    final match = androidCatalog?.search(query).firstOrNull;
    if (match != null) await playFromMediaId(match.id);
  }

  @override
  Future<List<MediaItem>> getChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) async => androidCatalog?.children(parentMediaId) ?? const [];
  @override
  Future<MediaItem?> getMediaItem(String mediaId) async =>
      androidCatalog?.item(mediaId);
  @override
  Future<void> playFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) async {
    await androidCatalog?.select(mediaId, start);
  }
}
