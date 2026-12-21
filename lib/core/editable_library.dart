import 'package:flutter/foundation.dart' show ValueNotifier, protected;

import 'music_server.dart';
import 'track.dart';

typedef PlaylistAccess = ({ServerPlaylist list, bool editable});

/// Shared session state. Protocol adapters perform a single write per action;
/// a lost reply must not result in an automatic second add/delete.
abstract class EditableLibrary extends LibraryServer
    implements CatalogServer, StarredServer, WritablePlaylistServer {
  @override
  late final ServerCatalog catalog = ServerCatalog(this);
  @override
  bool get catalogAvailable => true;
  @override
  bool get canEditPlaylists => true;
  @override
  bool get canCreatePlaylist => true;
  @override
  bool get requiresPlaylistSong => false;
  @override
  bool get starsAvailable => true;
  @override
  String? get ratingNotice => null;

  @override
  final ValueNotifier<int> starsRevision = ValueNotifier(0);
  @override
  final ValueNotifier<int> playlistsRevision = ValueNotifier(0);
  final _stars = <String, bool>{};
  final _writes = <String>{};
  bool _allStarsKnown = false;
  int _starsRequest = 0;
  int _listsRequest = 0;
  final _issued = Expando<bool>();
  final _editable = <String>{};
  bool _closed = false;

  @override
  bool get closed => _closed;

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _stars.clear();
    _editable.clear();
    _writes.clear();
    starsRevision.dispose();
    playlistsRevision.dispose();
  }

  void _checkOpen() {
    if (closed) throw const MusicError('音乐服务已断开');
  }

  Future<void> _write(
    String key,
    ValueNotifier<int> revision,
    Future<void> Function() action,
  ) async {
    _checkOpen();
    if (!_writes.add(key)) throw const MusicError('正在保存上一次修改，请稍候');
    try {
      await action();
      _checkOpen();
      revision.value++;
    } finally {
      _writes.remove(key);
    }
  }

  @override
  bool isStarred(Track song) =>
      !closed &&
      starsAvailable &&
      owns(song) &&
      (_stars[song.id] ?? (!_allStarsKnown && song.starred));

  @override
  Future<List<Track>> starredSongs() async {
    _checkOpen();
    if (!starsAvailable) throw const MusicError('当前服务不支持服务器收藏');
    final request = ++_starsRequest;
    final revision = starsRevision.value;
    final songs = await readStars();
    _checkOpen();
    if (request == _starsRequest && revision == starsRevision.value) {
      _stars
        ..clear()
        ..addEntries(songs.map((song) => MapEntry(song.id, true)));
      _allStarsKnown = true;
    }
    return songs;
  }

  String _songId(Track song) {
    if (!owns(song)) throw const MusicError('请先连接这首歌所属的音乐服务器');
    return song.id.substring(accountScope.length + 1);
  }

  @override
  Future<void> setStarred(Track song, bool value) =>
      _write('song:${song.id}', starsRevision, () async {
        if (!starsAvailable) throw const MusicError('当前服务不支持服务器收藏');
        await writeStar(_songId(song), value);
        if (!closed) _stars[song.id] = value;
      });

  @override
  Future<List<ServerPlaylist>> playlists() async {
    _checkOpen();
    if (!playlistsAvailable) return const [];
    final request = ++_listsRequest;
    final revision = playlistsRevision.value;
    final rows = await readPlaylists();
    _checkOpen();
    if (request == _listsRequest && revision == playlistsRevision.value) {
      _editable.clear();
      for (final row in rows) {
        if (row.editable) {
          _issued[row.list] = true;
          _editable.add(row.list.id);
        }
      }
    }
    return [for (final row in rows) row.list];
  }

  @override
  bool canEdit(ServerPlaylist list) =>
      !closed &&
      playlistsAvailable &&
      canEditPlaylists &&
      _issued[list] == true &&
      _editable.contains(list.id);

  @override
  Future<void> createPlaylist(String name, {Track? song}) =>
      _write('create', playlistsRevision, () async {
        if (!playlistsAvailable || !canCreatePlaylist) {
          throw notWritableServerPlaylist;
        }
        if (requiresPlaylistSong && song == null) {
          throw const MusicError('请从歌曲菜单创建服务器播放列表');
        }
        await createList(
          validateServerPlaylistName(name),
          song == null ? null : _songId(song),
        );
      });

  Future<void> _edit(ServerPlaylist list, Future<void> Function() action) =>
      _write('playlist:${list.id}', playlistsRevision, () async {
        if (!canEdit(list)) throw notWritableServerPlaylist;
        await action();
      });

  @override
  Future<void> renamePlaylist(ServerPlaylist list, String name) =>
      _edit(list, () => renameList(list, validateServerPlaylistName(name)));

  @override
  Future<void> deletePlaylist(ServerPlaylist list) => _edit(list, () async {
    await deleteList(list);
    _editable.remove(list.id);
  });

  @override
  Future<void> addToPlaylist(ServerPlaylist list, Track song) =>
      _edit(list, () => appendSong(list, _songId(song)));

  // Compare the complete unsorted snapshot, not just the song ID (repeats
  // are legal). This is not an atomic compare-and-swap on the server.
  @override
  Future<void> removeFromPlaylist(
    ServerPlaylist list,
    List<Track> original,
    int index,
  ) => _edit(list, () async {
    if (index < 0 || index >= original.length || !owns(original[index])) {
      throw const MusicError('请选择此播放列表中的歌曲');
    }
    final snapshot = List<Track>.of(original);
    final fresh = await readForRemoval(list);
    _checkOpen();
    if (!canEdit(list)) throw notWritableServerPlaylist;
    const stale = MusicError('服务器播放列表已变化，请刷新后重新选择');
    if (snapshot.length != fresh.length) throw stale;
    for (var i = 0; i < fresh.length; i++) {
      final a = snapshot[i];
      final b = fresh[i];
      if (a.key != b.key ||
          a.playlistIndex != b.playlistIndex ||
          a.playlistEntryId != b.playlistEntryId ||
          a.playlistAddedAt != b.playlistAddedAt) {
        throw stale;
      }
    }
    await removeEntry(list, fresh[index]);
  });

  @protected
  Future<List<Track>> readStars();
  @protected
  Future<void> writeStar(String id, bool value);
  @protected
  Future<List<PlaylistAccess>> readPlaylists();
  @protected
  Future<void> createList(String name, String? songId);
  @protected
  Future<void> renameList(ServerPlaylist list, String name);
  @protected
  Future<void> deleteList(ServerPlaylist list);
  @protected
  Future<void> appendSong(ServerPlaylist list, String songId);
  @protected
  Future<List<Track>> readForRemoval(ServerPlaylist list) =>
      playlistSongs(list.id);
  @protected
  Future<void> removeEntry(ServerPlaylist list, Track entry);
}
