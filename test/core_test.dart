import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lantern/core/color.dart';
import 'package:lantern/core/connection.dart';
import 'package:lantern/core/models.dart';
import 'package:lantern/core/release_notes.dart';
import 'package:lantern/core/scenes.dart';
import 'package:lantern/core/z2m_update.dart';

import '../tool/mock_hub.dart' show MockHub;

void main() {
  final home = MockHub.load('test/fixtures/home.json');
  Device dev(String n) => Device(home.devices.cast<Json>().firstWhere((d) => d['friendly_name'] == n));
  final hue = File('test/fixtures/hue_notes.html').readAsStringSync();
  final ikea = File('test/fixtures/ikea_notes.html').readAsStringSync();
  final third = File('test/fixtures/third_reality_notes.html').readAsStringSync();
  Json product(int pid, String name) => {'vid': 4476, 'pid': pid, 'name': name, 'partNumber': 'LED$pid'};
  final asked = <String>{};
  ReleaseNotes everything({List index = const [], List older = const []}) => ReleaseNotes(fetch: (u) async {
        asked.add(u);
        if (u == hueNotesUrl) return hue;
        if (u == ikeaNotesUrl) return ikea;
        if (u == thirdRealityNotesUrl) return third;
        if (u == firmwareIndexUrls.first) return jsonEncode(index);
        if (u == firmwareIndexUrls.last) return jsonEncode(older);
        final path = u.substring(matterLedgerUrl.length);
        return jsonEncode(switch (path) {
          '/models/4476' => {'vendorProducts': {'products': [product(1, 'KAJPLATS E27 CWS globe 1055lm'), product(2, 'KAJPLATS E27 WS globe 470lm')]}},
          '/versions/4476/1' => {'modelVersions': {'softwareVersions': [16842752, 16908288]}},
          '/versions/4476/1/16908288' => {'modelVersion': {'softwareVersionString': '1.2.0', 'releaseNotesUrl': ''}},
          _ => throw StateError('not expected: $u'),
        });
      });
  ReleaseNotes notes() => ReleaseNotes(fetch: (u) async => u == hueNotesUrl ? hue : ikea);

  group('addresses', () {
    String? parse(String s) => ServerAddress.parse(s)?.toString();
    test('are read the way people type them', () {
      expect(parse('192.168.1.5'), 'http://192.168.1.5:8080');
      expect(parse('pi.local:9000/'), 'http://pi.local:9000');
      expect(parse('https://z.example.org/z2m/'), 'https://z.example.org:443/z2m'.replaceFirst(':443', ''));
      expect(parse('   '), isNull);
    });
    test('make the socket address', () {
      final a = ServerAddress(ServerAddress.parse('https://z.example.org/z2m')!, token: 'a b&c');
      expect('${a.socket}', startsWith('wss://z.example.org'));
      expect(a.socket.path, '/z2m/api');
      expect(a.socket.queryParameters['token'], 'a b&c');
    });
  });

  test('colors survive the trip to xy and back', () {
    for (final c in const [Color(0xFFFF0000), Color(0xFF00FF00), Color(0xFF3060FF), Color(0xFFFFC080)]) {
      final back = xyToColor(colorToXy(c));
      expect(back.r, closeTo(c.r, .02));
      expect(back.g, closeTo(c.g, .02));
      expect(back.b, closeTo(c.b, .02));
    }
  });

  group('looks', () {
    test('an animation never shares a message with a color or brightness', () {
      final m = lookMessages(dev('Reading Lamp'), const Look(brightness: 90, xy: Xy(.6, .3), effect: 'candle', speed: .3, tint: true));
      expect(m, [
        {'effect': 'candle', 'effect_speed': .3},
        {'effect_color': {'x': .6, 'y': .3}, 'effect_speed': .3},
        {'brightness': 90},
      ]);
    });
    test('a plain color first stops a running animation', () {
      final m = lookMessages(dev('Reading Lamp'), const Look(mired: 400), running: 'candle');
      expect(m.first, {'effect': 'stop_hue_effect'});
      expect(m.last['color_temp'], 400);
    });
    test('off is only off', () => expect(lookMessages(dev('Desk'), const Look(on: false)), [{'state': 'OFF'}]));
    test('a bulb without candle gets its color', () {
      final l = const Look(effect: 'candle', mired: 450).fitTo(dev('Desk'));
      expect(l.effect, isNull);
      expect(l.xy, isNotNull);
    });
    test('recipes survive storage, and damage is ignored', () {
      final r = decodeRecipes(encodeRecipes({3: const Recipe(name: 'Émber', transition: 5, looks: {'0x1': Look(effect: 'opal', speed: .25, brightness: 7, xy: Xy(.2, .3), tint: true), '0x2': Look(on: false)})}))[3]!;
      expect(r.name, 'Émber');
      expect(r.transition, 5);
      expect(r.looks['0x1']!.toJson(), {'s': 1, 'b': 7, 'x': [.2, .3], 'e': 'opal', 'v': .25, 'c': 1});
      expect(r.looks['0x2']!.on, isFalse);
      expect(decodeRecipes('{broken'), isEmpty);
      expect(decodeRecipes(null), isEmpty);
    });
  });

  group('release notes', () {
    UpdateInfo info(String n) => UpdateInfo.of(home.state(n))!;
    test('match the bulb\'s hardware, only newer versions', () async {
      final n = await notes().lookUp(dev('Ceiling Left'), info('Ceiling Left')); // 100b-129 on 1.126.9
      expect(n.entries.map((e) => e.versions.first), ['1.164.3', '1.164.2']);
      expect(n.entries.first.changes, contains('Added support for Backup and Restore'));
      expect(n.text, isEmpty, reason: '"Version: 18.0" says nothing');
      final m = await notes().lookUp(dev('Reading Lamp'), info('Reading Lamp')); // 100b-112 on 1.163.1
      expect(m.entries.single.versions, ['1.163.6']);
    });
    test('the 67.x series is not newer than 1.x', () {
      final all = parseHueNotes(hue);
      expect(selectNewer(all, '100b-104', '67.116.13').map((e) => e.date), ['December 7, 2026']);
      expect(selectNewer(all, '100b-104', '1.170.0'), isEmpty);
    });
    test('IKEA entries match by product', () {
      final e = selectNewer(parseIkeaNotes(ikea), 'E2007', '1.0.033').single;
      expect(e.versions, ['1.1.001']);
      expect(e.date, '6th Sep 2022');
      expect(e.changes, ['Upgrade to stack v6.10.2.']);
    });
    test('real text from the index is used as it is', () async {
      final n = await notes().lookUp(dev('Hallway'), UpdateInfo({'state': 'available', 'latest_source': 'https://x/y.ota', 'latest_release_notes': '1. Fixed flicker\r\nhttps://maker.example/notes'}));
      expect(n.text, '1. Fixed flicker');
      expect(n.sourceUrl, 'https://maker.example/notes');
    });
    test('says so when there is nothing, or no internet', () async {
      final none = await notes().lookUp(dev('Hallway'), UpdateInfo({'state': 'available'}));
      expect(none.found, isFalse);
      expect(none.explanation, contains('has not published'));
      final off = await ReleaseNotes(fetch: (_) async => throw const SocketException('x')).lookUp(dev('Reading Lamp'), info('Reading Lamp'));
      expect(off.explanation, contains('could not be read'));
    });
    test('say what the running version does, and the closest one if it has none', () async {
      final n = await everything().about(dev('Ceiling Left'), info('Ceiling Left')); // 1.126.9
      expect(n.changes!.entries, isNotEmpty);
      expect(n.current.entries.single.versions, contains('1.122.8'));
      expect(n.current.explanation, contains('closest earlier'));
      final k = await everything().about(dev('Air Purifier'), info('Air Purifier'));
      expect(k.current.entries.single.versions, ['1.1.001']);
      expect(k.changes, isNull);
      expect(k.listed, isNull);
    });
    test('a bulb without a waiting file is recognized by the one it runs', () async {
      final u = UpdateInfo({'state': 'idle', 'installed_version': 7, 'latest_version': 7, 'latest_source': null});
      Json file(String id) => {'fileVersion': 7, 'url': 'https://x/Hue/100B-0$id-00000007-x.zigbee'};
      final n = await everything(index: [file('112')]).about(dev('Reading Lamp'), u); // 1.163.1
      expect(n.listed!.entries.single.versions, ['1.163.6']);
      final unsure = await everything(index: [file('112'), file('129')]).about(dev('Reading Lamp'), u);
      expect(unsure.listed, isNull, reason: 'two kinds of hardware fit');
    });
    test('Third Reality lists a version that is not offered', () async {
      final n = await everything().about(dev('Hallway'), info('Hallway')); // 1.00.74
      expect(n.listed!.entries.single.versions, ['1.00.80']);
      expect(n.listed!.explanation, allOf(contains('does not offer it'), contains('several models')));
      expect(n.current.explanation, contains('only keeps notes for its newest'));
      UpdateInfo to(String v) => UpdateInfo({'state': 'available', 'installed_version': 74, 'latest_version': 80, 'latest_source': 'https://x/Bulb_$v.ota'});
      final offered = await everything().about(dev('Hallway'), to('1.00.80'));
      expect(offered.changes!.entries.single.versions, ['1.00.80']);
      expect(offered.listed, isNull);
      final between = await everything().about(dev('Hallway'), to('1.00.77'));
      expect(between.changes!.entries, isEmpty);
      expect(between.listed!.entries, isNotEmpty);
    });
    test('IKEA Matter bulbs show the newest version and why it cannot come', () async {
      asked.clear();
      final n = await everything().about(dev('Desk'), null);
      expect(n.listed!.text, 'Version 1.2.0');
      expect(n.listed!.explanation, contains('Matter hub'));
      expect(asked.every((u) => u.startsWith(matterLedgerUrl)), isTrue, reason: 'no other maker is asked');
    });
    test('any other brand is looked up in both lists', () async {
      final d = Device({...dev('Hallway').raw, 'manufacturer': 'Acme', 'definition': {'vendor': 'Acme', 'model': 'S1', 'supports_ota': true}});
      Json file(int v, String? text, {int type = 5}) => {'fileVersion': v, 'imageType': type, 'manufacturerCode': 9, 'url': 'https://x/$type-$v.ota', 'releaseNotes': ?text};
      final u = UpdateInfo({'state': 'available', 'installed_version': 1, 'latest_version': 2, 'latest_source': 'https://x/5-2.ota', 'latest_release_notes': 'New dimming'});
      asked.clear();
      final n = await everything(index: [file(2, 'New dimming'), file(1, 'Other thing', type: 6)], older: [file(1, 'Fixed joining')]).about(d, u);
      expect(n.changes!.text, 'New dimming');
      expect(n.current.text, 'Fixed joining');
      expect(asked, firmwareIndexUrls.toSet());
      final none = await everything().about(d, u);
      expect(none.current.explanation, 'Acme has not published what this version does.');
    });
    test('failures can be tried again', () async {
      var online = false;
      final n = ReleaseNotes(fetch: (u) async => online ? third : throw const SocketException('x'));
      expect((await n.about(dev('Hallway'), info('Hallway'))).unread, isTrue);
      online = true;
      n.retryUnread();
      expect((await n.about(dev('Hallway'), info('Hallway'))).unread, isFalse);
    });
  });

  test('Zigbee2MQTT\'s changes are cut down to the devices at home', () {
    final r = [Z2mRelease('2.14.4', '', File('test/fixtures/z2m_release.md').readAsStringSync())];
    final c = changesFor(r, [for (final d in home.devices.cast<Json>()) Device(d)]);
    expect(c, contains('IKEA STARKVIND: report fan speed percentage correctly in auto mode'));
    expect(c, contains('Philips Hue: fix color commands being dropped for groups with white-only lights'));
    expect(c, contains('Third Reality 3RCB01057Z: fix color temp range'));
    expect(c.where((t) => t.contains('3RSP02028BZ') || t.contains('LED2410R5') || t.contains('929003736801')), isEmpty);
    expect(c.length, lessThan(12));
    expect(newerReleases('[]', '2.13.0-dev'), isEmpty);
  });
}
