import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../core/library.dart';
import '../core/track.dart';

bool privateV4(InternetAddress ip) {
  final b = ip.rawAddress;
  return b.length == 4 &&
      (b[0] == 10 ||
          b[0] == 172 && b[1] >= 16 && b[1] <= 31 ||
          b[0] == 192 && b[1] == 168);
}

/// Never take a path from a renderer, media URL, or caller-supplied Track.
String? shareableAudio(Library db, Track song) {
  if (!db.hasOfflineCopy(song)) return null;
  final path = song.source == MusicSource.local
      ? db.find(song.key)?.path
      : db.cachedPath(song);
  if (path == null ||
      FileSystemEntity.typeSync(path, followLinks: false) !=
          FileSystemEntityType.file) {
    return null;
  }
  return path;
}

String _mime(List<int> header) {
  final h = latin1.decode(header);
  if (h.startsWith('fLaC')) return 'audio/flac';
  if (h.startsWith('RIFF') && h.startsWith('WAVE', 8)) return 'audio/wav';
  if (h.startsWith('OggS')) return 'audio/ogg';
  if (h.startsWith('ftyp', 4)) return 'audio/mp4';
  if (h.startsWith('ID3')) return 'audio/mpeg';
  if (header.length >= 2 && header.first == 255 && header[1] & 224 == 224) {
    return header[1] & 6 == 0 ? 'audio/aac' : 'audio/mpeg';
  }
  throw const FormatException();
}

/// One pinned file descriptor. Range requests can never reopen a replaced path.
class LanAudio {
  LanAudio._(
    this._server,
    this._file,
    this._receiver,
    this.mime,
    this._size,
    Duration lifetime,
  ) {
    final random = Random.secure();
    final token = base64Url.encode(
      List.generate(24, (_) => random.nextInt(256)),
    );
    uri = Uri(
      scheme: 'http',
      host: _server.address.address,
      port: _server.port,
      path: '/$token',
    );
    _expiry = Timer(lifetime, close);
    _server.listen(
      (request) => unawaited(_serve(request)),
      onError: (Object _) => close(),
    );
  }
  final HttpServer _server;
  final RandomAccessFile _file;
  final InternetAddress _receiver;
  final String mime;
  final int _size;
  late final Timer _expiry;
  late final Uri uri;
  bool _closed = false;
  int _inFlight = 0;
  final _done = Completer<void>();
  Future<void> get done => _done.future;
  bool get closed => _closed;

  static Future<LanAudio> open(
    String path,
    InternetAddress local,
    InternetAddress receiver, {
    Duration lifetime = const Duration(hours: 3),
  }) async {
    if (!(privateV4(local) && privateV4(receiver) ||
            local.isLoopback && receiver.isLoopback) ||
        lifetime > const Duration(hours: 3) ||
        lifetime <= Duration.zero ||
        FileSystemEntity.typeSync(path, followLinks: false) !=
            FileSystemEntityType.file) {
      throw const FormatException();
    }
    final file = await File(path).open();
    try {
      final size = await file.length();
      final mime = _mime(await file.read(32));
      final server = await HttpServer.bind(local, 0, backlog: 4);
      server.idleTimeout = const Duration(seconds: 10);
      server.autoCompress = false;
      return LanAudio._(server, file, receiver, mime, size, lifetime);
    } catch (_) {
      await file.close();
      rethrow;
    }
  }

  (int, int)? _range(String? value) {
    if (value == null) return (0, _size - 1);
    final match = RegExp(r'^bytes=(\d{0,15})-(\d{0,15})$').firstMatch(value);
    if (match == null) return null;
    final first = int.tryParse(match[1]!);
    final last = int.tryParse(match[2]!);
    if (first == null) {
      return last == null || last == 0
          ? null
          : (max(0, _size - last), _size - 1);
    }
    if (first >= _size || last != null && last < first) return null;
    return (first, min(last ?? _size - 1, _size - 1));
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    _inFlight++;
    try {
      response.persistentConnection = false;
      if (_closed ||
          _inFlight > 4 ||
          request.connectionInfo?.remoteAddress != _receiver ||
          request.uri.toString() != uri.path ||
          !const {'GET', 'HEAD'}.contains(request.method)) {
        response.statusCode = 404;
        return;
      }
      final value = request.headers.value('range');
      final range = _range(value);
      if (range == null) {
        response.statusCode = 416;
        response.headers.set('Content-Range', 'bytes */$_size');
        return;
      }
      final (start, end) = range;
      response.headers.set('Content-Type', mime);
      response.headers.set('Cache-Control', 'no-store');
      response.headers.set('Accept-Ranges', 'bytes');
      response.headers.set('transferMode.dlna.org', 'Streaming');
      response.headers.set(
        'contentFeatures.dlna.org',
        'DLNA.ORG_OP=01;DLNA.ORG_CI=0',
      );
      if (value != null) {
        response.statusCode = 206;
        response.headers.set('Content-Range', 'bytes $start-$end/$_size');
      }
      response.contentLength = end - start + 1;
      if (request.method == 'HEAD') return;
      var offset = start;
      while (!_closed && offset <= end) {
        // Seek + read atomically between awaits, including overlapping ranges.
        _file.setPositionSync(offset);
        final chunk = _file.readSync(min(65536, end - offset + 1));
        if (chunk.isEmpty) break;
        offset += chunk.length;
        response.add(chunk);
        await response.flush().timeout(const Duration(seconds: 15));
      }
    } catch (_) {
      // A disconnected peer must not leak the URL via an unhandled exception.
    } finally {
      _inFlight--;
      try {
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> close() async {
    if (_closed) return done;
    _closed = true;
    _expiry.cancel();
    try {
      await _server.close(force: true);
    } finally {
      try {
        await _file.close();
      } finally {
        _done.complete();
      }
    }
  }
}
