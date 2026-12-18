import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/native.dart';

void main() {
  test('Flutter loads Rust and transfers UTF-8 in both directions', () {
    final result =
        nativeRequest({
              'op': 'search',
              'server': 'tencent',
              'data': [
                {'mid': 'a', 'title': '夜曲', 'artist': '歌手', 'duration': 30},
              ],
            })
            as List;
    expect(result.single['title'], '夜曲');
    expect(result.single['durationMs'], 30000);
    expect(nativeRequest({'op': 'bad'}), isNull);
  });
}
