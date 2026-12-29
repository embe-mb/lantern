import 'package:flutter_test/flutter_test.dart';
import 'package:lantern/core/color.dart';
import 'package:lantern/core/connection.dart';
import 'package:lantern/core/hub.dart';
import 'package:lantern/core/models.dart';
import 'package:lantern/core/release_notes.dart';
import 'package:lantern/main.dart';
import 'package:lantern/ui/controls.dart';
import 'package:lantern/ui/device_card.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tool/mock_hub.dart' show MockHub;

void main() {
  testWidgets('dragging down the color wheel picks colors, not scrolls', (t) async {
    final picked = <Color>[];
    final scroll = ScrollController();
    await t.pumpWidget(MaterialApp(home: Scaffold(body: ListView(controller: scroll, children: [ColorWheel(color: null, onChanged: picked.add), const SizedBox(height: 2000)]))));
    await t.timedDrag(find.byType(ColorWheel), const Offset(0, -110), const Duration(milliseconds: 300));
    expect(scroll.offset, 0);
    expect(HSVColor.fromColor(picked.last).hue, closeTo(270, 3));
    expect(colorToXy(picked.last), isNot(colorToXy(picked.first)));
  });

  test('the purifier card measures what it is given', () {
    final home = MockHub.load('test/fixtures/home.json');
    final d = Device(home.devices.cast<Json>().firstWhere((d) => d['friendly_name'] == 'Air Purifier'));
    final m = metersOf(d, {...home.state('Air Purifier'), 'pm25': 2, 'air_quality': 'excellent', 'filter_age': 198121, 'device_age': 198121, 'replace_filter': false});
    expect(m.map((x) => '${x.label}: ${x.value}'), ['Air: Excellent', 'Filter: 24% left', 'Running time: 138 days']);
    expect(m[1].fill, closeTo(.236, .001));
    expect(metersOf(d, {'filter_age': 270000, 'replace_filter': true})[1].value, 'Replace it');
    expect(metersOf(d, {}).single.value, '–', reason: 'nothing heard yet');
  });

  testWidgets('leaving the scene editor with back puts the lights back', (t) async {
    SharedPreferences.setMockInitialValues({});
    // The editor against a pretend home, over a real socket.
    await t.runAsync(() async {
      final server = MockHub.load('test/fixtures/home.json');
      await server.start();
      final hub = Hub(await SharedPreferences.getInstance(), gap: const Duration(milliseconds: 5), notes: ReleaseNotes(fetch: (_) async => ''));
      hub.connect(ServerAddress(Uri.parse('http://127.0.0.1:${server.port}')));
      Future<void> settle([int ms = 300]) async {
        await Future<void>.delayed(Duration(milliseconds: ms));
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
      }

      await settle();
      await t.pumpWidget(LanternApp(hub));
      await settle();
      await t.tap(find.text('Living Room'));
      await t.pump();
      await settle();
      await t.tap(find.text('New scene'));
      await t.pump();
      await settle();
      final before = server.state('Reading Lamp')['state'];
      await t.tap(find.descendant(of: find.widgetWithText(ListTile, 'Reading Lamp').last, matching: find.byType(Switch)));
      await settle();
      expect(server.state('Reading Lamp')['state'], isNot(before));
      await t.binding.handlePopRoute();
      await settle();
      expect(server.state('Reading Lamp')['state'], before);
      expect(server.state('Reading Lamp')['effect'], 'candle');
      await t.pumpWidget(const SizedBox());
      hub.dispose();
      await server.stop();
    });
    await t.pump(const Duration(seconds: 5));
  });
}
