part of 'subsonic.dart';

typedef SubsonicCatalog = ServerCatalog;
typedef SubsonicArtist = ServerArtist;
typedef SubsonicAlbum = ServerAlbum;

Future<ServerAlbumPage> _subsonicAlbumPage(
  SubsonicClient client, {
  int offset = 0,
  int limit = 100,
  bool newest = false,
}) async {
  if (offset < 0 || limit < 1 || limit > 500) {
    throw const MusicError('无效的专辑分页参数');
  }
  final response = await client._api('getAlbumList2', {
    'type': newest ? 'newest' : 'alphabeticalByName',
    'size': '$limit',
    'offset': '$offset',
  });
  final rows = SubsonicClient._rows(response['albumList2'], 'album');
  return (
    albums: _parseSubsonicAlbums(rows),
    nextOffset: offset + rows.length,
    hasMore: rows.length >= limit,
  );
}

// getArtists returns a complete grouped index; it has no offset/size.
Future<List<ServerArtist>> _subsonicArtists(SubsonicClient client) async {
  final response = await client._api('getArtists');
  final indexes = SubsonicClient._rows(response['artists'], 'index');
  final result = <ServerArtist>[];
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
        albumCount: _subsonicCount(row['albumCount']),
      ));
    }
  }
  if (hasEntries && result.isEmpty) {
    throw const MusicError('服务器返回的艺术家列表格式不正确');
  }
  return result;
}

Future<Map> _subsonicDetail(
  SubsonicClient client,
  String method,
  String field,
  String id,
) async {
  final key = _id(id);
  if (key == null) throw const MusicError('无效的曲库编号');
  final data = (await client._api(method, {'id': key}))[field];
  if (data is! Map || _id(data['id']) != key) {
    throw const MusicError('服务器未返回对应的曲库详情');
  }
  return data;
}

Future<List<ServerAlbum>> _subsonicArtistAlbums(
  SubsonicClient client,
  String id,
) async {
  final artist = await _subsonicDetail(client, 'getArtist', 'artist', id);
  final albums = _parseSubsonicAlbums(SubsonicClient._rows(artist, 'album'));
  if (albums.isEmpty && (_subsonicCount(artist['albumCount']) ?? 0) > 0) {
    throw const MusicError('未获取到艺术家的专辑，请检查访问权限');
  }
  return albums;
}

Future<List<Track>> _subsonicAlbumSongs(
  SubsonicClient client,
  String id,
) async {
  final album = await _subsonicDetail(client, 'getAlbum', 'album', id);
  final rows = SubsonicClient._rows(album, 'song');
  final songs = SubsonicClient._songs(rows, client.scope);
  if (songs.isEmpty && (_subsonicCount(album['songCount']) ?? 0) > 0) {
    throw const MusicError('未获取到专辑歌曲，请检查访问权限');
  }
  return songs;
}

int? _subsonicCount(Object? value) {
  final number = int.tryParse('$value');
  return number != null && number >= 0 ? number : null;
}

List<ServerAlbum> _parseSubsonicAlbums(List rows) {
  final result = <ServerAlbum>[];
  final ids = <String>{};
  for (final row in rows.whereType<Map>()) {
    final id = _id(row['id']);
    final name =
        _text(row['name']) ?? _text(row['title']) ?? _text(row['album']);
    if (id == null || name == null || !ids.add(id)) continue;
    final year = _subsonicCount(row['year']);
    result.add((
      id: id,
      name: name,
      artist: _text(row['displayArtist']) ?? _text(row['artist']),
      coverArt: _id(row['coverArt']),
      songCount: _subsonicCount(row['songCount']),
      year: year == 0 ? null : year,
    ));
  }
  if (rows.isNotEmpty && result.isEmpty) {
    throw const MusicError('服务器返回的专辑列表格式不正确');
  }
  return result;
}
