/// The WebSocket Zigbee2MQTT's own web page uses. Going through it means no
/// broker password, no Home Assistant and nothing extra to install.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'models.dart';

class ServerAddress {
  const ServerAddress(this.url, {this.token = ''});
  final Uri url; // http(s)://host:port/base
  final String token;

  /// Accepts what people type: "192.168.1.5", "pi.local:8080", a pasted URL.
  static Uri? parse(String text) {
    var t = text.trim();
    if (t.isEmpty) return null;
    final hasScheme = RegExp(r'^(https?|wss?)://', caseSensitive: false).hasMatch(t);
    if (!hasScheme) t = 'http://$t';
    final u = Uri.tryParse(t);
    if (u == null || u.host.isEmpty) return null;
    final secure = u.scheme == 'https' || u.scheme == 'wss';
    // A full link says what it means; a bare name gets Z2M's default port.
    final port = u.hasPort ? u.port : (hasScheme && secure ? 443 : (hasScheme ? 80 : 8080));
    var path = u.path.replaceAll(RegExp(r'/+$'), '');
    if (path.endsWith('/api')) path = path.substring(0, path.length - 4);
    return Uri(scheme: secure ? 'https' : 'http', host: u.host, port: port, path: path);
  }

  Uri get socket => Uri(
        scheme: url.scheme == 'https' ? 'wss' : 'ws',
        host: url.host,
        port: url.port,
        path: '${url.path}/api',
        queryParameters: token.isEmpty ? null : {'token': token},
      );

  String get label => '${url.host}:${url.port}${url.path}';
}

enum LinkStatus { connecting, online, offline, unauthorized }

class RequestFailed implements Exception {
  RequestFailed(this.message);
  final String message;
  @override
  String toString() => message;
}

class Connection {
  Connection(this.address, {required this.onMessage, required this.onStatus});

  final ServerAddress address;
  final void Function(String topic, Object? payload) onMessage;
  final void Function(LinkStatus) onStatus;

  WebSocket? _socket;
  Timer? _retry;
  bool _closed = false;
  int _attempt = 0;
  int _generation = 0;
  final Map<String, Completer<Json>> _waiting = {};
  final String _session = Random().nextInt(1 << 32).toRadixString(36);
  int _next = 0;

  bool get isOpen => _socket != null;

  Future<void> open() async {
    _retry?.cancel();
    if (_closed || _socket != null) return;
    final mine = ++_generation;
    onStatus(LinkStatus.connecting);
    try {
      final socket = await WebSocket.connect('${address.socket}').timeout(const Duration(seconds: 8));
      if (_closed || mine != _generation) {
        unawaited(socket.close());
        return;
      }
      socket.pingInterval = const Duration(seconds: 15);
      _socket = socket;
      socket.listen(_receive, onDone: () => _lost(socket), onError: (_) => _lost(socket), cancelOnError: true);
    } catch (_) {
      if (mine == _generation) _scheduleRetry();
    }
  }

  void _receive(dynamic data) {
    // Messages already on their way still arrive after closing.
    if (_closed || data is! String) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(data);
    } catch (_) {
      return;
    }
    if (decoded is! Map || decoded['topic'] is! String) return;
    if (_attempt != -1) {
      _attempt = -1;
      onStatus(LinkStatus.online);
    }
    final topic = decoded['topic'] as String;
    final payload = decoded['payload'];
    if (topic.startsWith('bridge/response/') && payload is Map) {
      final waiter = _waiting.remove(payload['transaction']);
      if (waiter != null) {
        if (payload['status'] == 'ok') {
          waiter.complete((payload['data'] as Map? ?? const {}).cast<String, dynamic>());
        } else {
          waiter.completeError(RequestFailed(payload['error'] as String? ?? 'Zigbee2MQTT refused the request.'));
        }
        return;
      }
    }
    onMessage(topic, payload);
  }

  void _lost(WebSocket socket) {
    if (!identical(socket, _socket)) return;
    _socket = null;
    for (final w in _waiting.values) {
      w.completeError(RequestFailed('The connection to Zigbee2MQTT was lost.'));
    }
    _waiting.clear();
    if (_closed) return;
    if (socket.closeCode == 4401) {
      onStatus(LinkStatus.unauthorized);
      return;
    }
    if (_attempt == -1) _attempt = 0;
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_closed) return;
    onStatus(LinkStatus.offline);
    if (_attempt < 0) _attempt = 0;
    final wait = Duration(seconds: min(20, 1 << min(_attempt, 5)));
    _attempt++;
    _retry = Timer(wait, open);
  }

  void reconnectNow() {
    if (_socket == null) {
      _attempt = 0;
      unawaited(open());
    }
  }

  void send(String topic, Object? payload) {
    final s = _socket;
    if (s == null) throw RequestFailed('Not connected to Zigbee2MQTT.');
    s.add(jsonEncode({'topic': topic, 'payload': payload}));
  }

  Future<Json> request(String path, Json payload, {Duration timeout = const Duration(seconds: 15)}) {
    final id = 'lantern-$_session-${_next++}';
    final done = Completer<Json>();
    _waiting[id] = done;
    try {
      send('bridge/request/$path', {...payload, 'transaction': id});
    } catch (e) {
      _waiting.remove(id);
      return Future.error(e);
    }
    return done.future.timeout(timeout, onTimeout: () {
      _waiting.remove(id);
      throw RequestFailed('Zigbee2MQTT did not answer in time.');
    });
  }

  void close() {
    _closed = true;
    _retry?.cancel();
    final s = _socket;
    _socket = null;
    for (final w in _waiting.values) {
      w.completeError(RequestFailed('Disconnected.'));
    }
    _waiting.clear();
    s?.close();
  }
}
