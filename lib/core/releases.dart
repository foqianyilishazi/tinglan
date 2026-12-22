import 'dart:convert';
import 'package:http/http.dart' as http;

const appVersion = '0.1.7';
const _repo = 'foqianyilishazi/tinglan';

Future<Uri?> checkRelease(http.Client client) async {
  final request = http.Request(
    'GET',
    Uri.https('api.github.com', '/repos/$_repo/releases/latest'),
  )..followRedirects = false;
  final response = await client.send(request);
  if (response.statusCode != 200) {
    throw http.ClientException('GitHub ${response.statusCode}');
  }
  final bytes = <int>[];
  await for (final chunk in response.stream) {
    if (bytes.length + chunk.length > 512 * 1024) {
      throw const FormatException();
    }
    bytes.addAll(chunk);
  }
  final data = jsonDecode(utf8.decode(bytes));
  if (data case {
    'tag_name': final String tag,
    'draft': false,
    'prerelease': false,
  }) {
    if (RegExp(
      r'^v(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})$',
    ).hasMatch(tag)) {
      final current = appVersion.split('.').map(int.parse).toList();
      for (final (i, number)
          in tag.substring(1).split('.').map(int.parse).indexed) {
        if (number > current[i]) {
          return Uri.https('github.com', '/$_repo/releases/tag/$tag');
        }
        if (number < current[i]) return null;
      }
      return null;
    }
  }
  throw const FormatException('无效的发布信息');
}
