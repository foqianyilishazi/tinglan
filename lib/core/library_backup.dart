part of 'library.dart';

// Fixed projection and parameterized inserts. Never open a supplied database.
const _prefs = {
  'pref.language',
  'pref.themeMode',
  'pref.themePreset',
  'pref.backgroundColor',
  'pref.dynamicPlayerBackdrop',
  'pref.lyricFontScale',
  'pref.defaultRepeatMode',
  'pref.preferImmersiveLyrics',
};
const _tables = <String, ({String columns, String filter, String types})>{
  'tracks': (
    columns: 'id,title,artist,album,durationMs,favorite,played',
    filter: 'ORDER BY rowid',
    types: 'sssSInn',
  ),
  'playlists': (columns: 'id,name', filter: '', types: 'ns'),
  'playlist_tracks': (
    columns: 'playlistId,source,trackId,position',
    filter: "WHERE source='local'",
    types: 'nssn',
  ),
  'track_numbers': (
    columns: 'source,id,trackNumber,discNumber',
    filter: "WHERE source='local'",
    types: 'ssII',
  ),
  'lyrics': (
    columns: 'source,id,raw',
    filter: "WHERE source='local' AND id IN (SELECT id FROM tracks)",
    types: 'sss',
  ),
  'recent_plays': (
    columns: 'trackKey',
    filter: "WHERE trackKey GLOB 'local:*' ORDER BY position",
    types: 's',
  ),
  'play_counts': (
    columns: 'scope,trackKey,day,plays,lastPlay',
    filter: "WHERE scope='' AND trackKey GLOB 'local:*'",
    types: 'ssnnn',
  ),
  'settings': (
    columns: 'name,value',
    filter: "WHERE name GLOB 'pref.*'",
    types: 'ss',
  ),
};
const _maxManifest = 32 * 1024 * 1024;
typedef _Rows = Map<String, List<List<Object?>>>;
void _require(bool ok) {
  if (!ok) throw const FormatException('备份损坏或版本不兼容');
}

typedef BackupReport = ({
  int songs,
  int playlists,
  int favorites,
  int audioBytes,
  int missingSongs,
  bool canRestore,
  String manifestDigest,
});

extension LibraryBackup on Library {
  /// Check the selected export without extracting media or changing this library.
  Future<BackupReport> verifyBackup(File input) async {
    final summary = await _inspectBackup(input);
    final local = _db.select('SELECT id FROM tracks');
    return (
      songs: summary.ids.length,
      playlists: summary.playlists,
      favorites: summary.favorites,
      audioBytes: summary.audioBytes,
      missingSongs: local.where((r) => !summary.ids.contains(r['id'])).length,
      canRestore:
          !_importing &&
          local.isEmpty &&
          _db.select('SELECT 1 FROM playlists LIMIT 1').isEmpty,
      manifestDigest: summary.digest,
    );
  }

  Future<void> exportBackup(File output) async {
    if (_importing) throw const MusicError('请等待导入完成');
    final rows = <String, List<List<Object?>>>{};
    for (final entry in _tables.entries) {
      final spec = entry.value;
      rows[entry.key] = [
        for (final row in _db.select(
          'SELECT ${spec.columns} FROM ${entry.key} ${spec.filter}',
        ))
          if (entry.key != 'settings' || _prefs.contains(row['name']))
            row.values.toList(),
      ];
    }
    await _pack(rows, _media, output);
  }

  void _checkEmpty() {
    if (_importing ||
        _db
            .select(
              'SELECT 1 FROM tracks UNION ALL SELECT 1 FROM playlists LIMIT 1',
            )
            .isNotEmpty) {
      throw const MusicError('请在没有本地歌曲和歌单、且未导入音乐时恢复');
    }
  }

  Future<int> restoreBackup(File input, {String? expectedDigest}) async {
    _checkEmpty();
    final stage = await _media.createTemp('restore-');
    try {
      final backup = await _readBackup(
        input,
        stage: stage,
        expectedDigest: expectedDigest,
      );
      final rows = backup.rows;
      _checkEmpty();
      final moved = <File>[];
      _db.execute('BEGIN IMMEDIATE');
      try {
        for (final entry in _tables.entries) {
          final spec = entry.value;
          final marks = List.filled(spec.types.length, '?').join(',');
          final insert = _db.prepare(
            'INSERT ${entry.key == 'settings' ? 'OR REPLACE' : ''} INTO ${entry.key}(${spec.columns}) VALUES($marks)',
          );
          try {
            for (final row in rows[entry.key]!) {
              insert.execute(row);
            }
          } finally {
            insert.dispose();
          }
        }
        for (final row in rows['tracks']!) {
          final id = row.first as String;
          final dest = _file(_media, id);
          final verified = backup.reused[id];
          if (verified != null) {
            _require(_mediaStamp(dest) == verified);
            continue;
          }
          _require(
            FileSystemEntity.typeSync(dest.path, followLinks: false) ==
                FileSystemEntityType.notFound,
          );
          moved.add(_file(stage, id).renameSync(dest.path));
        }
        _reload();
        _db.execute('COMMIT');
      } catch (_) {
        _db.execute('ROLLBACK');
        for (final file in moved) {
          file.deleteSync();
        }
        _reload();
        rethrow;
      }
      _backupRestored();
      return rows['tracks']!.length;
    } finally {
      await stage.delete(recursive: true);
    }
  }
}

void _validate(_Rows rows) {
  final ids = <String>{};
  final playlists = <Object?>{};
  for (final entry in _tables.entries) {
    final types = entry.value.types;
    final keys = <Object?>{};
    for (final row in rows[entry.key]!) {
      _require(row.length == types.length);
      for (var i = 0; i < types.length; i++) {
        final v = row[i];
        _require(switch (types[i]) {
          's' => v is String,
          'S' => v == null || v is String,
          'I' => v == null || v is int,
          _ => v is int && v >= 0,
        });
      }
      final primaryKey = switch (entry.key) {
        'playlist_tracks' => (row[0], row[2]),
        'play_counts' => (row[1], row[2]),
        'lyrics' || 'track_numbers' => row[1],
        _ => row.first,
      };
      _require(keys.add(primaryKey));
      switch (entry.key) {
        case 'tracks':
          final id = row.first as String;
          _require(
            _validMediaId(id) &&
                ids.add(id) &&
                audioExtensions.contains(id.split('.').last) &&
                (row[5] == 0 || row[5] == 1),
          );
        case 'playlists':
          playlists.add(row.first);
        case 'settings':
          _require(_prefs.contains(row.first));
        case 'playlist_tracks':
          _require(
            playlists.contains(row.first) &&
                row[1] == 'local' &&
                ids.contains(row[2]),
          );
        case 'lyrics':
        case 'track_numbers':
          _require(row.first == 'local' && ids.contains(row[1]));
        case 'recent_plays':
        case 'play_counts':
          final key = row[entry.key == 'recent_plays' ? 0 : 1] as String;
          _require(
            (row.length == 1 || row.first == '') &&
                key.startsWith('local:') &&
                ids.contains(key.substring(6)),
          );
      }
    }
  }
}

// TL01 | big-endian manifest size | manifest SHA-256 | JSON | raw audio.
Future<void> _pack(_Rows rows, Directory media, File output) =>
    Isolate.run(() async {
      _validate(rows);
      final sizes = <int>[];
      for (final row in rows['tracks']!) {
        final file = _file(media, row.first as String);
        _require(
          FileSystemEntity.typeSync(file.path, followLinks: false) ==
              FileSystemEntityType.file,
        );
        sizes.add(file.lengthSync());
      }
      final data = utf8.encode(jsonEncode({'rows': rows, 'sizes': sizes}));
      _require(data.length <= _maxManifest);
      await output.create(exclusive: true);
      final out = await output.open(mode: FileMode.write);
      try {
        await out.writeFrom([
          ...ascii.encode('TL01'),
          ...(ByteData(4)..setUint32(0, data.length)).buffer.asUint8List(),
          ...sha256.convert(data).bytes,
        ]);
        await out.writeFrom(data);
        for (final row in rows['tracks']!) {
          final id = row.first as String;
          final digest = await sha256
              .bind(
                _file(media, id).openRead().asyncMap((chunk) async {
                  await out.writeFrom(chunk);
                  return chunk;
                }),
              )
              .first;
          _require(id.startsWith('$digest.'));
        }
        await out.flush();
      } finally {
        await out.close();
      }
    });

Future<
  ({
    Set<String> ids,
    int favorites,
    int playlists,
    int audioBytes,
    String digest,
  })
>
_inspectBackup(File input) async {
  final data = await _readBackup(input);
  final songs = data.rows['tracks']!;
  return (
    ids: {for (final song in songs) song.first as String},
    favorites: songs.where((song) => song[5] == 1).length,
    playlists: data.rows['playlists']!.length,
    audioBytes: data.audioBytes,
    digest: data.digest,
  );
}

typedef _MediaStamp = (int, DateTime, DateTime);

_MediaStamp? _mediaStamp(File file) {
  final type = FileSystemEntity.typeSync(file.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return null;
  _require(type == FileSystemEntityType.file);
  final stat = file.statSync();
  _require(stat.type == FileSystemEntityType.file);
  return (stat.size, stat.modified, stat.changed);
}

Stream<List<int>> _audioChunks(
  RandomAccessFile src,
  int left,
  RandomAccessFile? out,
) async* {
  while (left > 0) {
    final bytes = await src.read(left.clamp(1, 262144));
    _require(bytes.isNotEmpty);
    if (out != null) await out.writeFrom(bytes);
    left -= bytes.length;
    yield bytes;
  }
}

Future<
  ({_Rows rows, int audioBytes, String digest, Map<String, _MediaStamp> reused})
>
_readBackup(
  File input, {
  Directory? stage,
  String? expectedDigest,
}) => Isolate.run(() async {
  final src = await input.open();
  try {
    final header = await src.read(40);
    _require(
      header.length == 40 && ascii.decode(header.take(4).toList()) == 'TL01',
    );
    final size = ByteData.sublistView(header).getUint32(4);
    _require(size <= _maxManifest);
    final data = await src.read(size);
    final digest = sha256.convert(data);
    _require(
      data.length == size && listEquals(digest.bytes, header.sublist(8)),
    );
    if (expectedDigest != null && digest.toString() != expectedDigest) {
      throw const MusicError('备份文件已更换，请重新校验');
    }
    final map = jsonDecode(utf8.decode(data)) as Map;
    final sizes = (map['sizes'] as List).cast<int>();
    final rows = <String, List<List<Object?>>>{
      for (final table in _tables.keys)
        table: [
          for (final row in (map['rows'] as Map)[table] as List)
            (row as List).cast<Object?>(),
        ],
    };
    _validate(rows);
    _require(sizes.length == rows['tracks']!.length);
    final audioBytes = await src.length() - 40 - size;
    var remaining = audioBytes;
    final reused = <String, _MediaStamp>{};
    for (final (i, row) in rows['tracks']!.indexed) {
      final id = row.first as String;
      final left = sizes[i];
      _require(left > 0 && left <= remaining);
      remaining -= left;
      // A crash after rename but before COMMIT can leave valid audio behind.
      // Never replace it or include it in the rollback deletion list.
      if (stage != null) {
        final existing = _file(stage.parent, id);
        final stamp = _mediaStamp(existing);
        if (stamp != null) {
          _require(stamp.$1 == left);
          final hash = await sha256.bind(existing.openRead()).first;
          _require(id.startsWith('$hash.') && _mediaStamp(existing) == stamp);
          reused[id] = stamp;
        }
      }
      final out = stage == null || reused.containsKey(id)
          ? null
          : await _file(stage, id).open(mode: FileMode.write);
      try {
        final hash = await sha256.bind(_audioChunks(src, left, out)).first;
        _require(id.startsWith('$hash.'));
      } finally {
        await out?.close();
      }
    }
    _require(remaining == 0 && await src.position() == await src.length());
    return (
      rows: rows,
      audioBytes: audioBytes,
      digest: digest.toString(),
      reused: reused,
    );
  } on TypeError {
    throw const FormatException('备份清单格式不正确');
  } finally {
    await src.close();
  }
});
