import 'dart:convert';

final _cue = RegExp(
  r'^(?:(\d{1,3}):)?([0-5]?\d):([0-5]\d)[.,](\d{1,3})\s+-->\s+',
);
final _markup = RegExp(r'<[^<>\r\n]{1,128}>');

/// Remote text streams may contain LRC, plain text or SRT/WebVTT cues. Never
/// treat an error document or a URL returned by the server as lyrics.
String? serverLyrics(List<int> bytes) {
  final String text;
  try {
    text = utf8.decode(bytes).trim();
  } on FormatException {
    return null;
  }
  if (text.isEmpty ||
      text.contains('\x00') ||
      RegExp(
        r'^(?:<|\{|\[\s*\{|(?:[a-z][a-z\d+.-]*:)?//)',
        caseSensitive: false,
      ).hasMatch(text)) {
    return null;
  }
  if (!text.contains('-->')) return text.startsWith('WEBVTT') ? null : text;
  final result = <String>[];
  final lines = const LineSplitter().convert(text);
  for (var i = 0; i < lines.length; i++) {
    final match = _cue.firstMatch(lines[i].trim());
    if (match == null) continue;
    final minutes = int.parse(match[1] ?? '0') * 60 + int.parse(match[2]!);
    final stamp =
        '${minutes.toString().padLeft(2, '0')}:${match[3]}.${match[4]!.padRight(3, '0')}';
    final content = <String>[];
    while (i + 1 < lines.length &&
        lines[i + 1].trim().isNotEmpty &&
        !lines[i + 1].contains('-->')) {
      final line = lines[++i].replaceAll(_markup, '').trim();
      if (line.isNotEmpty) content.add(line);
    }
    if (content.isNotEmpty) result.add('[$stamp]${content.join(' ')}');
  }
  return result.isEmpty ? null : result.join('\n');
}
