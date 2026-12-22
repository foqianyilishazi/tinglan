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
  test(
    'read-only verification checks media and reports missing local tracks',
    () async {
      var notifications = 0;
      source.addListener(() => notifications++);
      final report = await source.verifyBackup(backup);
      expect(report.songs, 1);
      expect(report.audioBytes, audio.length);
      expect(report.favorites, 1);
      expect(report.playlists, 1);
      expect(report.missingSongs, 0);
      expect(report.canRestore, isFalse);
      final older = File('${home.path}/older.tinglan');
      await dest.exportBackup(older);
      expect((await source.verifyBackup(older)).missingSongs, 1);
      expect(notifications, 0);
      expect(source.tracks.single.id, id);
      expect(Directory('${home.path}/music').listSync(), hasLength(1));
    },
  );
  test(
    'restore requires the reviewed manifest and checks the bytes again',
    () async {
      final report = await dest.verifyBackup(backup);
      expect(report.canRestore, isTrue);
      final other = File('${home.path}/other.tinglan');
      await dest.exportBackup(other);
      await expectLater(
        dest.restoreBackup(other, expectedDigest: report.manifestDigest),
        throwsA(isA<MusicError>()),
      );
      expect(dest.tracks, isEmpty);
      expect(
        await dest.restoreBackup(backup, expectedDigest: report.manifestDigest),
        1,
      );
    },
  );
  test('reject truncated and extended files before restoration', () async {
    final bytes = backup.readAsBytesSync();
    for (final data in [
      bytes.sublist(0, 39),
      bytes.sublist(0, bytes.length - 1),
      [...bytes, 1],
    ]) {
      backup.writeAsBytesSync(data);
      await expectLater(dest.verifyBackup(backup), throwsFormatException);
    }
    expect(Directory('${target.path}/music').listSync(), isEmpty);
  });
  test('manifest and audio tampering leave no files', () async {
    final data = backup.readAsBytesSync();
    for (final i in [42, data.length - 1]) {
      data[i] ^= 1;
      backup.writeAsBytesSync(data);
      data[i] ^= 1;
      await expectLater(dest.verifyBackup(backup), throwsFormatException);
      await expectLater(dest.restoreBackup(backup), throwsFormatException);
      expect(dest.tracks, isEmpty);
      expect(Directory('${target.path}/music').listSync(), isEmpty);
    }
  });
  test(
    'retry after interrupted restore reuses verified orphan audio',
    () async {
      final orphan = File('${target.path}/music/$id')..writeAsBytesSync(audio);
      orphan.setLastModifiedSync(DateTime.utc(2020));
      final original = orphan.lastModifiedSync();
      dest.dispose();
      dest = Library.open(target);
      final report = await dest.verifyBackup(backup);
      expect(report.canRestore, isTrue);
      expect(
        await dest.restoreBackup(backup, expectedDigest: report.manifestDigest),
        1,
      );
      expect(orphan.lastModifiedSync(), original);
      expect(dest.playlistTracks(9).single.id, id);
      expect(dest.favorite(dest.tracks.single), isTrue);
    },
  );
  test('partial restore counts both reused and newly written audio', () async {
    final extra = [1, 3, 5];
    final extraId = '${sha256.convert(extra)}.wav';
    File('${home.path}/music/$extraId').writeAsBytesSync(extra);
    final db = sqlite3.open('${home.path}/library.sqlite');
    db.execute("INSERT INTO tracks(id,title,artist) VALUES(?, 'B', 'test')", [
      extraId,
    ]);
    db.dispose();
    backup = File('${home.path}/partial.tinglan');
    await source.exportBackup(backup);
    File('${target.path}/music/$id').writeAsBytesSync(audio);
    expect(await dest.restoreBackup(backup), 2);
    expect(dest.tracks, hasLength(2));
    expect(File('${target.path}/music/$extraId').readAsBytesSync(), extra);
  });
  test('orphan cannot mask damaged backup audio', () async {
    final prior = File('${target.path}/music/$id')..writeAsBytesSync(audio);
    final bytes = backup.readAsBytesSync();
    bytes[bytes.length - 1] ^= 1;
    backup.writeAsBytesSync(bytes);
    await expectLater(dest.restoreBackup(backup), throwsFormatException);
    expect(dest.tracks, isEmpty);
    expect(prior.readAsBytesSync(), audio);
  });
  test('same size but wrong content is never reused', () async {
    final wrong = List<int>.filled(audio.length, 1);
    final prior = File('${target.path}/music/$id')..writeAsBytesSync(wrong);
    await expectLater(dest.restoreBackup(backup), throwsFormatException);
    expect(prior.readAsBytesSync(), wrong);
    expect(dest.tracks, isEmpty);
  });
  test('matching audio behind a symlink is refused', () async {
    final link = Link('${target.path}/music/$id')
      ..createSync('${home.path}/music/$id');
    await expectLater(dest.restoreBackup(backup), throwsFormatException);
    expect(link.existsSync(), isTrue);
    expect(dest.tracks, isEmpty);
  }, skip: Platform.isWindows);
  test('existing file forces transaction rollback', () async {
    final prior = File('${target.path}/music/$id')..writeAsStringSync('prior');
    await expectLater(dest.restoreBackup(backup), throwsFormatException);
    expect(dest.playlists, isEmpty);
    expect(dest.readPreference('language'), isNull);
    expect(prior.readAsStringSync(), 'prior');
  });
}
