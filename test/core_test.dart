import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lantern/core/color.dart';
import 'package:lantern/core/connection.dart';
import 'package:lantern/core/models.dart';
import 'package:lantern/core/release_notes.dart';
import 'package:lantern/core/scenes.dart';

import '../tool/mock_hub.dart' show MockHub;

void main() {
  final home = MockHub.load('test/fixtures/home.json');
  Device dev(String n) => Device(home.devices.cast<Json>().firstWhere((d) => d['friendly_name'] == n));
  final hue = File('test/fixtures/hue_notes.html').readAsStringSync();
  final ikea = File('test/fixtures/ikea_notes.html').readAsStringSync();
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
  });
}
