/// Updating Zigbee2MQTT itself: which release is out, what it means for the
/// devices at home, and the words for each step of `assets/lantern_update.cjs`,
/// which does the work on the computer Zigbee2MQTT runs on.
library;

import 'dart:convert';

import 'models.dart';

const z2mReleasesUrl = 'https://api.github.com/repos/Koenkk/zigbee2mqtt/releases?per_page=40';
const updaterFile = 'lantern_update.cjs';
const updaterTopic = 'bridge/lantern_update';

class Z2mRelease {
  Z2mRelease(this.version, this.url, this.body);
  final String version, url, body;
}

List<int>? releaseNumbers(Object? version) {
  final m = RegExp(r'^(\d+)\.(\d+)\.(\d+)$').firstMatch('$version');
  return m == null ? null : [for (var i = 1; i <= 3; i++) int.parse(m.group(i)!)];
}

int _compare(List<int> a, List<int> b) {
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return 0;
}

/// Releases newer than [current], newest first. Empty for a development
/// version, which has no place in the list.
List<Z2mRelease> newerReleases(String json, Object? current) {
  final now = releaseNumbers(current);
  if (now == null) return const [];
  final out = [
    for (final r in (jsonDecode(json) as List).cast<Map>())
      if (r['draft'] != true && r['prerelease'] != true)
        if (releaseNumbers(r['tag_name']) case final n? when _compare(n, now) > 0) Z2mRelease('${r['tag_name']}', '${r['html_url']}', '${r['body'] ?? ''}'),
  ];
  return out..sort((a, b) => _compare(releaseNumbers(b.version)!, releaseNumbers(a.version)!));
}

/// A first number that changed means instructions to read first.
bool sameSeries(Object? a, Object? b) => releaseNumbers(a)?.first == releaseNumbers(b)?.first;

/// The changes that concern [devices], and general notes. The lists run to
/// hundreds of lines, nearly all about other people's devices.
List<String> changesFor(List<Z2mRelease> releases, Iterable<Device> devices) {
  final models = {
    for (final d in devices)
      for (final m in [...d.model.split('/'), '${d.raw['model_id'] ?? ''}'])
        if (m.trim().length > 3) m.trim().toLowerCase(),
  };
  final vendors = {for (final d in devices) if (d.vendor.isNotEmpty) d.vendor.toLowerCase()};
  final own = <String>{}, notes = <String>{};
  for (final r in releases) {
    var section = '';
    for (final raw in const LineSplitter().convert(r.body)) {
      final line = raw.trim();
      if (line.startsWith('#')) section = line.replaceAll('#', '').trim().toLowerCase();
      if (!line.startsWith('- ') || section.startsWith('new supported') || section.startsWith('fixed device')) continue;
      final text = line
          .substring(2)
          .replaceAll(RegExp(r'\[#\d+\]\([^)]*\)\s*'), '')
          .replaceAll(RegExp(r'\s*\((?:@[\w\[\]-]+,?\s*)+\)$'), '')
          .replaceAllMapped(RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m[1]!)
          .replaceAll(RegExp(r'\*\*|`'), '')
          .trim();
      final low = text.toLowerCase();
      final about = low.split(':').first;
      // "Philips 929002376101: …" is about one model, "Philips Hue: …" about all.
      final whole = low.contains(':') && !about.split(RegExp(r'\s+')).any((w) => RegExp(r'\d').hasMatch(w)) && vendors.any((v) => RegExp('\\b${RegExp.escape(v)}\\b').hasMatch(about));
      if (whole || models.any(low.contains)) {
        own.add(_short(text));
      } else if (section == 'notes') {
        notes.add(_short(text));
      }
    }
  }
  return [...own, ...notes];
}

String _short(String text) => text.length <= 220 ? text : '${text.substring(0, text.lastIndexOf(' ', 200))} …';

/// Why the updater cannot work on this installation.
String explainBlocked(Object? code) => switch (code) {
      'home_assistant' => 'Zigbee2MQTT runs as a Home Assistant add-on. Update it in Home Assistant, under Settings.',
      'container' => 'Zigbee2MQTT runs in a container such as Docker, which cannot replace itself. Pull the new image on the computer and start it again.',
      'no_git' => 'Zigbee2MQTT was not installed the usual way, with git. Update it the way it was installed.',
      'no_restart' => 'Nothing would start Zigbee2MQTT again after the update. Update it on the computer.',
      _ => 'This Zigbee2MQTT cannot be updated from here.',
    };

/// What the updater is doing, as it reports itself.
class Z2mUpdate {
  Z2mUpdate(this.raw);
  final Map raw;
  String get phase => raw['phase'] as String? ?? 'idle';
  bool get running => phase == 'preparing' || phase == 'switching';
  bool get switching => phase == 'switching';
  bool get done => phase == 'done';
  bool get failed => phase == 'failed';
  String get from => '${raw['from'] ?? ''}';
  String get to => '${raw['to'] ?? ''}';
  String get error => '${raw['error'] ?? ''}';
  Object? get blocked => raw['blocked'];

  double get progress => switch ((phase, raw['step'])) {
        ('preparing', 'download') => .1,
        ('preparing', 'install') => .3,
        ('preparing', _) => .6,
        ('switching', _) => .8,
        _ => 1,
      };
  String get says => switch ((phase, raw['step'])) {
        ('preparing', 'download') => 'Downloading version $to. Your lights keep working.',
        ('preparing', 'install') => 'Installing its parts beside the current version. Your lights keep working.',
        ('preparing', _) => 'Building and testing it. Your lights keep working.',
        ('switching', _) => 'Switching to version $to. Lights cannot be controlled for a few minutes. Keep the computer on.',
        ('done', _) => 'Zigbee2MQTT now runs version $to.',
        ('failed', _) => error,
        _ => '',
      };
}
