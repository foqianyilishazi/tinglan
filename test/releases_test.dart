import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openm/core/releases.dart';

void main() {
  Future<Uri?> check(
    String tag, {
    int status = 200,
    bool prerelease = false,
  }) => checkRelease(
    MockClient((request) async {
      expect(
        request.url.toString(),
        'https://api.github.com/repos/foqianyilishazi/tinglan/releases/latest',
      );
      return http.Response(
        jsonEncode({
          'tag_name': tag,
          'draft': false,
          'prerelease': prerelease,
          'html_url': 'https://example.org',
        }),
        status,
      );
    }),
  );
  test('displayed version agrees with pubspec', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: $appVersion+'),
    );
  });
  test('only newer releases link to trusted GitHub page', () async {
    expect(await check('v$appVersion'), isNull);
    expect(await check('v0.0.99'), isNull);
    expect(
      (await check('v99.10.0')).toString(),
      'https://github.com/foqianyilishazi/tinglan/releases/tag/v99.10.0',
    );
  });
  test('invalid releases and network errors never report up to date', () async {
    await expectLater(check('v9.9.9/../../'), throwsFormatException);
    await expectLater(check('v9.9.9', prerelease: true), throwsFormatException);
    await expectLater(
      check('v9.9.9', status: 403),
      throwsA(isA<http.ClientException>()),
    );
  });
}
