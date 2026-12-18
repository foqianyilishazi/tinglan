part of 'subsonic.dart';

/// A session owns the artist index and only the album pages already visited.
/// Song lists are intentionally fetched on demand, not once per album.
class SubsonicCatalog {
  SubsonicCatalog._(this._client);
  final SubsonicClient _client;
  List<SubsonicArtist>? _artists;
  final _byName = _AlbumPages();
  final _newest = _AlbumPages();
  Future<void>? _artistRequest;

  List<SubsonicArtist> get artists => _artists ?? const [];
  List<SubsonicAlbum> get albums => _byName.albums;
  bool get hasMore => _byName.hasMore;
  List<SubsonicAlbum> get newestAlbums => _newest.albums;
  bool get hasMoreNewest => _newest.hasMore;

  Future<void> loadArtists({bool refresh = false}) {
    if (_client._closed) throw const MusicError('音乐服务已断开');
    if (!refresh && _artists != null && _artistRequest == null) {
      return Future.value();
    }
    return _artistRequest ??= _client
        .artists()
        .then<void>((value) {
          _artists = value;
        })
        .whenComplete(() => _artistRequest = null);
  }

  Future<void> loadAlbums({
    bool refresh = false,
    bool next = false,
    bool newest = false,
  }) {
    if (_client._closed) throw const MusicError('音乐服务已断开');
    final pages = newest ? _newest : _byName;
    if (!refresh &&
        pages.request == null &&
        (!pages.hasMore || (!next && pages.offset != 0))) {
      return Future.value();
    }
    return pages.request ??= _client
        .albumPage(offset: refresh ? 0 : pages.offset, newest: newest)
        .then((page) {
          if (refresh) {
            pages.ids.clear();
            pages.albums.clear();
          }
          final before = pages.albums.length;
          pages.albums.addAll(page.albums.where((a) => pages.ids.add(a.id)));
          if (page.hasMore && pages.albums.length == before) {
            throw const MusicError('服务器重复返回同一页，请刷新专辑');
          }
          pages.offset = page.nextOffset;
          pages.hasMore = page.hasMore;
        })
        .whenComplete(() => pages.request = null);
  }
}

// Server order determines not just the displayed items but the next offset,
// overlap at page boundaries and which in-flight request can be reused.
class _AlbumPages {
  final albums = <SubsonicAlbum>[];
  final ids = <String>{};
  int offset = 0;
  bool hasMore = true;
  Future<void>? request;
}

typedef SubsonicArtist = ({
  String id,
  String name,
  String? coverArt,
  int? albumCount,
});
typedef SubsonicAlbum = ({
  String id,
  String name,
  String? artist,
  String? coverArt,
  int? songCount,
  int? year,
});

extension SubsonicBrowse on SubsonicClient {
  Future<({List<SubsonicAlbum> albums, int nextOffset, bool hasMore})>
  albumPage({int offset = 0, int limit = 100, bool newest = false}) async {
    if (offset < 0 || limit < 1 || limit > 500) {
      throw const MusicError('无效的专辑分页参数');
    }
    final response = await _api('getAlbumList2', {
      'type': newest ? 'newest' : 'alphabeticalByName',
      'size': '$limit',
      'offset': '$offset',
    });
    final rows = SubsonicClient._rows(response['albumList2'], 'album');
    return (
      albums: _parseAlbums(rows),
      nextOffset: offset + rows.length,
      hasMore: rows.length >= limit,
    );
  }

  // getArtists returns a complete grouped index; it has no offset/size.
  Future<List<SubsonicArtist>> artists() async {
    final response = await _api('getArtists');
    final indexes = SubsonicClient._rows(response['artists'], 'index');
    final result = <SubsonicArtist>[];
    final ids = <String>{};
    var hasEntries = false;
    for (final group in indexes) {
      final rows = SubsonicClient._rows(group, 'artist');
      if (rows.isNotEmpty) hasEntries = true;
      for (final row in rows.whereType<Map>()) {
        final id = _id(row['id']);
        final name = _text(row['name']);
        if (id == null || name == null || !ids.add(id)) continue;
        result.add((
          id: id,
          name: name,
          coverArt: _id(row['coverArt']),
          albumCount: _count(row['albumCount']),
        ));
      }
    }
    if (hasEntries && result.isEmpty) {
      throw const MusicError('服务器返回的艺术家列表格式不正确');
    }
    return result;
  }

  Future<Map> _detail(String method, String field, String id) async {
    final key = _id(id);
    if (key == null) throw const MusicError('无效的曲库编号');
    final data = (await _api(method, {'id': key}))[field];
    if (data is! Map || _id(data['id']) != key) {
      throw const MusicError('服务器未返回对应的曲库详情');
    }
    return data;
  }

  Future<List<SubsonicAlbum>> artistAlbums(String id) async {
    final artist = await _detail('getArtist', 'artist', id);
    final albums = _parseAlbums(SubsonicClient._rows(artist, 'album'));
    if (albums.isEmpty && (_count(artist['albumCount']) ?? 0) > 0) {
      throw const MusicError('未获取到艺术家的专辑，请检查访问权限');
    }
    return albums;
  }

  Future<List<Track>> albumSongs(String id) async {
    final album = await _detail('getAlbum', 'album', id);
    final rows = SubsonicClient._rows(album, 'song');
    final songs = SubsonicClient._songs(rows, scope);
    if (songs.isEmpty && (_count(album['songCount']) ?? 0) > 0) {
      throw const MusicError('未获取到专辑歌曲，请检查访问权限');
    }
    return songs;
  }

  static int? _count(Object? value) {
    final number = int.tryParse('$value');
    return number != null && number >= 0 ? number : null;
  }

  static List<SubsonicAlbum> _parseAlbums(List rows) {
    final result = <SubsonicAlbum>[];
    final ids = <String>{};
    for (final row in rows.whereType<Map>()) {
      final id = _id(row['id']);
      final name =
          _text(row['name']) ?? _text(row['title']) ?? _text(row['album']);
      if (id == null || name == null || !ids.add(id)) continue;
      final year = _count(row['year']);
      result.add((
        id: id,
        name: name,
        artist: _text(row['displayArtist']) ?? _text(row['artist']),
        coverArt: _id(row['coverArt']),
        songCount: _count(row['songCount']),
        year: year == 0 ? null : year,
      ));
    }
    if (rows.isNotEmpty && result.isEmpty) {
      throw const MusicError('服务器返回的专辑列表格式不正确');
    }
    return result;
  }
}
