import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'service.dart';
import 'track.dart';

typedef ServerLogin = ({String username, String secret});

/// Only for a selected profile or an explicitly remembered startup login.
/// No fallback to a file or SQLite.
/// OTPs are deliberately absent from both the interface and the payload.
class ServerLogins {
  const ServerLogins();
  static const _channel = MethodChannel('app.openm/server-logins');

  bool get available =>
      Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

  Future<ServerLogin> read(ServiceProfile profile) async {
    if (profile.rememberLogin) {
      final raw = await _channel.invokeMethod<String>('read', {
        'key': profile.key,
      });
      if (raw != null) {
        final data = jsonDecode(raw);
        if (data case {
          'key': final String key,
          'username': final String user,
          'secret': final String secret,
        } when key == profile.key) {
          return (username: user, secret: secret);
        }
      }
    }
    throw const MusicError('未找到此服务器的登录信息，请手动填写');
  }

  Future<void> write(ServiceProfile profile, ServerLogin login) {
    if (profile.compatible || profile.kind == ServiceKind.local) {
      throw const MusicError('该服务不支持记住登录');
    }
    return _channel.invokeMethod<void>('write', {
      'key': profile.key,
      'value': jsonEncode({
        'key': profile.key,
        'username': login.username,
        'secret': login.secret,
      }),
    });
  }

  Future<void> delete(ServiceProfile profile) =>
      _channel.invokeMethod<void>('delete', {'key': profile.key});
}
