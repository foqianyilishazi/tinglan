// Explicit opt-in macOS integration check. Do not pass credentials via Dart defines.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:openm/core/meting.dart';
import 'package:openm/core/track.dart';

Future<Uint8List> _sample(Uri uri, int limit) async {
  final client = http.Client();
  try {
    final request = http.Request('GET', uri)
      ..followRedirects = false
      ..headers['Range'] = 'bytes=0-${limit - 1}';
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != 200 && response.statusCode != 206) {
      throw const FormatException();
    }
    final bytes = BytesBuilder(copy: false);
    await for (final part in response.stream.timeout(
      const Duration(seconds: 8),
    )) {
      bytes.add(part.take(limit - bytes.length).toList());
      if (bytes.length == limit) break;
    }
    return bytes.takeBytes();
  } finally {
    client.close();
  }
}

Future<bool> _probe(Uri uri, {required bool audio}) async {
  final sample = await _sample(uri, audio ? 256 * 1024 : 64 * 1024);
  if (sample.isEmpty) return false;
  // Pipe bytes only. No URL, token, playlists, nested network or filesystem access.
  final process = await Process.start('ffprobe', [
    '-v',
    'quiet',
    '-protocol_whitelist',
    'pipe',
    '-format_whitelist',
    audio ? 'mp3,flac,ogg,aac,mov,wav' : 'jpeg_pipe,png_pipe,webp_pipe',
    '-show_entries',
    'stream=codec_type',
    '-of',
    'csv=p=0',
    'pipe:0',
  ]);
  try {
    final result = process.stdout.transform(systemEncoding.decoder).join();
    final errors = process.stderr.drain<void>();
    process.stdin.add(sample);
    await process.stdin.close();
    final code = await process.exitCode.timeout(const Duration(seconds: 8));
    await errors;
    return code == 0 &&
        (await result).split('\n').contains(audio ? 'audio' : 'video');
  } finally {
    process.kill();
  }
}

Future<bool> _check(Future<bool> Function() action) async {
  try {
    return await action();
  } catch (_) {
    // Client and decoder errors may include signed URLs. Do not log them.
    return false;
  }
}

void main() {
  test(
    'Meting live aggregate and media samples',
    () async {
      const host = String.fromEnvironment('OPENM_METING_HOST');
      if (!Platform.isMacOS ||
          !RegExp(r'^[a-z0-9-]+(?:\.[a-z0-9-]+)+$').hasMatch(host)) {
        fail(
          'Set OPENM_METING_HOST to the exact trusted Keychain account on macOS',
        );
      }
      final key = await Process.run('/usr/bin/security', [
        'find-generic-password',
        '-s',
        'openm-meting',
        '-a',
        host,
        '-w',
      ]);
      if (key.exitCode != 0 || (key.stdout as String).trim().isEmpty) {
        fail('Meting Keychain credential unavailable');
      }
      final api = MetingClient(
        endpoint: Uri.https(host, '/api'),
        token: key.stdout as String,
      );
      addTearDown(api.close);
      final tracks = await api.search(
        null,
        const String.fromEnvironment('OPENM_QUERY', defaultValue: '晴天'),
      );
      final missing = <String>[];
      for (final source in MusicSource.metingSources) {
        final track = tracks.where((t) => t.source == source).firstOrNull;
        if (track == null) {
          missing.add('${source.name}: search');
          continue;
        }
        final audio = await _check(
          () async => _probe((await api.resolve(track)).uri, audio: true),
        );
        final lyrics = await _check(
          () async => (await api.lyrics(track))?.trim().isNotEmpty == true,
        );
        final cover = await _check(() async {
          final uri = await api.picture(track);
          return uri != null && await _probe(uri, audio: false);
        });
        // ignore: avoid_print
        print(
          '${source.name}: search=true audio=$audio lyrics=$lyrics cover=$cover',
        );
        if (!audio || !lyrics || !cover) missing.add(source.name);
      }
      expect(
        missing,
        isEmpty,
        reason: 'Incomplete live sample; not a playback acceptance test',
      );
    },
    timeout: const Timeout(Duration(minutes: 8)),
  );
}
