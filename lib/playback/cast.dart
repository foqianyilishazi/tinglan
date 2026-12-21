import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'lan_audio.dart' show privateV4;

/// One explicit device selection and one temporary LanAudio URL.
final class CastSession {
  CastSession._();

  static const _channel = MethodChannel('openm/cast');
  static CastSession? _active;
  final _id = DateTime.now().microsecondsSinceEpoch.toString();
  final _done = Completer<void>();
  late final InternetAddress _receiver;
  bool _used = false;
  Duration? _lastPosition;

  InternetAddress get receiver => _receiver;

  /// Revoke the URL on completion (including stop, playback end and link loss).
  Future<void> get disconnected => _done.future;

  static Future<CastSession> connect() async {
    if (_active != null) throw StateError('Cast already active');
    final session = _active = CastSession._();
    _channel.setMethodCallHandler((call) async {
      final value = call.arguments;
      if (call.method != 'disconnected') return;
      if (value is Map && value['id'] == session._id) {
        final ms = value['position'];
        if (ms is int && ms >= 0) {
          session._lastPosition = Duration(milliseconds: ms);
        }
        session._finish();
      } else if (value == session._id) {
        session._finish();
      }
    });
    try {
      final value = await _channel.invokeMethod<String>('connect', {
        'id': session._id,
      });
      final ip = InternetAddress.tryParse(value ?? '');
      if (ip == null || !privateV4(ip) || ip.address != value) {
        await session.stop();
        throw StateError('Unverified Cast receiver');
      }
      if (session._done.isCompleted) throw StateError('Cast disconnected');
      session._receiver = ip;
      return session;
    } catch (_) {
      session._finish();
      rethrow;
    }
  }

  Future<void> play(Uri uri, String mime, Duration position) async {
    if (_done.isCompleted || _used) {
      throw StateError('Cast session unavailable');
    }
    final host = InternetAddress.tryParse(uri.host);
    if (host == null ||
        !privateV4(host) ||
        host.address != uri.host ||
        uri.scheme != 'http' ||
        !uri.hasPort ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.authority != '${uri.host}:${uri.port}' ||
        uri.hasQuery ||
        uri.hasFragment ||
        !RegExp(r'^/[A-Za-z0-9_-]{32}$').hasMatch(uri.path) ||
        !RegExp(r'^audio/(mpeg|aac|flac|wav|ogg|mp4)$').hasMatch(mime)) {
      throw ArgumentError('Expected a temporary local audio URL');
    }
    _used = true;
    try {
      await _channel.invokeMethod<void>('play', {
        'id': _id,
        'uri': uri.toString(),
        'mime': mime,
        'position': position.isNegative ? 0 : position.inMilliseconds,
      });
    } catch (_) {
      await stop();
      rethrow;
    }
  }

  Future<Duration?> stop() async {
    if (_done.isCompleted) return _lastPosition;
    try {
      final ms = await _channel
          .invokeMethod<int>('stop', {'id': _id})
          .timeout(const Duration(seconds: 5));
      return ms == null || ms < 0 ? _lastPosition : Duration(milliseconds: ms);
    } on PlatformException {
      return _lastPosition;
    } on MissingPluginException {
      return _lastPosition;
    } on TimeoutException {
      return _lastPosition;
    } finally {
      _finish();
    }
  }

  void _finish() {
    if (_done.isCompleted) return;
    _done.complete();
    if (_active == this) {
      _active = null;
      _channel.setMethodCallHandler(null);
    }
  }
}
