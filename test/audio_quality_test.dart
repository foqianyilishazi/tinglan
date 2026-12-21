import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/subsonic.dart';
import 'package:openm/core/track.dart';

void main() {
  test(
    'Navidrome uses original source fields and matched ReplayGain tags only',
    () async {
      final client = SubsonicClient(
        base: Uri.parse('https://music.example'),
        username: 'user',
        password: 'fixture',
        client: () => MockClient(
          (_) async => http.Response(
            jsonEncode({
              'subsonic-response': {
                'status': 'ok',
                'searchResult3': {
                  'song': [
                    {
                      'id': 'a',
                      'title': 'A',
                      'suffix': 'flac',
                      'bitRate': 1400,
                      'samplingRate': '44100',
                      'bitDepth': 24.0,
                      'channelCount': 2,
                      'transcodedSuffix': 'mp3',
                      'replayGain': {
                        'trackGain': '-3.5',
                        'albumGain': 4,
                        'albumPeak': .8,
                      },
                    },
                    {
                      'id': 'b',
                      'title': 'B.flac',
                      'transcodedSuffix': 'aac',
                      'samplingRate': 'Infinity',
                      'bitDepth': -1,
                      'channelCount': 1.5,
                      'bitRate': 0,
                      'replayGain': {'trackGain': 'NaN', 'albumGain': 1000},
                    },
                  ],
                },
              },
            }),
            200,
          ),
        ),
      );
      final songs = await client.search('test');
      expect(
        songs.first.audioDetails,
        'FLAC  ·  1400 kbps  ·  44.1 kHz  ·  24 bit  ·  2 ch',
      );
      expect(songs.first.replayGain?.decibels, -3.5);
      expect(songs.first.replayGain?.peak, isNull);
      expect(songs.last.audioDetails, isNull);
      expect(songs.last.replayGain, isNull);
      expect(ReplayGain.parse({'trackPeak': 1}), isNull);
      expect(ReplayGain.parse({'trackGain': 0})?.decibels, 0);
    },
  );
}
