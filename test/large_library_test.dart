import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/library.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test(
    '10k local tracks: open and resolve ordered playlist',
    () {
      final home = Directory.systemTemp.createTempSync();
      addTearDown(() => home.deleteSync(recursive: true));
      Library.open(home).dispose();
      final db = sqlite3.open('${home.path}/library.sqlite');
      try {
        db.execute('''BEGIN;
 WITH RECURSIVE seq(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM seq WHERE n<10000)
 INSERT INTO tracks(id,title,artist) SELECT printf('%064x.mp3',n),'曲目'||n,'歌手'||(n%100) FROM seq;
 INSERT INTO playlists VALUES(1,'全部');
 INSERT INTO playlist_tracks SELECT 1,'local',id,rowid FROM tracks;
 COMMIT;''');
        for (final row in db.select('SELECT id FROM tracks')) {
          File('${home.path}/music/${row['id']}').createSync();
        }
      } finally {
        db.dispose();
      }
      final clock = Stopwatch()..start();
      final library = Library.open(home);
      addTearDown(library.dispose);
      final open = clock.elapsedMilliseconds;
      clock.reset();
      final tracks = library.playlistTracks(1);
      final read = clock.elapsedMilliseconds;
      expect(library.tracks, hasLength(10000));
      expect(tracks, hasLength(10000));
      expect(tracks.first.title, '曲目1');
      expect(tracks.last.title, '曲目10000');
      // ignore: avoid_print
      print('10k placeholders: open=${open}ms playlist=${read}ms');
    },
    timeout: const Timeout(Duration(minutes: 2)),
    skip: !const bool.fromEnvironment('OPENM_LARGE_LIBRARY'),
  );
}
