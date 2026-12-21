import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openm/playback/cast.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('openm/cast');
  final url = Uri.parse(
    'http://192.168.1.2:3456/0123456789abcdef0123456789abcdef',
  );
  final calls = <MethodCall>[];
  String? receiver;

  setUp(() {
    calls.clear();
    receiver = '172.16.0.9';
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'connect' => receiver,
        'stop' => 2345,
        _ => null,
      };
    });
  });

  test(
    'rejects unconfirmed or non-private receivers and releases session',
    () async {
      for (receiver in [
        null,
        'nas.local',
        '::1',
        '127.0.0.1',
        '172.32.1.2',
        '8.8.8.8',
      ]) {
        await expectLater(CastSession.connect(), throwsStateError);
        expect(calls.last.method, 'stop');
      }
    },
  );

  test('only sends one opaque audio URL and returns remote position', () async {
    final session = await CastSession.connect();
    expect(session.receiver.address, receiver);
    for (final invalid in [
      url.replace(host: '8.8.8.8'),
      url.replace(userInfo: 'user:pass'),
      url.replace(path: '/share/song.mp3'),
      url.replace(query: 'key=secret'),
      url.replace(fragment: 'file'),
      url.replace(scheme: 'file'),
    ]) {
      await expectLater(
        session.play(invalid, 'audio/mpeg', Duration.zero),
        throwsArgumentError,
      );
    }
    await expectLater(
      session.play(url, 'video/mp4', Duration.zero),
      throwsArgumentError,
    );
    expect(calls, hasLength(1));
    await session.play(url, 'audio/mpeg', const Duration(seconds: 1));
    expect(calls.last.arguments, {
      'uri': url.toString(),
      'id': calls.first.arguments['id'],
      'position': 1000,
      'mime': 'audio/mpeg',
    });
    await expectLater(
      session.play(url, 'audio/mpeg', Duration.zero),
      throwsStateError,
    );
    expect(await session.stop(), const Duration(milliseconds: 2345));
    await session.disconnected;
    expect(await session.stop(), isNull);
  });

  test('断连只保留当前接收会话确认的位置，不重复发送停止', () async {
    final session = await CastSession.connect();
    await session.play(url, 'audio/mpeg', Duration.zero);
    Future<void> disconnect(String id) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('disconnected', {'id': id, 'position': 17500}),
        ),
        null,
      );
    }

    await disconnect('old');
    await disconnect(calls.first.arguments['id'] as String);
    await session.disconnected;
    expect(await session.stop(), const Duration(milliseconds: 17500));
    expect(calls.map((c) => c.method), ['connect', 'play']);
  });

  test('native disconnect invalidates the current session', () async {
    final session = await CastSession.connect();
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        MethodCall('disconnected', calls.first.arguments['id']),
      ),
      null,
    );
    await session.disconnected;
    await expectLater(
      session.play(url, 'audio/mpeg', Duration.zero),
      throwsStateError,
    );
    expect(await session.stop(), isNull);
  });
}
