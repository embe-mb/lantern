import 'package:flutter_test/flutter_test.dart';
import 'package:lantern/core/connection.dart';
import 'package:lantern/core/hub.dart';
import 'package:lantern/core/scenes.dart';
import 'package:lantern/core/color.dart';
import 'package:lantern/core/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tool/mock_hub.dart' show MockHub;

/// The app's core against a pretend Zigbee2MQTT, over a real socket.
void main() {
  late MockHub server;
  late Hub hub;

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 300 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ok(), isTrue);
  }

  Future<Hub> open({String token = ''}) async {
    final h = Hub(await SharedPreferences.getInstance(), gap: const Duration(milliseconds: 15));
    h.connect(ServerAddress(Uri.parse('http://127.0.0.1:${server.port}'), token: token));
    return h;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    server = MockHub.load('test/fixtures/home.json');
    await server.start();
    hub = await open();
    await until(() => hub.loaded && hub.devices.every((d) => hub.stateOf(d).isNotEmpty));
  });
  tearDown(() async {
    hub.dispose();
    await server.stop();
  });

  Device dev(String n) => hub.devices.firstWhere((d) => d.name == n);
  Group room() => hub.group(1)!;

  test('an animated scene plays, with its brightness, and shows on a second phone', () async {
    final lamp = dev('Reading Lamp'), left = dev('Ceiling Left');
    final failed = await hub.saveScene(room(), Recipe(name: 'Campfire', looks: {
      lamp.ieee: const Look(effect: 'fireplace', speed: .8, brightness: 60, mired: 450),
      left.ieee: const Look(brightness: 30, xy: Xy(.55, .4)),
    }));
    expect(failed, isEmpty);
    final id = room().scenes.firstWhere((s) => s.name == 'Campfire').id;
    expect(id, 2, reason: 'scene 1 exists already');
    expect(server.scene(1, id, lamp.ieee), {'state': 'ON', 'brightness': 60, 'color_temp': 450});

    server.state('Reading Lamp').addAll({'state': 'OFF', 'effect': 'none', 'brightness': 1});
    final phone2 = await open();
    addTearDown(phone2.dispose);
    await until(() => phone2.loaded && phone2.recipes(phone2.group(1)!).isNotEmpty);
    await phone2.recall(phone2.group(1)!, id);
    await until(() => server.state('Reading Lamp')['effect'] == 'fireplace' && server.state('Reading Lamp')['brightness'] == 60);
    expect(server.state('Reading Lamp')['effect_speed'], .8);
    expect(server.state('Ceiling Left')['brightness'], 30);
  });

  test('a still scene stops a running animation', () async {
    final right = dev('Ceiling Right');
    expect(hub.stateOf(right)['effect'], 'underwater');
    await hub.saveScene(room(), Recipe(name: 'Calm', looks: {right.ieee: const Look(brightness: 100, mired: 400)}));
    await hub.recall(room(), hub.activeScene[1]!);
    await until(() => server.state('Ceiling Right')['effect'] == 'none' && server.state('Ceiling Right')['color_temp'] == 400);
  });

  test('a scene leaves the lights outside it alone', () async {
    final lamp = dev('Reading Lamp');
    await hub.saveScene(room(), Recipe(name: 'Lamp only', looks: {lamp.ieee: const Look(brightness: 9)}));
    await hub.recall(room(), hub.activeScene[1]!);
    await until(() => server.state('Reading Lamp')['brightness'] == 9);
    expect(server.state('Ceiling Right')['effect'], 'underwater');
  });

  test('editing replaces a scene and drops lights taken out of it', () async {
    final lamp = dev('Reading Lamp'), left = dev('Ceiling Left');
    await hub.saveScene(room(), Recipe(name: 'A', looks: {lamp.ieee: const Look(), left.ieee: const Look()}));
    final id = hub.activeScene[1]!;
    await hub.saveScene(room(), Recipe(name: 'B', looks: {lamp.ieee: const Look(brightness: 5)}), id: id);
    expect(server.scene(1, id, left.ieee), isNull);
    expect(server.scene(1, id, lamp.ieee)!['brightness'], 5);
    expect(room().scenes.where((s) => s.id == id).single.name, 'B');
    await hub.deleteScene(room(), id);
    await until(() => !hub.recipes(room()).containsKey(id) && room().scenes.every((s) => s.id != id));
  });

  test('a light that does not answer is named', () async {
    server.unreachable.add('Ceiling Left');
    final failed = await hub.saveScene(room(), Recipe(name: 'X', looks: {dev('Ceiling Left').ieee: const Look(), dev('Reading Lamp').ieee: const Look()}));
    expect(failed, ['Ceiling Left']);
  });

  test('a light with full scene memory still joins the scene', () async {
    server.sceneMemoryFull.add('Ceiling Left');
    final lamp = dev('Reading Lamp'), left = dev('Ceiling Left');
    final failed = await hub.saveScene(room(), Recipe(name: 'Mixed', looks: {lamp.ieee: const Look(brightness: 50), left.ieee: const Look(brightness: 70, mired: 400)}));
    expect(failed, isEmpty, reason: 'the app covers for it');
    final id = hub.activeScene[1]!;
    await until(() => hub.recipes(room())[id]?.direct?.contains(left.ieee) ?? false);
    expect(hub.recipes(room())[id]!.direct, {left.ieee});
    server.state('Ceiling Left').addAll({'state': 'OFF', 'brightness': 1});
    server.state('Reading Lamp').addAll({'state': 'OFF', 'brightness': 1});
    await hub.recall(room(), id);
    await until(() => server.state('Ceiling Left')['brightness'] == 70 && server.state('Ceiling Left')['state'] == 'ON');
    await until(() => server.state('Reading Lamp')['brightness'] == 50);
  });

  test('a light that ignores the color of a scene gets it anyway', () async {
    // One the app knows about, and one it has to find out about.
    for (final (name, groupId) in [('Hallway', 2), ('Ceiling Left', 1)]) {
      server.ignoresSceneColor.add(name);
      final light = dev(name);
      Group g() => hub.group(groupId)!;
      await hub.saveScene(g(), Recipe(name: 'Cleaning', looks: {light.ieee: const Look(brightness: 254, mired: 160)}));
      final cleaning = hub.activeScene[groupId]!;
      await hub.saveScene(g(), Recipe(name: 'Warm', looks: {light.ieee: const Look(brightness: 128, xy: Xy(.608, .3554))}));
      final warm = hub.activeScene[groupId]!;
      expect(hub.recipes(g())[warm]!.direct, isEmpty, reason: 'the light says it stored the scene');
      for (var i = 0; i < 2; i++) {
        await hub.recall(g(), cleaning);
        await until(() => server.really(name)['color_temp'] == 160 && server.really(name)['color_mode'] == 'color_temp');
        await hub.recall(g(), warm);
        await until(() => server.really(name)['color_mode'] == 'xy' && (server.really(name)['color'] as Map)['x'] == .608);
        expect(server.really(name)['brightness'], 128);
      }
    }
  });

  test('a new room never starts with the scenes of a deleted one', () async {
    final left = dev('Ceiling Left');
    Future<Group> make(String name) async {
      final id = await hub.addGroup(name);
      await until(() => hub.group(id) != null);
      await hub.setMember(hub.group(id)!, left, true);
      await until(() => hub.group(id)!.memberIds.contains(left.ieee));
      return hub.group(id)!;
    }

    final old = await make('Old room');
    await hub.saveScene(old, Recipe(name: 'Green', looks: {left.ieee: const Look(brightness: 90, xy: Xy(.17, .7))}));
    final scene = hub.group(old.id)!.scenes.single.id;
    await hub.removeGroup(hub.group(old.id)!);
    expect(server.scene(old.id, scene, left.ieee), isNull, reason: 'cleared from the light too');
    await until(() => hub.group(old.id) == null);
    final fresh = await make('New room');
    expect(fresh.id, isNot(old.id));
    expect(hub.scenes(fresh), isEmpty);
  });

  test('a light tried out while off keeps its old color', () async {
    final left = dev('Ceiling Left');
    server.state('Ceiling Left').addAll({'state': 'OFF', 'color_temp': 400, 'color_mode': 'color_temp', 'brightness': 77});
    server.publish('Ceiling Left', server.state('Ceiling Left'));
    await until(() => !hub.isOn(left) && hub.stateOf(left)['brightness'] == 77);
    final before = Look.fromState(left, hub.stateOf(left));
    await hub.applyLook(left, const Look(xy: Xy(.17, .7)));
    await until(() => server.state('Ceiling Left')['color_mode'] == 'xy');
    await hub.putBack(left, before);
    await until(() => server.state('Ceiling Left')['state'] == 'OFF');
    expect(server.state('Ceiling Left')['color_mode'], 'color_temp');
    expect(server.state('Ceiling Left')['color_temp'], 400);
    expect(server.state('Ceiling Left')['brightness'], 77);
  });

  test('after a scene made elsewhere the app shows what the light really does', () async {
    server.ignoresSceneColor.add('Ceiling Left');
    final left = dev('Ceiling Left');
    await hub.saveScene(room(), Recipe(name: 'Green', looks: {left.ieee: const Look(brightness: 90, xy: Xy(.17, .7))}));
    final id = hub.activeScene[1]!;
    await hub.request('group/options', {'id': 'Living Room', 'options': {'lantern_scenes': ''}});
    await until(() => hub.recipes(room()).isEmpty);
    await hub.applyLook(left, const Look(mired: 400));
    await until(() => server.really('Ceiling Left')['color_mode'] == 'color_temp');
    await hub.recall(room(), id);
    await until(() => hub.stateOf(left)['brightness'] == 90 && hub.stateOf(left)['color_mode'] == 'color_temp');
  });

  test('a light that follows scenes is not sent everything twice', () async {
    final left = dev('Ceiling Left');
    await hub.saveScene(room(), Recipe(name: 'Red', looks: {left.ieee: const Look(brightness: 90, xy: Xy(.6, .35))}));
    server.state('Ceiling Left').addAll({'brightness': 1, 'color_temp': 300, 'color_mode': 'color_temp'});
    server.received.clear();
    await hub.recall(room(), hub.activeScene[1]!);
    await Future<void>.delayed(const Duration(milliseconds: 1700));
    expect(server.received.where((m) => m.$1 == 'Ceiling Left/get'), isNotEmpty, reason: 'it was checked');
    expect(server.received.where((m) => m.$1 == 'Ceiling Left/set'), isEmpty);
  });

  test('a scene no light had room for still exists and works', () async {
    server.sceneMemoryFull.addAll(['Ceiling Left', 'Reading Lamp', 'Ceiling Right']);
    await hub.saveScene(room(), Recipe(name: 'Homeless', looks: {dev('Ceiling Left').ieee: const Look(brightness: 33)}));
    final s = hub.scenes(room()).firstWhere((s) => s.name == 'Homeless');
    expect(room().scenes.any((x) => x.id == s.id), isFalse);
    await hub.recall(room(), s.id);
    await until(() => server.state('Ceiling Left')['brightness'] == 33);
  });

  test('a light that missed the room switch is switched after all', () async {
    hub.setGroupPower(room(), false);
    await until(() => server.state('Ceiling Left')['state'] == 'OFF');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    server.missesRoomCommands.add('Ceiling Left');
    server.received.clear();
    hub.setGroupPower(room(), true);
    await until(() => server.received.any((m) => m.$1 == 'Ceiling Left/set' && (m.$2 as Map)['state'] == 'ON'));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(server.received.where((m) => m.$1.endsWith('/set')).map((m) => m.$1), ['Living Room/set', 'Ceiling Left/set'], reason: 'only the one that missed it');
    expect(hub.isOn(dev('Ceiling Left')), isTrue);
  });

  test('a check never undoes something newer', () async {
    server.missesRoomCommands.add('Ceiling Left');
    hub.setGroupPower(room(), false);
    hub.setPower(dev('Ceiling Left'), true);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(server.state('Ceiling Left')['state'], 'ON');
  });

  test('only the newest of two quick looks is finished', () async {
    final lamp = dev('Reading Lamp');
    final first = hub.applyLook(lamp, const Look(effect: 'candle', brightness: 200));
    await hub.applyLook(lamp, const Look(effect: 'opal', brightness: 50));
    await first;
    await until(() => server.state('Reading Lamp')['brightness'] == 50);
    expect(server.state('Reading Lamp')['effect'], 'opal');
  });

  test('renaming keeps the state, and a refusal is explained', () async {
    await hub.renameDevice(dev('Desk'), 'Study');
    await until(() => hub.devices.any((d) => d.name == 'Study'));
    expect(hub.stateOf(dev('Study'))['state'], 'ON');
    await expectLater(hub.renameDevice(dev('Study'), 'Hallway'), throwsA(isA<RequestFailed>().having((e) => e.message, 'message', contains('already in use'))));
  });

  test('a wrong token is reported, not retried', () async {
    final locked = MockHub.load('test/fixtures/home.json', token: 'secret');
    await locked.start();
    addTearDown(locked.stop);
    final h = Hub(await SharedPreferences.getInstance());
    addTearDown(h.dispose);
    h.connect(ServerAddress(Uri.parse('http://127.0.0.1:${locked.port}'), token: 'wrong'));
    await until(() => h.status == LinkStatus.unauthorized);
    h.connect(ServerAddress(Uri.parse('http://127.0.0.1:${locked.port}'), token: 'secret'));
    await until(() => h.loaded);
  });

  group('updating Zigbee2MQTT', () {
    String releases(List<String> versions) => '[${versions.map((v) => '{"tag_name":"$v","html_url":"https://x/$v","body":"","draft":false,"prerelease":false}').join(',')}]';
    Future<Hub> updatable() async {
      server.updateStep = const Duration(milliseconds: 60);
      (server.home['info'] as Json)['version'] = '2.13.0';
      final h = Hub(await SharedPreferences.getInstance(), fetchReleases: (_) async => releases(['2.14.0', '3.0.0', '2.14.4', '2.13.0']), loadUpdater: () async => 'code');
      addTearDown(h.dispose);
      h.connect(ServerAddress(Uri.parse('http://127.0.0.1:${server.port}')));
      await until(() => h.newerZ2m.isNotEmpty);
      return h;
    }

    test('goes through, and the updater is taken out again', () async {
      final h = await updatable();
      expect(h.newerZ2m.map((r) => r.version), ['3.0.0', '2.14.4', '2.14.0']);
      await h.updateZ2m('2.14.4');
      await until(() => h.z2mUpdate!.switching);
      for (var i = 0; i < 60 && !h.z2mUpdate!.done; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(h.z2mUpdate!.done, isTrue);
      expect(h.info['version'], '2.14.4');
      expect(h.newerZ2m.single.version, '3.0.0');
      await h.dismissZ2mUpdate();
      expect(h.z2mUpdate, isNull);
      expect(server.received.map((r) => r.$1), containsAllInOrder(['bridge/request/extension/save', 'bridge/request/lantern_update/start', 'bridge/request/extension/remove']));
    });
    test('explains why it cannot, and leaves nothing behind', () async {
      server.updateBlocked = 'container';
      final h = await updatable();
      await expectLater(h.updateZ2m('2.14.4'), throwsA(predicate((e) => '$e'.contains('Docker'))));
      expect(h.z2mUpdate, isNull);
      expect(server.received.map((r) => r.$1), isNot(contains('bridge/request/lantern_update/start')));
      expect(server.received.last.$1, 'bridge/request/extension/remove');
    });
  });
}
