/// Looks for Zigbee2MQTT on the phone's own network.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Tries port 8080 on every address of each local /24, and yields those where
/// Zigbee2MQTT answers.
Stream<Uri> findServers({int port = 8080}) {
  final out = StreamController<Uri>();
  Future<void> sweep() async {
    final hosts = <String>{};
    for (final nic in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      for (final a in nic.addresses) {
        final p = a.address.split('.').map(int.parse).toList();
        // Home ranges only: never sweep a carrier's or VPN's network.
        final private = p[0] == 10 || (p[0] == 172 && p[1] >= 16 && p[1] < 32) || (p[0] == 192 && p[1] == 168);
        if (!private) continue;
        for (var i = 1; i < 255; i++) {
          hosts.add('${p[0]}.${p[1]}.${p[2]}.$i');
        }
      }
    }
    final queue = hosts.iterator;
    Future<void> worker() async {
      while (!out.isClosed && queue.moveNext()) {
        final host = queue.current;
        if (await _isZigbee2mqtt(host, port) && !out.isClosed) out.add(Uri(scheme: 'http', host: host, port: port));
      }
    }
    await Future.wait([for (var i = 0; i < 48; i++) worker()]);
  }

  unawaited(sweep().catchError((Object _) {}).whenComplete(out.close));
  return out.stream;
}

Future<bool> _isZigbee2mqtt(String host, int port) async {
  try {
    final probe = await Socket.connect(host, port, timeout: const Duration(milliseconds: 600));
    probe.destroy();
    final ws = await WebSocket.connect('ws://$host:$port/api').timeout(const Duration(seconds: 3));
    try {
      final first = await ws.first.timeout(const Duration(seconds: 3));
      final m = jsonDecode(first as String);
      return m is Map && '${m['topic']}'.startsWith('bridge/');
    } on StateError {
      return ws.closeCode == 4401; // It is there, but wants a token.
    } finally {
      unawaited(ws.close());
    }
  } catch (_) {
    return false;
  }
}
