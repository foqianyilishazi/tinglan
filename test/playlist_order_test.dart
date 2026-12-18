import 'package:flutter_test/flutter_test.dart';
import 'package:openm/core/playlist_order.dart';
import 'package:openm/core/track.dart';

void main() {
  const songs = [
    Track(id: 'a', title: '第10夜', album: 'Sea', artist: 'Z', trackNumber: 10),
    Track(id: 'b', title: '第2夜', album: 'Day', artist: 'A', trackNumber: 2),
    Track(
      id: 'c',
      title: '第2夜',
      album: 'day',
      artist: 'b',
      discNumber: 2,
      trackNumber: 1,
    ),
    Track(id: 'd', title: '第1夜', artist: '未知歌手'),
  ];
  String ids(PlaylistOrder order) => order.apply(songs).map((t) => t.id).join();

  test('歌单九种排序：数值音轨、多碟、自然排序、同名稳定且缺失信息始终排后', () {
    expect(ids(PlaylistOrder.added), 'abcd');
    expect(ids(PlaylistOrder.newest), 'dcba');
    expect(ids(PlaylistOrder.track), 'bacd');
    expect(ids(PlaylistOrder.title), 'dbca');
    expect(ids(PlaylistOrder.titleDescending), 'abcd');
    expect(ids(PlaylistOrder.album), 'bcad');
    expect(ids(PlaylistOrder.albumDescending), 'abcd');
    expect(ids(PlaylistOrder.artist), 'bcad');
    expect(ids(PlaylistOrder.artistDescending), 'acbd');
    expect(ids(PlaylistOrder.original), 'abcd');
  });

  test('入单时间属于每个条目，保留重复歌曲，时间不全时按整张歌单原序回退', () {
    Track song(int day) => Track(
      id: 'repeat',
      title: '潮汐',
      artist: 'A',
      playlistAddedAt: DateTime.utc(2026, 1, day),
    );
    final first = song(1), second = song(2), third = song(3);
    final input = [second, first, third];
    expect(PlaylistOrder.added.apply(input), [first, second, third]);
    expect(PlaylistOrder.newest.apply(input), [third, second, first]);
    expect(input, [second, first, third]);
    input.add(songs.first);
    expect(PlaylistOrder.added.apply(input), input);
    expect(PlaylistOrder.newest.apply(input), input.reversed);
  });

  test('数字与音轨标签安全解析', () {
    expect(positiveTrackNumber(' 03 / 12 '), 3);
    expect(positiveTrackNumber(2.0), 2);
    for (final invalid in [0, -1, 2.2, double.nan, '3x', '3/abc', null]) {
      expect(positiveTrackNumber(invalid), isNull);
    }
  });
}
