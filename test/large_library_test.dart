import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/library.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  for (final count in [10000, 100000]) {
    final enabled = count == 10000
        ? const bool.fromEnvironment('OPENM_LARGE_LIBRARY')
        : const bool.fromEnvironment('OPENM_LIBRARY_100K');
    test(
      '$count local tracks: open and resolve ordered playlist',
      () {
        final home = Directory.systemTemp.createTempSync();
        addTearDown(() => home.deleteSync(recursive: true));
        Library.open(home).dispose();
        final db = sqlite3.open('${home.path}/library.sqlite');
        try {
          db.execute('''BEGIN;
 WITH RECURSIVE seq(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM seq WHERE n<$count)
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
        expect(library.tracks, hasLength(count));
        expect(tracks, hasLength(count));
        for (var i = 0; i < count; i++) {
          if (tracks[i].title != '曲目${i + 1}') {
            fail('Unexpected track at index $i: ${tracks[i].title}');
          }
        }
        // ignore: avoid_print
        print('$count placeholders: open=${open}ms playlist=${read}ms');
      },
      timeout: const Timeout(Duration(minutes: 5)),
      skip: !enabled,
    );
  }
}
