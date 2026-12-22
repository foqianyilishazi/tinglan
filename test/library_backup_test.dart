import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/library.dart';
import 'package:openm/core/track.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory home, target;
  late Library source, dest;
  late File backup;
  final audio = List<int>.generate(300000, (i) => i % 256);
  final id = '${sha256.convert(audio)}.wav';
  setUp(() async {
    home = Directory.systemTemp.createTempSync();
    target = home.createTempSync();
    Library.open(home).dispose();
    File('${home.path}/music/$id').writeAsBytesSync(audio);
    final db = sqlite3.open('${home.path}/library.sqlite');
    db.execute('''INSERT INTO tracks VALUES('$id','听澜','artist',NULL,500,1,123);
 INSERT INTO playlists VALUES(9,'喜欢'); INSERT INTO playlist_tracks VALUES(9,'local','$id',1);
 INSERT INTO settings VALUES('access.private','SECRET'),('pref.password','SECRET'),('pref.language','en');
 INSERT INTO lyrics VALUES('local','$id','lyrics');''');
    db.dispose();
    source = Library.open(home);
    dest = Library.open(target);
    backup = File('${home.path}/backup.tinglan');
    await source.exportBackup(backup);
  });
  tearDown(() {
    source.dispose();
    dest.dispose();
    home.deleteSync(recursive: true);
  });
  test(
    'portable restore excludes credentials and refuses duplicate import',
    () async {
      expect(
        latin1.decode(backup.readAsBytesSync()),
        isNot(contains('SECRET')),
      );
      expect(await dest.restoreBackup(backup), 1);
      dest.dispose();
      dest = Library.open(target);
      expect(dest.favorite(dest.tracks.single), isTrue);
      expect(dest.playlistTracks(9).single.id, id);
      expect(dest.readPreference('language'), 'en');
      expect(dest.recent?.id, id);
      expect(File('${target.path}/music/$id').readAsBytesSync(), audio);
      await expectLater(dest.restoreBackup(backup), throwsA(isA<MusicError>()));
    },
  );
  test('manifest and audio tampering leave no files', () async {
    final data = backup.readAsBytesSync();
    for (final i in [42, data.length - 1]) {
      data[i] ^= 1;
      backup.writeAsBytesSync(data);
      data[i] ^= 1;
      await expectLater(dest.restoreBackup(backup), throwsFormatException);
      expect(dest.tracks, isEmpty);
      expect(Directory('${target.path}/music').listSync(), isEmpty);
    }
  });
  test('existing file forces transaction rollback', () async {
    final prior = File('${target.path}/music/$id')..writeAsStringSync('prior');
    await expectLater(dest.restoreBackup(backup), throwsFormatException);
    expect(dest.playlists, isEmpty);
    expect(dest.readPreference('language'), isNull);
    expect(prior.readAsStringSync(), 'prior');
  });
}
