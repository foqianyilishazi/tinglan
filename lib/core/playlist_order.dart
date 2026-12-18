import 'package:collection/collection.dart' show compareNatural, mergeSort;

import 'track.dart';

enum PlaylistOrder {
  original,
  added,
  newest,
  track,
  title,
  titleDescending,
  album,
  albumDescending,
  artist,
  artistDescending;

  /// Local positions are assigned on insertion. For a server playlist with
  /// incomplete entry dates, use the whole sequence rather than comparing
  /// positions to timestamps or using a song's library creation date.
  static bool hasEntryDates(List<Track> songs) =>
      songs.every((song) => song.playlistAddedAt != null);

  /// Return a view of the same occurrences. Never reorder a server response,
  /// the local playlist, or a list already handed to the player.
  List<Track> apply(List<Track> songs) {
    if (this == original || songs.length < 2) return songs;
    if (this == added || this == newest) {
      if (!hasEntryDates(songs)) {
        return this == added ? songs : songs.reversed.toList(growable: false);
      }
      final sorted = songs.toList(growable: false);
      mergeSort(
        sorted,
        compare: (a, b) {
          final order = a.playlistAddedAt!.compareTo(b.playlistAddedAt!);
          return this == added ? order : -order;
        },
      );
      return sorted;
    }
    if (this == track) {
      final sorted = songs.toList(growable: false);
      mergeSort(
        sorted,
        compare: (a, b) {
          if (a.trackNumber == null) return b.trackNumber == null ? 0 : 1;
          if (b.trackNumber == null) return -1;
          final disc = (a.discNumber ?? 1).compareTo(b.discNumber ?? 1);
          return disc != 0 ? disc : a.trackNumber!.compareTo(b.trackNumber!);
        },
      );
      return sorted;
    }
    final descending =
        this == titleDescending ||
        this == albumDescending ||
        this == artistDescending;
    // Fold once per occurrence, not on each comparison of a long playlist.
    final rows = [for (final song in songs) (song, _name(song))];
    mergeSort(
      rows,
      compare: (a, b) {
        if (a.$2.isEmpty) return b.$2.isEmpty ? 0 : 1;
        if (b.$2.isEmpty) return -1;
        final order = compareNatural(a.$2, b.$2);
        return descending ? -order : order;
      },
    );
    return [for (final row in rows) row.$1];
  }

  String _name(Track song) {
    final value = switch (this) {
      album || albumDescending => song.album,
      artist || artistDescending => song.artist,
      _ => song.title,
    };
    final name = value.trim().toLowerCase();
    return const {'未知歌手', '未知歌曲', '未知专辑'}.contains(name) ? '' : name;
  }
}
