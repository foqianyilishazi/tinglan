import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:xml/xml.dart';

import 'lan_audio.dart';

const _transport = 'urn:schemas-upnp-org:service:AVTransport:1';
const _timeout = Duration(seconds: 4);

Uri checkedRenderer(Uri uri, InternetAddress peer, {Uri? origin}) {
  if ((!privateV4(peer) && !peer.isLoopback) ||
      uri.scheme != 'http' ||
      uri.host != peer.address ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      uri.port < 1 ||
      uri.port > 65535 ||
      (origin != null && uri.origin != origin.origin)) {
    throw const FormatException();
  }
  return uri;
}

Future<XmlDocument> _request(
  Uri url, {
  String? action,
  String args = '',
}) async {
  final client = HttpClient()
    ..autoUncompress = false
    ..findProxy = (_) => 'DIRECT';
  Future<XmlDocument> run() async {
    final req = await client.openUrl(action == null ? 'GET' : 'POST', url);
    req.followRedirects = false;
    req.headers.set('Accept-Encoding', 'identity');
    if (action != null) {
      req.headers.set('SOAPAction', '"$_transport#$action"');
      req.headers.set('Content-Type', 'text/xml; charset="utf-8"');
      final data = utf8.encode(
        '<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:$action xmlns:u="$_transport"><InstanceID>0</InstanceID>$args</u:$action></s:Body></s:Envelope>',
      );
      req.contentLength = data.length;
      req.add(data);
    }
    final res = await req.close();
    if (res.statusCode != 200) throw const FormatException();
    final bytes = <int>[];
    await for (final chunk in res) {
      if (bytes.length + chunk.length > 131072) throw const FormatException();
      bytes.addAll(chunk);
    }
    final text = utf8.decode(bytes);
    if (text.contains('<!DOCTYPE')) throw const FormatException();
    final doc = XmlDocument.parse(text);
    if (action != null &&
        doc.findAllElements('${action}Response', namespace: '*').isEmpty) {
      throw const FormatException();
    }
    return doc;
  }

  try {
    return await run().timeout(_timeout);
  } finally {
    client.close(force: true);
  }
}

String _field(XmlNode node, String name) =>
    node.findAllElements(name, namespace: '*').first.innerText.trim();

class DlnaSpeaker {
  DlnaSpeaker._(this.name, this.local, this.receiver, this._control);
  final String name;
  final InternetAddress local, receiver;
  final Uri _control;

  static Future<DlnaSpeaker> describe(
    Uri location,
    InternetAddress local,
    InternetAddress peer,
  ) async {
    final doc = await _request(checkedRenderer(location, peer));
    final service = doc
        .findAllElements('service', namespace: '*')
        .firstWhere((s) => _field(s, 'serviceType') == _transport);
    final control = checkedRenderer(
      location.resolve(_field(service, 'controlURL')),
      peer,
      origin: location,
    );
    final name = _field(
      doc,
      'friendlyName',
    ).replaceAll(RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]'), '').trim();
    if (name.isEmpty || name.length > 80 || name.contains('://')) {
      throw const FormatException();
    }
    return DlnaSpeaker._(name, local, peer, control);
  }

  static Future<List<DlnaSpeaker>> discover() async {
    final peers = <String, Future<DlnaSpeaker?>>{};
    final networks = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    );
    Future<void> probe(InternetAddress local) async {
      RawDatagramSocket? socket;
      try {
        final udp = socket = await RawDatagramSocket.bind(local, 0);
        udp.multicastHops = 1;
        udp.writeEventsEnabled = false;
        udp.listen((event) {
          if (event != RawSocketEvent.read) return;
          final packet = udp.receive();
          if (packet == null ||
              packet.data.length > 8192 ||
              peers.length >= 16 ||
              !privateV4(packet.address) ||
              packet.address == local) {
            return;
          }
          final text = latin1.decode(packet.data);
          if (!text.startsWith('HTTP/1.1 200 ')) return;
          final match = RegExp(
            r'^location:[ \t]*([^\r\n]+)',
            multiLine: true,
            caseSensitive: false,
          ).firstMatch(text);
          final uri = Uri.tryParse(match?[1]?.trim() ?? '');
          if (uri == null || uri.host != packet.address.address) return;
          peers.putIfAbsent(packet.address.address, () async {
            try {
              return await describe(uri, local, packet.address);
            } catch (_) {
              return null;
            }
          });
        }, onError: (Object _) {});
        udp.send(
          ascii.encode(
            'M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: "ssdp:discover"\r\nMX: 1\r\nST: $_transport\r\n\r\n',
          ),
          InternetAddress('239.255.255.250'),
          1900,
        );
        await Future<void>.delayed(const Duration(seconds: 2));
      } on SocketException {
        return;
      } finally {
        socket?.close();
      }
    }

    await Future.wait(
      networks.expand((n) => n.addresses).where(privateV4).take(8).map(probe),
    );
    return (await Future.wait(peers.values)).whereType<DlnaSpeaker>().toList();
  }

  Future<XmlDocument> _call(String action, [String args = '']) =>
      _request(_control, action: action, args: args);
  Future<void> play(LanAudio audio, Duration start) async {
    await _call(
      'SetAVTransportURI',
      '<CurrentURI>${audio.uri}</CurrentURI><CurrentURIMetaData/>',
    );
    if (audio.closed) return;
    if (start.inSeconds > 0) {
      String digits(int n) => n.toString().padLeft(2, '0');
      final time =
          '${digits(start.inHours)}:${digits(start.inMinutes % 60)}:${digits(start.inSeconds % 60)}';
      await _call('Seek', '<Unit>REL_TIME</Unit><Target>$time</Target>');
    }
    if (!audio.closed) await _call('Play', '<Speed>1</Speed>');
  }

  Future<Duration> position(LanAudio audio) async {
    final doc = await _call('GetPositionInfo');
    if (_field(doc, 'TrackURI') != audio.uri.toString()) {
      throw const FormatException();
    }
    final parts = _field(
      doc,
      'RelTime',
    ).split('.').first.split(':').map(int.parse).toList();
    if (parts.length != 3 ||
        parts.any((n) => n < 0) ||
        parts[0] > 72 ||
        parts[1] >= 60 ||
        parts[2] >= 60) {
      throw const FormatException();
    }
    return Duration(hours: parts[0], minutes: parts[1], seconds: parts[2]);
  }

  Future<bool> active() async => const {
    'PLAYING',
    'TRANSITIONING',
    'PAUSED_PLAYBACK',
  }.contains(_field(await _call('GetTransportInfo'), 'CurrentTransportState'));
  Future<void> stop() async {
    await _call('Stop');
  }
}
