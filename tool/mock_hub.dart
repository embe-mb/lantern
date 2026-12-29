/// A pretend Zigbee2MQTT for tests and for trying the app without a network:
///   dart run tool/mock_hub.dart [port]
/// It copies the real one's behavior where the app depends on it, including
/// the parts that surprise: a plain color stops an animation, starting an
/// animation resets the brightness, and scenes drop animations.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

typedef Json = Map<String, dynamic>;

class MockHub {
  MockHub(this.home, {this.token});
  final Json home;
  final String? token;
  late HttpServer _server;
  final _clients = <WebSocket>[];
  final List<(String, dynamic)> received = [];
  final Map<String, Json> _scenes = {}; // "group/scene/ieee" → stored state
  final Set<String> unreachable = {};
  final Set<String> sceneMemoryFull = {};

  /// Lights that miss room commands. As with the real one, their published
  /// state is then wrong until they are asked.
  final Set<String> missesRoomCommands = {};
  final Map<String, Json> _truth = {};

  /// Lights that take a scene but bring back only its brightness, as Third
  /// Reality bulbs do. The published state claims the color changed as well.
  final Set<String> ignoresSceneColor = {};

  /// Why the updater cannot work here, and whether the new version starts.
  String? updateBlocked;
  bool updateFails = false;
  Duration updateStep = const Duration(seconds: 2);
  Json? _updater;

  Future<void> _updateSelf(String to) async {
    final info = home['info'] as Json, from = info['version'];
    void say(Json s) => publish('bridge/lantern_update', _updater = {'from': from, 'to': to, 'blocked': null, ...s});
    for (final step in ['download', 'install', 'build']) {
      say({'phase': 'preparing', 'step': step});
      await Future<void>.delayed(updateStep);
    }
    say({'phase': 'switching'});
    _down = true;
    for (final c in [..._clients]) {
      await c.close();
    }
    await Future<void>.delayed(updateStep);
    if (!updateFails) info['version'] = to;
    _updater = {'from': from, 'to': to, 'blocked': null, if (updateFails) ...{'phase': 'failed', 'error': 'Version $from was put back.'} else 'phase': 'done'};
    _down = false;
  }

  bool _down = false;

  int get port => _server.port;
  List get devices => home['devices'] as List;
  List get groups => home['groups'] as List;
  Json get states => home['states'] as Json;
  Json state(String name) => states[name] as Json;

  /// What the light is really doing, whatever was published.
  Json really(String name) => {...state(name), ...?_truth[name]};
  Json? scene(int group, int id, String ieee) => _scenes['$group/$id/$ieee'];

  static MockHub load(String file, {String? token}) => MockHub(jsonDecode(File(file).readAsStringSync()) as Json, token: token);

  Future<void> start([int port = 0]) async {
    _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    _server.listen((r) async {
      if (r.uri.path != '/api' || _down) {
        r.response.statusCode = 404;
        return r.response.close();
      }
      final ws = await WebSocketTransformer.upgrade(r);
      if (token != null && r.uri.queryParameters['token'] != token) return ws.close(4401, 'Unauthorized');
      _clients.add(ws);
      ws.listen((m) {
        final j = jsonDecode(m as String) as Json;
        received.add((j['topic'] as String, j['payload']));
        _handle(j['topic'] as String, j['payload']);
      }, onDone: () => _clients.remove(ws));
      void one(String t, Object? p) => ws.add(jsonEncode({'topic': t, 'payload': p}));
      one('bridge/state', {'state': 'online'});
      one('bridge/info', home['info']);
      one('bridge/devices', devices);
      one('bridge/groups', groups);
      if (_updater != null) one('bridge/lantern_update', _updater);
      states.forEach(one);
    });
  }

  Future<void> stop() async {
    // Forget them first: a message still coming in must not be answered.
    final clients = [..._clients];
    _clients.clear();
    for (final c in clients) {
      await c.close();
    }
    await _server.close(force: true);
  }

  void publish(String topic, Object? payload) {
    for (final c in _clients.where((c) => c.readyState == WebSocket.open)) {
      c.add(jsonEncode({'topic': topic, 'payload': payload}));
    }
  }

  Json? _device(Object? key) => devices.cast<Json?>().firstWhere((d) => d!['friendly_name'] == key || d['ieee_address'] == key, orElse: () => null);
  Json? _group(Object? key) => groups.cast<Json?>().firstWhere((g) => g!['friendly_name'] == key || '${g['id']}' == '$key', orElse: () => null);
  List<Json> _members(Json g) => [for (final m in g['members'] as List) ?_device((m as Map)['ieee_address'])];
  bool _hue(Json d) => (d['definition'] as Map)['vendor'] == 'Philips';

  void _handle(String topic, dynamic payload) {
    if (topic.startsWith('bridge/request/')) return _request(topic.substring(15), payload as Json);
    if (topic.endsWith('/get')) {
      final n = topic.substring(0, topic.length - 4);
      if (_truth.remove(n) case final t?) state(n).addAll(t);
      if (states.containsKey(n)) publish(n, state(n));
      return;
    }
    if (!topic.endsWith('/set')) return;
    final name = topic.substring(0, topic.length - 4);
    final g = _group(name);
    if (g != null) return _setGroup(g, payload as Json);
    final d = _device(name);
    if (d != null) _set(d, payload as Json);
  }

  void _setGroup(Json g, Json p) {
    final gid = g['id'] as int;
    if (p['scene_recall'] case final int id) {
      for (final d in _members(g)) {
        final s = scene(gid, id, d['ieee_address'] as String);
        if (s == null) continue;
        final n = d['friendly_name'] as String;
        if (ignoresSceneColor.contains(n)) _truth[n] ??= {for (final k in ['color', 'color_temp', 'color_mode']) k: state(n)[k]};
        _change(d, s);
      }
    } else if (p['scene_remove'] case final int id) {
      _scenes.removeWhere((k, _) => k.startsWith('$gid/$id/'));
      (g['scenes'] as List).removeWhere((s) => (s as Map)['id'] == id);
      publish('bridge/groups', groups);
    } else {
      for (final d in _members(g)) {
        final n = d['friendly_name'] as String;
        if (missesRoomCommands.contains(n)) _truth[n] = {'state': state(n)['state']};
        _set(d, p, room: true);
      }
    }
  }

  void _set(Json d, Json p, {bool room = false}) {
    final name = d['friendly_name'] as String;
    if (!room) _truth.remove(name);
    if (unreachable.contains(name)) {
      return publish('bridge/logging', {'level': 'error', 'message': "Publish 'set' '${p.keys.first}' to '$name' failed: 'Error: timeout'"});
    }
    if (p['scene_add'] case final Json s) {
      if (sceneMemoryFull.contains(name)) {
        return publish('bridge/logging', {'level': 'error', 'message': "Publish 'set' 'scene_add' to '$name' failed: 'Error: Scene add not successful ('INSUFFICIENT_SPACE')'"});
      }
      final g = _group(s['group_id'])!;
      _scenes['${s['group_id']}/${s['ID']}/${d['ieee_address']}'] = {
        for (final k in ['state', 'brightness', 'color', 'color_temp']) k: ?s[k],
      };
      final list = g['scenes'] as List..removeWhere((x) => (x as Map)['id'] == s['ID']);
      list.add({'id': s['ID'], 'name': s['name']});
      return publish('bridge/groups', groups);
    }
    final change = {...p}..remove('transition');
    if (_hue(d)) {
      if (p['effect_color'] != null) {
        change.remove('effect_color');
        change['color'] = p['effect_color'];
      } else if (p['effect'] != null) {
        final stops = const ['none', 'stop_hue_effect', 'stop_effect', 'finish_effect'].contains(p['effect']);
        change['effect'] = stops ? 'none' : p['effect'];
        if (!stops) change.addAll({'state': 'ON', 'brightness': 120});
      }
      // The bug the app works around: a plain color ends the animation.
      if (p['color'] != null || p['color_temp'] != null) change['effect'] = 'none';
    }
    _change(d, change);
  }

  void _change(Json d, Json change) {
    final s = state(d['friendly_name'] as String)..addAll(change);
    if (change['color_temp'] != null) s['color_mode'] = 'color_temp';
    if (change['color'] != null) s['color_mode'] = 'xy';
    publish(d['friendly_name'] as String, s);
  }

  void _request(String path, Json p) {
    void answer(Object? data, [String? error]) => publish('bridge/response/$path', {
          'data': data ?? {},
          'status': error == null ? 'ok' : 'error',
          'error': ?error,
          'transaction': ?p['transaction'],
        });
    switch (path) {
      case 'group/options':
        final g = _group(p['id']);
        if (g == null) return answer(null, "Group '${p['id']}' does not exist");
        final config = ((home['info'] as Map)['config'] as Map)['groups'] as Map;
        (config['${g['id']}'] as Map).addAll(p['options'] as Map);
        publish('bridge/info', home['info']);
        answer({'id': p['id']});
      case 'group/add':
        final id = p['id'] as int? ?? groups.fold<int>(0, (m, g) => (g as Map)['id'] as int > m ? g['id'] as int : m) + 1;
        groups.add(<String, dynamic>{'id': id, 'friendly_name': p['friendly_name'], 'members': <dynamic>[], 'scenes': <dynamic>[]});
        (((home['info'] as Map)['config'] as Map)['groups'] as Map)['$id'] = <String, dynamic>{'friendly_name': p['friendly_name']};
        publish('bridge/groups', groups);
        answer({'id': id});
      case 'group/remove':
        groups.remove(_group(p['id']));
        publish('bridge/groups', groups);
        answer({});
      case 'group/members/add' || 'group/members/remove':
        final list = _group(p['group'])!['members'] as List..removeWhere((m) => (m as Map)['ieee_address'] == p['device']);
        if (path.endsWith('add')) {
          list.add({'ieee_address': p['device'], 'endpoint': 11});
          // Scenes a light kept from a deleted room with this number return.
          final g = _group(p['group'])!, shown = g['scenes'] as List;
          for (final k in _scenes.keys) {
            final [gid, sid, ieee] = k.split('/');
            if (gid == '${g['id']}' && ieee == p['device'] && !shown.any((s) => '${(s as Map)['id']}' == sid)) shown.add({'id': int.parse(sid), 'name': 'Leftover'});
          }
        }
        publish('bridge/groups', groups);
        answer({});
      case 'device/rename' || 'group/rename':
        final e = path.startsWith('device') ? _device(p['from'])! : _group(p['from'])!;
        if (_device(p['to']) != null) return answer(null, "friendly_name '${p['to']}' is already in use");
        e['friendly_name'] = p['to'];
        if (states.remove(p['from']) case final s?) states[p['to'] as String] = s;
        publish('bridge/devices', devices);
        publish('bridge/groups', groups);
        answer({});
      case 'extension/save':
        publish('bridge/lantern_update', _updater ??= {'phase': 'idle', 'blocked': updateBlocked});
        answer({});
      case 'extension/remove':
        _updater = null;
        answer({});
      case 'lantern_update/start':
        unawaited(_updateSelf('${p['version']}'));
      case 'lantern_update/clear':
        publish('bridge/lantern_update', '');
      case 'permit_join':
        answer({'time': p['time']});
      case 'device/ota_update/check':
        answer({'id': p['id'], 'update_available': false});
      case 'device/ota_update/update':
        final d = _device(p['id'])!;
        var progress = 0;
        Timer.periodic(const Duration(milliseconds: 500), (t) {
          progress += 4;
          final done = progress >= 100;
          if (done) t.cancel();
          _change(d, {'update': {...state(d['friendly_name'] as String)['update'] as Map, 'state': done ? 'idle' : 'updating', 'progress': progress, 'remaining': (100 - progress) * 12}});
        });
      default:
        answer(null, 'The pretend hub cannot do $path');
    }
  }
}

Future<void> main(List<String> args) async {
  final hub = MockHub.load('test/fixtures/home.json');
  await hub.start(args.isEmpty ? 8080 : int.parse(args.first));
  stdout.writeln('Pretend Zigbee2MQTT on port ${hub.port}');
}
