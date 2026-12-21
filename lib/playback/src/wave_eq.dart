import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:just_audio/just_audio.dart';

/// Only canonical PCM16 RIFF. No transcoding, file writes or metadata forwarding.
class WaveEq extends StreamAudioSource {
  WaveEq._(this.file, this.length, this.channels, this.rate);
  final File file;
  bool _closed = false;
  void revoke() => _closed = true;
  final int length, channels, rate;
  List<int> _db = const [0, 0, 0];
  List<int> get bands => _db;
  void setBands(List<int> db) {
    if (db.length != 3 || db.any((v) => v < -12 || v > 6)) {
      throw ArgumentError();
    }
    _db = List.unmodifiable(db);
  }

  static Future<WaveEq?> inspect(File file) async {
    try {
      final input = await file.open();
      try {
        final bytes = await input.read(44);
        if (bytes.length != 44) return null;
        final h = ByteData.sublistView(bytes);
        int word(int i) => h.getUint16(i, Endian.little);
        int size(int i) => h.getUint32(i, Endian.little);
        final channels = word(22), rate = size(24), n = await input.length();
        if (h.getUint32(0) != 0x52494646 ||
            h.getUint32(8) != 0x57415645 ||
            h.getUint32(12) != 0x666d7420 ||
            h.getUint32(36) != 0x64617461 ||
            size(4) != n - 8 ||
            size(16) != 16 ||
            word(20) != 1 ||
            channels < 1 ||
            channels > 2 ||
            rate < 32000 ||
            rate > 96000 ||
            size(28) != rate * channels * 2 ||
            word(32) != channels * 2 ||
            word(34) != 16 ||
            size(40) != n - 44 ||
            n <= 44 ||
            (n - 44) % (channels * 2) != 0) {
          return null;
        }
        return WaveEq._(file, n, channels, rate);
      } finally {
        await input.close();
      }
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final a = start ?? 0, b = end ?? length;
    if (a < 0 || b > length || a >= b) throw RangeError('Invalid range');
    return StreamAudioResponse(
      sourceLength: length,
      contentLength: b - a,
      offset: start,
      contentType: 'audio/wav',
      stream: _read(a, b),
    );
  }

  Stream<List<int>> _read(int start, int end) async* {
    if (_closed) throw const MusicFileChanged();
    final input = await file.open();
    final gains = bands.map((v) => pow(10, v / 20).toDouble()).toList();
    final stride = channels * 2, frames = (length - 44) ~/ stride;
    final wide = (rate / 1000).round(), narrow = (rate / 14000).round();
    try {
      if (_closed) throw const MusicFileChanged();
      if (start < 44) {
        await input.setPosition(start);
        yield await input.read(min(end, 44) - start);
        start = 44;
      }
      while (start < end) {
        if (_closed) throw const MusicFileChanged();
        final first = (start - 44) ~/ stride, last = min(frames, first + 4096);
        final left = max(0, first - wide), right = min(frames, last + wide);
        await input.setPosition(44 + left * stride);
        final data = ByteData.sublistView(
          await input.read((right - left) * stride),
        );
        if (data.lengthInBytes != (right - left) * stride) {
          throw const MusicFileChanged();
        }
        final out = ByteData((last - first) * stride);
        for (var c = 0; c < channels; c++) {
          // Centered FIR windows; prefix sums keep processing linear and
          // overlapping input makes unaligned byte ranges deterministic.
          final sum = Int32List(right - left + 1);
          for (var i = 0; i < right - left; i++) {
            sum[i + 1] =
                sum[i] + data.getInt16(i * stride + c * 2, Endian.little);
          }
          double mean(int i, int radius) {
            final a = max(0, i - radius), b = min(frames, i + radius + 1);
            return (sum[b - left] - sum[a - left]) / (b - a);
          }

          for (var i = first; i < last; i++) {
            final low = mean(i, wide), lower = mean(i, narrow);
            final raw = data.getInt16(
              (i - left) * stride + c * 2,
              Endian.little,
            );
            final x =
                low * gains[0] +
                (lower - low) * gains[1] +
                (raw - lower) * gains[2];
            out.setInt16(
              (i - first) * stride + c * 2,
              x.round().clamp(-32768, 32767),
              Endian.little,
            );
          }
        }
        final next = min(end, 44 + last * stride);
        yield Uint8List.sublistView(
          out,
          start - 44 - first * stride,
          next - 44 - first * stride,
        );
        start = next;
      }
    } finally {
      await input.close();
    }
  }
}

class MusicFileChanged implements Exception {
  const MusicFileChanged();
}
