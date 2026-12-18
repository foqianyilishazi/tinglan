import 'music_server.dart';
import 'track.dart';

/// One query in one connection. The library can keep its pages across tab
/// changes; an edited search uses a new instance, never the previous results.
class SongPages {
  SongPages(LibraryServer client, {String query = ''})
    : this.fromReader(
        (offset) => client.songPage(query: query, offset: offset),
        query: query,
      );
  SongPages.fromReader(this._reader, {this.query = ''});
  final Future<({List<Track> songs, int nextOffset, bool hasMore})> Function(
    int offset,
  )
  _reader;
  final String query;
  final songs = <Track>[];
  final _ids = <String>{};
  int _offset = 0;
  bool hasMore = true;
  String? error;
  bool refreshFailed = false;
  Future<void>? _pending;
  bool get loading => _pending != null;

  /// Playback may outlive this page or the current search. Give it an
  /// independent cursor without fetching the entire library before play.
  SongPages continuation() => SongPages.fromReader(_reader, query: query)
    .._ids.addAll(_ids)
    .._offset = _offset
    ..hasMore = hasMore;

  Future<List<Track>> takeNext() async {
    await load();
    if (error case final String message) throw MusicError(message);
    if (songs.isEmpty && hasMore) {
      throw const MusicError('本页没有可播放的歌曲，请重试下一页');
    }
    final batch = List<Track>.of(songs);
    songs.clear();
    return batch;
  }

  Future<void> load({bool refresh = false}) {
    if (!refresh && !hasMore) return Future.value();
    return _pending ??= _read(refresh).whenComplete(() => _pending = null);
  }

  Future<void> _read(bool refresh) async {
    error = null;
    refreshFailed = false;
    final offset = refresh ? 0 : _offset;
    try {
      final page = await _reader(offset);
      // Some older servers ignore songOffset. Never keep requesting an
      // identical page or pass a partial queue off as a complete library.
      if (page.hasMore &&
          (page.nextOffset <= offset ||
              (offset > 0 &&
                  page.songs.isNotEmpty &&
                  page.songs.every((t) => _ids.contains(t.id))))) {
        throw const MusicError('服务器重复返回同一页，请刷新曲库后重试');
      }
      if (refresh) {
        songs.clear();
        _ids.clear();
      }
      songs.addAll(page.songs.where((song) => _ids.add(song.id)));
      _offset = page.nextOffset;
      hasMore = page.hasMore;
    } on MusicError catch (e) {
      error = e.message;
    } catch (_) {
      error = '歌曲加载失败，请重试';
    }
    refreshFailed = refresh && error != null;
  }
}
