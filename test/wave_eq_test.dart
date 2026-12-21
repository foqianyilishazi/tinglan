import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/playback/src/wave_eq.dart';
import 'data_test.dart' show makeWave;

void main() {
  for (final (i, hz) in [60, 1000, 12000].indexed) {
    test('PCM16 $hz Hz 频段独立衰减、任意字节 Range 一致且不改文件', () async {
      final dir = Directory.systemTemp.createTempSync('eq');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = makeWave(dir);
      expect(await WaveEq.inspect(file), isNull);
      final original = file.readAsBytesSync();
      final h = ByteData.sublistView(original);
      h.setUint32(24, 48000, Endian.little);
      h.setUint32(28, 96000, Endian.little);
      for (var j = 0; j < 8000; j++) {
        h.setInt16(
          44 + 2 * j,
          (10000 * sin(2 * pi * j * hz / 48000)).round(),
          Endian.little,
        );
      }
      file.writeAsBytesSync(original);
      final eq = (await WaveEq.inspect(file))!;
      Future<Uint8List> read([int? a, int? b]) async => Uint8List.fromList(
        await (await eq.request(a, b)).stream.expand((s) => s).toList(),
      );
      expect(await read(), original);
      eq.setBands([0, 0, 0]..[i] = -12);
      final result = await read();
      final out = ByteData.sublistView(result);
      var peak = 0;
      for (var j = 200; j < 7800; j++) {
        peak = max(peak, out.getInt16(44 + j * 2, Endian.little).abs());
      }
      expect(peak, inInclusiveRange(1200, 4000));
      expect(await read(7951, 9103), result.sublist(7951, 9103));
      expect(file.readAsBytesSync(), original);
      eq.revoke();
      await expectLater(read(), throwsA(isA<MusicFileChanged>()));
    });
  }
}
