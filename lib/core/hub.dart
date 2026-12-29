/// The home as the app sees it: devices, groups and live states, plus every
/// action the screens can take.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'connection.dart';
import 'effects.dart';
import 'models.dart';
import 'release_notes.dart';
import 'z2m_update.dart';
import 'scenes.dart';

class JoinEvent {
  JoinEvent(this.ieee, this.name, this.stage);
  final String ieee;
  String name;
  String stage; // joined, reading, ready, failed, unsupported
}

class Hub extends ChangeNotifier {
  Hub(this.prefs, {ReleaseNotes? notes, this.fetchReleases, this.loadUpdater, this.gap = const Duration(milliseconds: 180)}) : releaseNotes = notes ?? ReleaseNotes() {
    _order = prefs.getStringList('roomOrder') ?? [];
    _hidden = (prefs.getStringList('hiddenRooms') ?? []).toSet();
  }

  final SharedPreferences prefs;
  final ReleaseNotes releaseNotes;

  /// Reads the list of Zigbee2MQTT releases. Without it, none are looked up.
  final Future<String> Function(String url)? fetchReleases;

  /// Reads the program that updates Zigbee2MQTT, which the app carries along.
  final Future<String> Function()? loadUpdater;

  /// Pause between messages to one light, so a bulb gets each step.
  final Duration gap;

  Connection? _link;
  LinkStatus status = LinkStatus.offline;
  ServerAddress? address;

  List<Device> devices = [];
  List<Group> groups = [];
  Json info = {};
  final Map<String, Json> _states = {}; // by friendly name
  final Map<String, bool> _available = {};
  final Map<int, int> activeScene = {}; // group id → scene recalled last
  final List<JoinEvent> joins = [];
  bool _hasDevices = false, _hasGroups = false;

  /// Both have arrived, so the home can be shown without gaps.
  bool get loaded => _hasDevices && _hasGroups;

  final _notices = StreamController<String>.broadcast();
  Stream<String> get notices => _notices.stream;
  final _errors = StreamController<String>.broadcast(); // Z2M's own error log lines

  late List<String> _order;
  late Set<String> _hidden;

  // ---- Connecting ----

  Future<bool> connectSaved() async {
    final saved = prefs.getString('server');
    final url = saved == null ? null : Uri.tryParse(saved);
    if (url == null) return false;
    connect(ServerAddress(url, token: prefs.getString('token') ?? ''));
    return true;
  }

  void connect(ServerAddress a) {
    _link?.close();
    _clear();
    address = a;
    final link = Connection(a, onMessage: _onMessage, onStatus: (s) {
      status = s;
      if (s == LinkStatus.online) {
        prefs.setString('server', '${a.url}');
        prefs.setString('token', a.token);
      }
      notifyListeners();
    });
    _link = link;
    unawaited(link.open());
  }

  void disconnect({bool forget = false}) {
    _link?.close();
    _link = null;
    status = LinkStatus.offline;
    if (forget) {
      address = null;
      prefs.remove('server');
      prefs.remove('token');
      _clear();
    }
    notifyListeners();
  }

  void resume() {
    _link?.reconnectNow();
    askLights();
    askMeters();
    unawaited(checkZ2m());
  }

  // ---- Asking: most devices never say when something changed ----

  DateTime? _askedLights;
  Timer? _meterTimer;

  /// Read which lights are really on. Zigbee2MQTT only assumes it, unless a
  /// light reports by itself.
  void askLights() {
    final now = DateTime.now();
    if (!loaded || status != LinkStatus.online) return;
    if (_askedLights != null && now.difference(_askedLights!) < const Duration(minutes: 1)) return;
    _askedLights = now;
    unawaited(readLights([for (final d in devices) if (d.isLight) d]));
  }

  /// Read slow counters such as filter age and running time. Battery devices
  /// sleep and would not hear it.
  void askMeters() {
    if (!loaded || status != LinkStatus.online) return;
    unawaited(_ask([
      for (final d in devices)
        if (!d.isLight && d.isRouter)
          for (final e in d.exposes)
            if (e.readable && !e.settable && const {'device_age', 'filter_age', 'pm25'}.contains(e.name)) (d, e.property),
    ]));
  }

  /// Ask lights what they are really showing.
  Future<void> readLights(Iterable<Device> lights) async {
    for (final d in lights.toList()) {
      final look = {
        for (final e in [d.power, d.brightness, if (!d.hasColor) d.colorTemp])
          if (e != null && e.readable) e.property: '',
        if (d.hasColor) d.colorProperty!: '',
      };
      if (look.isEmpty) continue;
      if (_link?.isOpen != true) return;
      _link!.send('${d.name}/get', look);
      await Future<void>.delayed(gap);
    }
  }

  Future<void> _ask(List<(Device, String)> questions) async {
    for (final (d, property) in questions) {
      if (_link?.isOpen != true) return;
      _link!.send('${d.name}/get', {property: ''});
      await Future<void>.delayed(gap);
    }
  }

  void _onLoaded() {
    askLights();
    askMeters();
    unawaited(checkZ2m());
    _meterTimer ??= Timer.periodic(const Duration(minutes: 5), (_) {
      askMeters();
      checkZ2m();
    });
  }

  void _clear() {
    devices = [];
    groups = [];
    info = {};
    _hasDevices = _hasGroups = false;
    _askedLights = null;
    z2mUpdate = null;
    _checks.clear();
    _states.clear();
    _available.clear();
    activeScene.clear();
    joins.clear();
  }

  @override
  void dispose() {
    _link?.close();
    _link = null;
    _meterTimer?.cancel();
    _checks.clear();
    _notices.close();
    _errors.close();
    super.dispose();
  }

  // ---- Updating Zigbee2MQTT itself ----

  /// Set while the updater is in Zigbee2MQTT, with its last word.
  Z2mUpdate? z2mUpdate;
  String? _releases;
  DateTime? _askedReleases;

  List<Z2mRelease> get newerZ2m => _releases == null ? const [] : newerReleases(_releases!, info['version']);

  /// Looks for a new release, at most twice a day.
  Future<void> checkZ2m({bool now = false}) async {
    final last = _askedReleases;
    if (fetchReleases == null || (!now && last != null && DateTime.now().difference(last) < const Duration(hours: 12))) return;
    _askedReleases = DateTime.now();
    try {
      final list = await fetchReleases!(z2mReleasesUrl);
      newerReleases(list, '0.0.0'); // Only keep what can be read.
      _releases = list;
      notifyListeners();
    } catch (_) {
      // No internet: try again in a quarter of an hour.
      _askedReleases = DateTime.now().subtract(const Duration(hours: 11, minutes: 45));
      if (now) rethrow;
    }
  }

  /// Hands Zigbee2MQTT the updater and starts it. From then on the work goes
  /// on without the phone.
  Future<void> updateZ2m(String version) async {
    if (((info['config'] as Map?)?['advanced'] as Map?)?['enable_external_js'] == false) {
      throw RequestFailed('Zigbee2MQTT does not accept add-ons, which this needs. Turn on "Enable external JS" in its settings, or update it on the computer.');
    }
    final code = await loadUpdater!();
    await request('extension/save', {'name': updaterFile, 'code': code}, timeout: const Duration(seconds: 30));
    for (var i = 0; i < 50 && z2mUpdate == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final hello = z2mUpdate;
    if (hello == null) throw RequestFailed('The updater did not start in Zigbee2MQTT.');
    if (hello.blocked != null) {
      await dismissZ2mUpdate();
      throw RequestFailed(explainBlocked(hello.blocked));
    }
    _send('bridge/request/lantern_update/start', {'version': version});
  }

  /// Takes the updater out again once its result has been read.
  Future<void> dismissZ2mUpdate() async {
    _send('bridge/request/lantern_update/clear', const {});
    await request('extension/remove', {'name': updaterFile});
    z2mUpdate = null;
    notifyListeners();
  }

  // ---- Receiving ----

  void _onMessage(String topic, Object? payload) {
    final wasLoaded = loaded;
    switch (topic) {
      case 'bridge/devices':
        devices = [for (final d in payload as List) Device((d as Map).cast<String, dynamic>())]
            .where((d) => !d.isCoordinator)
            .toList()
          ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        _hasDevices = true;
      case 'bridge/groups':
        groups = [for (final g in payload as List) Group((g as Map).cast<String, dynamic>())];
        _hasGroups = true;
      case 'bridge/info':
        info = (payload as Map).cast<String, dynamic>();
      case updaterTopic:
        z2mUpdate = payload is Map ? Z2mUpdate(payload) : null;
      case 'bridge/event':
        _onEvent(payload as Map);
      case 'bridge/logging':
        if (payload is Map && payload['level'] == 'error') _errors.add('${payload['message']}');
        return;
      case 'bridge/response/device/ota_update/update':
      case 'bridge/response/device/ota_update/check':
        if (payload is Map && payload['status'] == 'error') _notices.add('${payload['error']}');
        return;
      default:
        if (topic.startsWith('bridge/')) return;
        if (topic.endsWith('/availability')) {
          _available[topic.substring(0, topic.length - 13)] = (payload is Map ? payload['state'] : payload) == 'online';
        } else if (payload is Map) {
          (_states[topic] ??= {}).addAll(payload.cast<String, dynamic>());
        } else {
          return;
        }
    }
    if (!wasLoaded && loaded) _onLoaded();
    notifyListeners();
  }

  void _onEvent(Map event) {
    final data = event['data'] as Map? ?? const {};
    final ieee = data['ieee_address'] as String?;
    if (ieee == null) return;
    final name = data['friendly_name'] as String? ?? ieee;
    final stage = switch ((event['type'], data['status'])) {
      ('device_joined', _) => 'joined',
      ('device_interview', 'started') => 'reading',
      ('device_interview', 'successful') => data['supported'] == false ? 'unsupported' : 'ready',
      ('device_interview', 'failed') => 'failed',
      _ => null,
    };
    if (stage == null) return;
    for (final j in joins) {
      if (j.ieee == ieee) {
        j.name = name;
        j.stage = stage;
        return;
      }
    }
    joins.insert(0, JoinEvent(ieee, name, stage));
  }

  // ---- Reading ----

  Json stateOf(Device d) => _states[d.name] ?? const {};
  bool? availability(Device d) => _available[d.name];
  Device? device(String ieee) {
    for (final d in devices) {
      if (d.ieee == ieee) return d;
    }
    return null;
  }

  Group? group(int id) {
    for (final g in groups) {
      if (g.id == id) return g;
    }
    return null;
  }

  bool isOn(Device d) => d.power != null && stateOf(d)[d.power!.property] == (d.power!.valueOn ?? 'ON');
  List<Device> members(Group g) => [for (final id in g.memberIds) ?device(id)];
  List<Device> controllable(Group g) => members(g).where((d) => d.switchable).toList();
  bool groupOn(Group g) => controllable(g).any(isOn);

  /// Some on, some off: a single switch cannot say which way it will go.
  bool groupMixed(Group g) => groupOn(g) && !controllable(g).every(isOn);

  /// Average brightness of the lights that are on, 1–254.
  double groupBrightness(Group g) {
    final lit = [
      for (final d in members(g))
        if (isOn(d) && d.brightness != null && stateOf(d)[d.brightness!.property] is num) (stateOf(d)[d.brightness!.property] as num).toDouble(),
    ];
    return lit.isEmpty ? 0 : lit.reduce((a, b) => a + b) / lit.length;
  }

  Map<int, Recipe> recipes(Group g) => decodeRecipes(((((info['config'] as Map?)?['groups'] as Map?)?['${g.id}']) as Map?)?[recipeOption]);

  UpdateInfo? update(Device d) => UpdateInfo.of(stateOf(d));
  List<Device> get withUpdates => devices.where((d) => update(d)?.pending ?? false).toList();

  // ---- Rooms on the home screen (this phone only) ----

  List<Group> get orderedGroups {
    int place(Group g) {
      final i = _order.indexOf('${g.id}');
      return i < 0 ? 1000 + g.id : i;
    }
    return [...groups]..sort((a, b) => place(a).compareTo(place(b)));
  }

  List<Group> get visibleGroups => orderedGroups.where((g) => !isHidden(g)).toList();
  bool isHidden(Group g) => _hidden.contains('${g.id}');
  void setHidden(Group g, bool hidden) {
    hidden ? _hidden.add('${g.id}') : _hidden.remove('${g.id}');
    prefs.setStringList('hiddenRooms', _hidden.toList());
    notifyListeners();
  }

  void setOrder(List<Group> order) {
    _order = [for (final g in order) '${g.id}'];
    prefs.setStringList('roomOrder', _order);
    notifyListeners();
  }

  // ---- Controlling ----

  void _send(String topic, Json payload) {
    try {
      _link == null ? throw RequestFailed('Not connected to Zigbee2MQTT.') : _link!.send(topic, payload);
    } on RequestFailed catch (e) {
      _notices.add(e.message);
    }
  }

  void _expect(Device d, Json change) {
    (_states[d.name] ??= {}).addAll({...change}..remove('transition'));
  }

  void _forgetScenes(Iterable<String> ieees) {
    final set = ieees.toSet();
    activeScene.removeWhere((id, _) => group(id)?.memberIds.any(set.contains) ?? true);
  }

  /// Set properties of one device as given.
  void setDevice(Device d, Json payload) {
    _dropChecks([d.ieee]);
    _send('${d.name}/set', payload);
    _expect(d, payload);
    _forgetScenes([d.ieee]);
    notifyListeners();
  }

  void refresh(Device d, String property) => _send('${d.name}/get', {property: ''});

  void setPower(Device d, bool on) => setDevice(d, {d.power!.property: (on ? d.power!.valueOn : d.power!.valueOff) ?? (on ? 'ON' : 'OFF')});

  void setGroup(Group g, Json payload) {
    _dropChecks(g.memberIds);
    _send('${g.name}/set', payload);
    for (final d in controllable(g)) {
      _expect(d, {
        if (payload['state'] != null) d.power!.property: payload['state'] == 'ON' ? (d.power!.valueOn ?? 'ON') : (d.power!.valueOff ?? 'OFF'),
        if (payload['brightness'] != null && d.brightness != null) d.brightness!.property: payload['brightness'],
      });
    }
    _forgetScenes(g.memberIds);
    notifyListeners();
  }

  void setGroupPower(Group g, bool on) {
    setGroup(g, {'state': on ? 'ON' : 'OFF'});
    _checkLater({for (final d in controllable(g)) d.ieee: on}, (d) => setPower(d, on));
  }

  final Map<String, int> _checks = {}; // ieee → latest check

  /// A room or scene command is sent once to all, and no light confirms it.
  /// So ask each light afterwards, and repeat it for any that missed it.
  void _checkLater(Map<String, bool> expected, void Function(Device) repeat, {Duration after = Duration.zero, bool Function(Device)? colorOk}) {
    final mine = {for (final i in expected.keys) i: _checks[i] = (_checks[i] ?? 0) + 1};
    bool current(String i) => _checks[i] == mine[i];
    unawaited(() async {
      await Future<void>.delayed(gap * 7 + after);
      final asked = [for (final i in expected.keys) if (current(i)) ?device(i)].where((d) => d.power?.readable ?? false).toList();
      await readLights(asked);
      await Future<void>.delayed(gap * 6);
      for (final d in asked) {
        if (current(d.ieee) && (isOn(d) != expected[d.ieee] || !(colorOk?.call(d) ?? true))) {
          repeat(d);
          await Future<void>.delayed(gap);
        }
      }
    }());
  }

  /// Models found to bring back a scene's brightness but not its color.
  final Set<String> _ignoreSceneColor = {};
  static String _kind(Device d) => '${d.vendor}/${d.model}'.toLowerCase();
  bool _followsScenes(Device d) => !const ['third reality/', 'ikea/'].any(_kind(d).startsWith) && !_ignoreSceneColor.contains(_kind(d));

  /// A newer command for a light makes waiting checks on it pointless.
  void _dropChecks(Iterable<String> ieees) {
    for (final i in ieees) {
      if (_checks.containsKey(i)) _checks[i] = _checks[i]! + 1;
    }
  }

  void everythingOff() {
    for (final d in devices.where((d) => d.isLight && isOn(d)).toList()) {
      setPower(d, false);
    }
  }

  void identify(Device d) => _send('${d.name}/set', d.effectValues.contains('blink') ? {'effect': 'blink'} : {'identify': 'identify'});

  final Map<String, int> _lookTurn = {};

  /// Give a light a whole look. A newer look for the same light replaces one
  /// still being sent.
  Future<void> applyLook(Device d, Look look, {num? transition, bool keepScene = false}) async {
    final turn = _lookTurn[d.ieee] = (_lookTurn[d.ieee] ?? 0) + 1;
    final running = stateOf(d)['effect'] as String?;
    if (!keepScene) {
      _dropChecks([d.ieee]);
      _forgetScenes([d.ieee]);
    }
    final messages = lookMessages(d, look, running: running, transition: transition);
    for (var i = 0; i < messages.length; i++) {
      if (i > 0) await Future<void>.delayed(gap);
      if (_lookTurn[d.ieee] != turn) return;
      _send('${d.name}/set', messages[i]);
      final expected = {...messages[i]}..remove('effect_color');
      if (expected.containsKey('effect') && !isAnimation(expected['effect'])) expected['effect'] = 'none';
      if (look.mired != null && look.effect == null) expected['color_mode'] = 'color_temp';
      if (look.xy != null && look.effect == null) expected['color_mode'] = 'xy';
      if (look.effect != null) expected[d.power!.property] = d.power!.valueOn ?? 'ON';
      _expect(d, expected);
      notifyListeners();
    }
  }

  /// Back to how a light was before it was tried out. A light that was off
  /// keeps the color it was last given, and would come on in that next time, so
  /// it gets its old color back before it goes off.
  Future<void> putBack(Device d, Look before) async {
    if (!before.on && isOn(d)) {
      final trying = applyLook(d, before.withEffect(null), transition: 0);
      final turn = _lookTurn[d.ieee];
      await trying;
      await Future<void>.delayed(gap * 2);
      if (_lookTurn[d.ieee] != turn) return;
    }
    await applyLook(d, before, transition: .3);
  }

  // ---- Scenes ----

  /// The scenes in the lights, plus any that only exist as a recipe because no
  /// light had room for them.
  List<SceneRef> scenes(Group g) {
    final stored = g.scenes;
    final known = {for (final s in stored) s.id};
    return [...stored, for (final e in recipes(g).entries) if (!known.contains(e.key)) SceneRef(e.key, e.value.name)]
      ..sort((a, b) => a.id.compareTo(b.id));
  }

  Future<void> recall(Group g, int sceneId) async {
    final recipe = recipes(g)[sceneId];
    // A running animation would play on over the scene.
    for (final d in members(g)) {
      final running = stateOf(d)['effect'];
      if (!isAnimation(running) || (recipe != null && !recipe.looks.containsKey(d.ieee))) continue;
      if (recipe?.looks[d.ieee]?.effect == running) continue;
      final stop = stopValue(d.effectValues, running as String);
      if (stop != null) {
        _send('${d.name}/set', {'effect': stop});
        _expect(d, {'effect': 'none'});
      }
    }
    await Future<void>.delayed(gap);
    _dropChecks(g.memberIds);
    final inLights = g.scenes.any((s) => s.id == sceneId);
    if (inLights) _send('${g.name}/set', {'scene_recall': sceneId});
    _forgetScenes(g.memberIds);
    activeScene[g.id] = sceneId;
    notifyListeners();
    if (recipe == null) {
      // Zigbee2MQTT only assumes what a scene did, and not every light does it.
      final turns = {for (final d in controllable(g)) d.ieee: _lookTurn[d.ieee]};
      await Future<void>.delayed(gap * 8);
      await readLights(controllable(g).where((d) => _lookTurn[d.ieee] == turns[d.ieee]));
      return;
    }

    for (final d in members(g)) {
      final look = recipe.looks[d.ieee];
      if (look == null) continue;
      final turn = _lookTurn[d.ieee] = (_lookTurn[d.ieee] ?? 0) + 1;
      final direct = !inLights || recipe.isDirect(d.ieee) || !_followsScenes(d);
      final animated = look.on && look.effect != null;
      if (!direct && !animated) continue;
      unawaited(() async {
        // A stored scene must land first, or it would stop the animation. A
        // light without one starts at once, together with the others.
        if (!direct) await Future<void>.delayed(gap * 3);
        if (_lookTurn[d.ieee] == turn) await applyLook(d, look, transition: recipe.transition, keepScene: true);
      }());
    }
    _checkLater(
      {for (final d in controllable(g)) if (recipe.looks[d.ieee] case final look?) d.ieee: look.on},
      (d) {
        final look = recipe.looks[d.ieee]!;
        // It heard the scene but kept its color: next time, set it at once.
        if (inLights && isOn(d) == look.on && !recipe.isDirect(d.ieee)) _ignoreSceneColor.add(_kind(d));
        unawaited(applyLook(d, look, transition: 1, keepScene: true));
      },
      after: Duration(seconds: recipe.transition),
      colorOk: (d) => recipe.looks[d.ieee]!.colorShownIn(d, stateOf(d)),
    );
  }

  int _freeSceneId(Group g) {
    final used = {for (final s in scenes(g)) s.id};
    var id = 1;
    while (used.contains(id)) {
      id++;
    }
    return id;
  }

  /// Writes a scene into the lights and its recipe into Zigbee2MQTT. Returns
  /// the names of lights that did not answer. One that answers but refuses,
  /// usually because its scene memory is full, is no failure: the app then sets
  /// it itself whenever the scene is used.
  Future<List<String>> saveScene(Group g, Recipe recipe, {int? id, void Function(double)? progress}) async {
    final sceneId = id ?? _freeSceneId(g);
    final targets = members(g).where((d) => d.switchable && recipe.looks.containsKey(d.ieee)).toList();
    final failed = <String>{};
    final refused = <String>{};
    final listener = _errors.stream.listen((line) {
      if (!line.contains("'scene_add'")) return;
      for (final d in targets) {
        if (!line.contains("to '${d.name}' failed")) continue;
        (line.contains('not successful') ? refused : failed).add(d.name);
      }
    });
    try {
      if (id != null) {
        // Also clears it from lights no longer in the scene: Zigbee2MQTT can
        // only remove a group's scene from all its lights at once.
        _link!.send('${g.name}/set', {'scene_remove': sceneId});
        await Future<void>.delayed(gap * 4);
      }
      for (var i = 0; i < targets.length; i++) {
        final d = targets[i];
        _link!.send('${d.name}/set', {
          'scene_add': sceneAddPayload(device: d, sceneId: sceneId, groupId: g.id, name: recipe.name, transition: recipe.transition, look: recipe.looks[d.ieee]!),
        });
        progress?.call((i + 1) / (targets.length + 1));
        await Future<void>.delayed(gap * 2);
      }
      // An unreachable light is only reported after Zigbee2MQTT gives up on it.
      await _until(
        () => failed.isNotEmpty || refused.length == targets.length || (group(g.id)?.scenes.any((s) => s.id == sceneId && s.name == recipe.name) ?? false),
        const Duration(seconds: 12),
      );
      await Future<void>.delayed(gap * 4);
      final direct = {for (final d in targets) if (refused.contains(d.name) || failed.contains(d.name)) d.ieee};
      await _storeRecipes(g, {...recipes(g), sceneId: recipe.withDirect(direct)});
      activeScene[g.id] = sceneId;
      notifyListeners();
      return failed.toList();
    } finally {
      await listener.cancel();
    }
  }

  Future<void> deleteScene(Group g, int sceneId) async {
    _link!.send('${g.name}/set', {'scene_remove': sceneId});
    final left = {...recipes(g)};
    if (left.remove(sceneId) != null) await _storeRecipes(g, left);
    activeScene.remove(g.id);
    notifyListeners();
  }

  Future<void> _storeRecipes(Group g, Map<int, Recipe> all) =>
      request('group/options', {'id': g.name, 'options': {recipeOption: encodeRecipes(all)}});

  Future<void> _until(bool Function() done, Duration limit) async {
    final end = DateTime.now().add(limit);
    while (!done() && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  // ---- Managing ----

  Future<Json> request(String path, Json payload, {Duration timeout = const Duration(seconds: 15)}) =>
      _link?.request(path, payload, timeout: timeout) ?? Future.error(RequestFailed('Not connected to Zigbee2MQTT.'));

  /// Seconds of 0 stop pairing. 254 is the longest Zigbee allows.
  Future<void> permitJoin(int seconds) => request('permit_join', {'time': seconds});

  Future<void> renameDevice(Device d, String to) async {
    await request('device/rename', {'from': d.name, 'to': to});
    if (_states.remove(d.name) case final s?) _states[to] = {...s, ...?_states[to]};
    if (_available.remove(d.name) case final a?) _available[to] = a;
    notifyListeners();
  }

  Future<void> removeDevice(Device d, {bool force = false}) =>
      request('device/remove', {'id': d.ieee, if (force) 'force': true}, timeout: const Duration(seconds: 30));

  /// Zigbee2MQTT would hand out the number of a deleted room again, and lights
  /// may still hold that room's scenes. So pick a number not used before.
  Future<int> addGroup(String name) async {
    final random = Random();
    int id;
    do {
      id = 1000 + random.nextInt(50000);
    } while (group(id) != null);
    return (await request('group/add', {'friendly_name': name, 'id': id}))['id'] as int;
  }

  Future<void> renameGroup(Group g, String to) => request('group/rename', {'from': g.name, 'to': to});
  Future<void> removeGroup(Group g) async {
    // Lights keep a deleted room's scenes, and have little room for others.
    for (final s in g.scenes) {
      _link?.send('${g.name}/set', {'scene_remove': s.id});
      await Future<void>.delayed(gap * 2);
    }
    await request('group/remove', {'id': g.name}, timeout: const Duration(seconds: 40));
  }

  Future<void> setMember(Group g, Device d, bool member) =>
      request('group/members/${member ? 'add' : 'remove'}', {'group': g.name, 'device': d.ieee}, timeout: const Duration(seconds: 25));

  Future<bool> checkUpdate(Device d) async =>
      (await request('device/ota_update/check', {'id': d.ieee}, timeout: const Duration(seconds: 90)))['update_available'] == true;

  /// Returns at once: progress arrives in the device's state, and a failure
  /// as a notice.
  void startUpdate(Device d) {
    _send('bridge/request/device/ota_update/update', {'id': d.ieee});
    final u = stateOf(d)['update'];
    _expect(d, {'update': {...?(u as Map?), 'state': 'updating', 'progress': 0}});
    notifyListeners();
  }

  String debugState(Device d) => const JsonEncoder.withIndent('  ').convert(stateOf(d));
}
