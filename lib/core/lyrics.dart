class LyricLine {
  const LyricLine({required this.text, this.at});
  final String text;
  final Duration? at;
}

class Lyrics {
  const Lyrics({required this.raw, required this.lines});
  final String raw;
  final List<LyricLine> lines;
  bool get timed => lines.any((line) => line.at != null);

  int currentIndex(Duration position) {
    var result = -1;
    for (var i = 0; i < lines.length; i++) {
      final at = lines[i].at;
      if (at == null) continue;
      if (at > position) break;
      result = i;
    }
    return result;
  }

  LyricLine? current(Duration position) {
    final index = currentIndex(position);
    return index < 0 ? null : lines[index];
  }

  factory Lyrics.parse(String raw) {
    final parsed = <LyricLine>[];
    final plain = <LyricLine>[];
    final timestamp = RegExp(r'\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]');
    final metadata = RegExp(
      r'^\[(?:ar|al|ti|au|by|offset|re|ve|length):',
      caseSensitive: false,
    );
    final offset =
        int.tryParse(
          RegExp(
                r'\[offset:([+-]?\d+)\]',
                caseSensitive: false,
              ).firstMatch(raw)?.group(1) ??
              '',
        ) ??
        0;
    for (final source in raw.replaceAll('\ufeff', '').split(RegExp(r'\r?\n'))) {
      final line = source.trim();
      if (line.isEmpty || metadata.hasMatch(line)) continue;
      final stamps = <RegExpMatch>[];
      var end = 0;
      for (final match in timestamp.allMatches(line)) {
        if (match.start != end) break;
        stamps.add(match);
        end = match.end;
      }
      if (stamps.isEmpty) {
        plain.add(LyricLine(text: line));
        continue;
      }
      final text = line.substring(end).trim();
      if (text.isEmpty) continue;
      for (final match in stamps) {
        final seconds = int.parse(match.group(2)!);
        if (seconds >= 60) continue;
        final fraction = match.group(3) ?? '';
        final millis = fraction.isEmpty
            ? 0
            : int.parse(fraction.padRight(3, '0'));
        final time =
            (int.parse(match.group(1)!) * 60000 +
                    seconds * 1000 +
                    millis +
                    offset)
                .clamp(0, 86400000);
        parsed.add(
          LyricLine(
            text: text,
            at: Duration(milliseconds: time),
          ),
        );
      }
    }
    // Plain-text introductions must not block the active line in a timed LRC.
    final lines = parsed.isEmpty ? plain : parsed;
    lines.sort(
      (a, b) => (a.at ?? Duration.zero).compareTo(b.at ?? Duration.zero),
    );
    return Lyrics(raw: raw, lines: List.unmodifiable(lines));
  }
}
