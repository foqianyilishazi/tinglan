import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'track.dart';

const _imageLimit = 2 * 1024 * 1024;
const _digestSize = 32;
String _hash(String key) => sha256.convert(utf8.encode(key)).toString();

/// One cache per library. Only digests and compressed images cross sessions.
/// The caller must check ownership before requesting even a cached cover.
class ArtworkCache {
  ArtworkCache(
    Directory home, {
    this.maxBytes = 64 * 1024 * 1024,
    this.maxAge = const Duration(days: 7),
  }) : _root = Directory(p.join(home.path, 'artwork'));

  final Directory _root;
  final int maxBytes;
  final Duration maxAge;
  final _pending = <String, Future<Uint8List?>>{};
  final _sizes = <String, int>{};
  Future<void>? _indexed;

  String _directory(String scope) => p.join(_root.path, _hash(scope));

  Future<Uint8List?> load(
    String scope,
    Track track,
    Future<Uint8List?> Function() fetch,
  ) {
    final id = _hash(jsonEncode([track.key, track.artworkId]));
    final path = p.join(_directory(scope), '$id.art');
    final active = _pending[path];
    if (active != null) return active;

    late final Future<Uint8List?> request;
    bool current() => identical(_pending[path], request);
    request = _load(path, fetch, current).whenComplete(() {
      if (current()) _pending.remove(path);
    });
    return _pending[path] = request;
  }

  void clearScope(String scope) {
    final dir = Directory(_directory(scope));
    _pending.removeWhere((path, _) => p.dirname(path) == dir.path);
    _sizes.removeWhere((path, _) => p.dirname(path) == dir.path);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }

  Future<int> totalBytes() async {
    if (!await _root.exists()) return 0;
    var total = 0;
    await for (final dir in _root.list(followLinks: false)) {
      if (dir is! Directory) continue;
      try {
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is! File || !entity.path.endsWith('.art')) continue;
          final stat = await entity.stat();
          if (stat.type == FileSystemEntityType.file) total += stat.size;
        }
      } on FileSystemException {
        if (dir.existsSync()) rethrow;
      }
    }
    return total;
  }

  Future<int> clearAll() async {
    final bytes = await totalBytes();
    _pending.clear();
    _sizes.clear();
    _indexed = null;
    if (await _root.exists()) {
      await _root.delete(recursive: true);
    }
    return bytes;
  }

  Future<Uint8List?> _load(
    String path,
    Future<Uint8List?> Function() fetch,
    bool Function() current,
  ) async {
    final old = await _read(path);
    if (!current()) return null;
    if (old != null) {
      final age = DateTime.now().difference(old.modified);
      if (!age.isNegative && age < maxAge) return old.bytes;
    }

    final Uint8List? bytes;
    try {
      bytes = await fetch();
    } catch (_) {
      if (!current()) return null;
      if (old != null) return old.bytes;
      rethrow;
    }
    if (!current()) return null;
    if (bytes == null ||
        bytes.isEmpty ||
        bytes.length > _imageLimit ||
        !await _decodes(bytes)) {
      return current() ? old?.bytes : null;
    }
    if (current() && bytes.length + _digestSize <= maxBytes) {
      try {
        await _save(path, bytes, current);
      } on FileSystemException {
        // Missing permissions or a full disk must not break online playback.
      }
    }
    return current() ? bytes : null;
  }

  Future<void> _save(
    String path,
    Uint8List bytes,
    bool Function() current,
  ) async {
    await _root.create(recursive: true);
    await (_indexed ??= _index());
    if (!current()) return;
    final directory = File(path).parent..createSync();
    final staging = directory.createTempSync('.cover-');
    try {
      final temp = File(p.join(staging.path, 'image'));
      await _write(temp, path, bytes);
      // No suspension between the generation check and atomic publication.
      // Clearing a scope never waits for network requests or resurrects them.
      if (!current()) return;
      temp.renameSync(path);
      _sizes.remove(path);
      _sizes[path] = bytes.length + _digestSize;
      var total = _sizes.values.fold(0, (a, b) => a + b);
      while (total > maxBytes || _sizes.length > 512) {
        final oldest = _sizes.keys.first;
        final file = File(oldest);
        if (file.existsSync()) file.deleteSync();
        total -= _sizes.remove(oldest)!;
      }
    } finally {
      if (staging.existsSync()) await staging.delete(recursive: true);
    }
  }

  // Scan once, lazily on the first write. Evict oldest refreshes across all
  // profiles, not just the profile currently displayed.
  Future<void> _index() async {
    final entries = <({String path, FileStat stat})>[];
    await for (final dir in _root.list(followLinks: false)) {
      if (dir is! Directory) continue;
      try {
        await for (final file in dir.list(followLinks: false)) {
          // All new writes wait for this scan. Any staging directory left
          // here belongs to a previous, interrupted run.
          if (file is Directory &&
              p.basename(file.path).startsWith('.cover-')) {
            await file.delete(recursive: true);
          }
          if (file is! File || !file.path.endsWith('.art')) continue;
          final stat = await file.stat();
          if (stat.type == FileSystemEntityType.file) {
            entries.add((path: file.path, stat: stat));
          }
        }
      } on FileSystemException {
        // A concurrent clearScope can remove this entire directory.
        if (dir.existsSync()) rethrow;
      }
    }
    entries.sort((a, b) => a.stat.modified.compareTo(b.stat.modified));
    for (final entry in entries) {
      _sizes[entry.path] = entry.stat.size;
    }
  }
}

// Bind the checksum to both hashed identifiers as well as the bytes. A
// misplaced but otherwise intact file cannot show another account's image.
Digest _checksum(String path, Uint8List bytes) => sha256.convert([
  ...utf8.encode(p.basename(p.dirname(path))),
  ...utf8.encode(p.basename(path)),
  ...sha256.convert(bytes).bytes,
]);

// Hashing multi-megabyte images must not stall a scrolling list.
Future<({Uint8List bytes, DateTime modified})?> _read(String path) async {
  final file = File(path);
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file ||
      stat.size <= _digestSize ||
      stat.size > _imageLimit + _digestSize) {
    return null;
  }
  return Isolate.run(() {
    try {
      final data = file.readAsBytesSync();
      if (data.length != stat.size) return null;
      final bytes = Uint8List.sublistView(data, _digestSize);
      if (Digest(data.sublist(0, _digestSize)) != _checksum(path, bytes)) {
        return null;
      }
      return (bytes: bytes, modified: stat.modified);
    } on FileSystemException {
      return null;
    }
  });
}

Future<void> _write(File temp, String path, Uint8List bytes) => Isolate.run(() {
  final data = Uint8List(_digestSize + bytes.length)
    ..setAll(0, _checksum(path, bytes).bytes)
    ..setAll(_digestSize, bytes);
  temp.writeAsBytesSync(data);
});

// Reject error pages and damaged images even when the server replied 200.
Future<bool> _decodes(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    if (descriptor.width * descriptor.height > 16 * 1024 * 1024) return false;
    codec = await descriptor.instantiateCodec(targetWidth: 1, targetHeight: 1);
    (await codec.getNextFrame()).image.dispose();
    return true;
  } catch (_) {
    return false;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}
