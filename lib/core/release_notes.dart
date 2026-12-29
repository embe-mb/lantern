/// Finds out what a device's firmware does and what an update changes.
///
/// Zigbee2MQTT passes on whatever its firmware index says, which for most
/// makers is nothing and for Philips Hue only "Version: 47.0". Philips, IKEA
/// and Third Reality publish notes on their own pages, so for those the page is
/// read and matched to the device. Every other brand is looked up in the index
/// and its list of older files. A source is only read for a device that needs it.
library;

import 'dart:convert';
import 'dart:io';

import 'models.dart';

const hueNotesUrl = 'https://www.philips-hue.com/en-us/support/release-notes/lamps';
const ikeaNotesUrl = 'https://ww8.ikea.com/ikeahomesmart/releasenotes/releasenotes.html';
const thirdRealityNotesUrl = 'https://www.thirdreality.com/pages/release-notes';
const _index = 'https://raw.githubusercontent.com/Koenkk/zigbee-OTA/master';
const firmwareIndexUrls = ['$_index/index.json', '$_index/index1.json'];

/// The public list of certified Matter products and their firmware.
const matterLedgerUrl = 'https://on.dcl.csa-iot.org/dcl/model';
const _ikeaMatterVendor = 4476;

class NoteEntry {
  const NoteEntry({required this.date, required this.versions, required this.changes, this.platforms = const {}, this.appliesToAll = false});
  final String date;
  final List<String> versions;
  final List<String> changes;
  final Set<String> platforms; // Hue "100b-129", IKEA "E2007"
  final bool appliesToAll;
}

class UpdateNotes {
  const UpdateNotes({this.entries = const [], this.text = '', this.sourceUrl, required this.explanation, this.unread = false});

  /// The maker's page could not be read, so trying again may help.
  final bool unread;
  final List<NoteEntry> entries;
  final String text;
  final String? sourceUrl;

  /// How sure the app is about these notes, in words for the user.
  final String explanation;
  bool get found => entries.isNotEmpty || text.isNotEmpty;
}

/// Everything worth saying about one device's firmware.
class FirmwareNotes {
  const FirmwareNotes({required this.current, this.changes, this.listed});

  /// What the version it runs now brought.
  final UpdateNotes current;

  /// What the waiting update brings.
  final UpdateNotes? changes;

  /// A newer version the maker mentions but that cannot be installed here.
  final UpdateNotes? listed;

  bool get unread => current.unread || (changes?.unread ?? false) || (listed?.unread ?? false);
}

/// A maker's published notes for one device, newest first.
class _Maker {
  const _Maker(this.name, this.url, this.entries, {this.onlyNewest = false, this.shared = false});
  final String name, url;
  final List<NoteEntry> entries;

  /// The page drops the notes of older versions.
  final bool onlyNewest;

  /// The entry covers several models at once.
  final bool shared;
}

class UpdateInfo {
  UpdateInfo(this.raw);
  final Map raw;
  static UpdateInfo? of(Json state) => state['update'] is Map ? UpdateInfo(state['update'] as Map) : null;

  String get state => raw['state'] as String? ?? 'idle';
  bool get available => state == 'available';
  bool get updating => state == 'updating';
  bool get scheduled => state == 'scheduled';
  bool get pending => available || updating || scheduled;
  num get progress => raw['progress'] as num? ?? 0;
  num? get remainingSeconds => raw['remaining'] as num?;
  Object? get installed => raw['installed_version'];
  Object? get latest => raw['latest_version'];
  String get source => raw['latest_source'] as String? ?? '';
  String get notes => raw['latest_release_notes'] as String? ?? '';
}

class ReleaseNotes {
  ReleaseNotes({Future<String> Function(String url)? fetch}) : _fetch = fetch ?? _httpGet;
  final Future<String> Function(String url) _fetch;
  final Map<String, Future<String>> _pages = {};

  Future<String> _page(String url) => _pages[url] ??= _fetch(url).onError((Object e, s) {
        _pages.remove(url); // So a retry can succeed.
        Error.throwWithStackTrace(e, s);
      });

  final Map<String, FirmwareNotes> _known = {};
  final Map<String, Future<FirmwareNotes>> _about = {};

  /// Devices with the same key have the same notes. The progress of an update
  /// is left out, so it does not start a new search.
  static String key(Device d, UpdateInfo? u) =>
      [d.vendor, d.model, d.raw['model_id'], d.softwareBuild, u?.installed, u?.latest, u?.source, u?.pending ?? false].join('|');

  /// Notes looked up before, at once.
  FirmwareNotes? known(Device d, UpdateInfo? u) => _known[key(d, u)];

  Future<FirmwareNotes> about(Device d, UpdateInfo? u) => _about[key(d, u)] ??= _find(d, u ?? UpdateInfo(const {})).then((n) => _known[key(d, u)] = n);

  /// Lets whatever could not be read be tried again.
  void retryUnread() {
    final failed = [for (final e in _known.entries) if (e.value.unread) e.key];
    for (final k in failed) {
      _known.remove(k);
      _about.remove(k);
    }
  }

  Future<FirmwareNotes> _find(Device d, UpdateInfo u) async {
    if (matterOnly(d)) {
      return FirmwareNotes(
        current: UpdateNotes(explanation: d.softwareBuild.isEmpty ? 'This device does not say which version it has over Zigbee.' : 'IKEA has not published notes for version ${d.softwareBuild}.'),
        listed: await _matter(d),
      );
    }
    final changes = u.pending ? await lookUp(d, u) : null;
    try {
      final maker = await _maker(d, u);
      if (maker == null) return FirmwareNotes(current: await _fromIndex(d, u), changes: changes);
      return FirmwareNotes(current: _running(maker, d.softwareBuild), changes: changes, listed: _notOffered(maker, d, u));
    } catch (_) {
      return FirmwareNotes(current: const UpdateNotes(unread: true, explanation: 'The notes for this version could not be read just now. Check the phone\'s internet connection.'), changes: changes);
    }
  }

  Future<_Maker?> _maker(Device d, UpdateInfo u) async {
    switch (d.vendor.toUpperCase()) {
      case 'PHILIPS' when d.isLight:
        final platform = huePlatform(u.source) ?? await _hueFromIndex(u);
        return _Maker('Philips', hueNotesUrl, [for (final e in parseHueNotes(await _page(hueNotesUrl))) if (e.appliesToAll || e.platforms.contains(platform)) e]);
      case 'IKEA':
        return _Maker('IKEA', ikeaNotesUrl, [for (final e in parseIkeaNotes(await _page(ikeaNotesUrl))) if (e.platforms.contains(d.model.toUpperCase())) e]);
      case 'THIRD REALITY':
        final title = thirdRealityTitles[d.model];
        if (title == null) return null;
        final entry = parseThirdRealityNotes(await _page(thirdRealityNotesUrl))[title];
        return _Maker('Third Reality', thirdRealityNotesUrl, [?entry], onlyNewest: true, shared: title.contains('/'));
    }
    return null;
  }

  UpdateNotes _running(_Maker m, String version) {
    final now = _numbers(version);
    if (now.isEmpty) return const UpdateNotes(explanation: 'The device has not reported its version.');
    NoteEntry? closest;
    List<int> best = const [];
    for (final e in m.entries) {
      for (final v in e.versions.map(_numbers)) {
        if (v.isEmpty || v.first != now.first) continue;
        final c = _compare(v, now);
        if (c == 0) {
          return UpdateNotes(entries: [e], sourceUrl: m.url, explanation: 'Published by ${m.name} for this version.${m.shared ? _sharedNote : ''}');
        }
        if (c < 0 && (closest == null || _compare(v, best) > 0)) {
          closest = e;
          best = v;
        }
      }
    }
    if (closest != null) {
      return UpdateNotes(entries: [closest], sourceUrl: m.url, explanation: '${m.name} has published nothing for exactly $version. This is the closest earlier version it describes.');
    }
    return UpdateNotes(
      sourceUrl: m.url,
      explanation: m.onlyNewest && m.entries.isNotEmpty ? '${m.name} only keeps notes for its newest version, not for $version.' : '${m.name} has not published notes for version $version.',
    );
  }

  static const _sharedNote = ' The notes cover several models, so some of it may not apply to yours.';

  UpdateNotes? _notOffered(_Maker m, Device d, UpdateInfo u) {
    final now = _numbers(d.softwareBuild);
    if (now.isEmpty) return null;
    // While an update waits, its own notes already list what is newer, except
    // where the file says exactly which version it is.
    final offered = _fileVersion(u.source);
    if (u.pending && (!m.onlyNewest || offered == null)) return null;
    final base = u.pending ? offered! : d.softwareBuild;
    final newer = [for (final e in m.entries) if (e.versions.any((v) => _newer(v, base))) e];
    if (newer.isEmpty) return null;
    return UpdateNotes(
      entries: newer,
      sourceUrl: m.url,
      explanation: '${u.installed == null ? '${m.name} lists this. Check for updates to see whether it can be installed.' : '${m.name} lists this, but Zigbee2MQTT does not offer it for this device yet.'}${m.shared ? _sharedNote : ''}',
    );
  }

  Future<List<Map>> _indexed() async => [
        for (final page in await Future.wait(firmwareIndexUrls.map(_page))) ...(jsonDecode(page) as List).cast<Map>(),
      ];

  /// Without a waiting file, the running one tells which hardware it is for.
  Future<String?> _hueFromIndex(UpdateInfo u) async {
    if (u.installed == null) return null;
    final found = {for (final e in await _indexed()) if (e['fileVersion'] == u.installed) ?huePlatform('${e['url']}')};
    return found.length == 1 ? found.single : null;
  }

  /// Any brand: the text Zigbee2MQTT's index has for the running version.
  Future<UpdateNotes> _fromIndex(Device d, UpdateInfo u) async {
    if (u.installed == null) return const UpdateNotes(explanation: 'Check for updates to find out more about this version.');
    var notes = u.installed == u.latest ? u.notes : '';
    if (notes.isEmpty) {
      final all = await _indexed();
      final file = u.source.isEmpty ? null : all.where((e) => e['url'] == u.source).firstOrNull;
      final running = all.where((e) =>
          e['fileVersion'] == u.installed &&
          (file != null ? e['imageType'] == file['imageType'] && e['manufacturerCode'] == file['manufacturerCode'] : e['modelId'] != null && e['modelId'] == d.raw['model_id']) &&
          (e['manufacturerName'] is! List || (e['manufacturerName'] as List).contains(d.raw['manufacturer'])));
      final texts = {for (final e in running) if (e['releaseNotes'] case final String t when t.trim().isNotEmpty) t};
      if (texts.length == 1) notes = texts.single;
    }
    final own = _usefulText(notes);
    final link = _link(notes);
    return UpdateNotes(
      text: own,
      sourceUrl: link,
      explanation: own.isNotEmpty
          ? 'From the maker, in Zigbee2MQTT\'s firmware list.'
          : (link != null ? 'The maker keeps the notes for this version on its own page.' : '${d.vendor.isEmpty ? 'The maker' : d.vendor} has not published what this version does.'),
    );
  }

  /// IKEA's Matter bulbs: what the Matter ledger lists as newest.
  Future<UpdateNotes?> _matter(Device d) async {
    try {
      final products = (((jsonDecode(await _page('$matterLedgerUrl/models/$_ikeaMatterVendor')) as Map)['vendorProducts'] as Map)['products'] as List).cast<Map>().where((p) => matterProductFits(d, p));
      final newest = await Future.wait(products.map((p) async {
        final base = '$matterLedgerUrl/versions/$_ikeaMatterVendor/${p['pid']}';
        final versions = ((jsonDecode(await _page(base)) as Map)['modelVersions'] as Map)['softwareVersions'] as List;
        final top = versions.cast<int>().reduce((a, b) => a > b ? a : b);
        return (jsonDecode(await _page('$base/$top')) as Map)['modelVersion'] as Map;
      }));
      final names = {for (final v in newest) '${v['softwareVersionString']}'}.toList()..sort((a, b) => _compare(_numbers(b), _numbers(a)));
      if (names.isEmpty || names.every((v) => v == d.softwareBuild)) return null;
      final link = newest.map((v) => '${v['releaseNotesUrl'] ?? ''}').where((l) => l.startsWith('https://')).firstOrNull;
      return UpdateNotes(
        text: 'Version ${names.join(' or ')}${names.length > 1 ? ', depending on the exact bulb' : ''}',
        sourceUrl: link,
        explanation: '${link == null ? 'IKEA has not said what it changes. ' : ''}IKEA only delivers it through a Matter hub with Thread, so it cannot be installed over Zigbee.'
            '${d.softwareBuild.isEmpty ? ' Your bulb may already have it.' : ''}',
      );
    } catch (_) {
      return const UpdateNotes(unread: true, explanation: 'The newest version could not be looked up just now. Check the phone\'s internet connection.');
    }
  }

  /// What the waiting update changes.
  Future<UpdateNotes> lookUp(Device d, UpdateInfo u) async {
    final own = _usefulText(u.notes);
    try {
      final platform = huePlatform(u.source);
      if (platform != null) {
        final entries = selectNewer(parseHueNotes(await _page(hueNotesUrl)), platform, d.softwareBuild);
        if (entries.isNotEmpty) {
          return UpdateNotes(
            entries: entries,
            sourceUrl: hueNotesUrl,
            explanation: d.softwareBuild.isEmpty
                ? 'The latest Philips has published for this bulb\'s hardware ($platform). The bulb has not reported its own version.'
                : 'Everything Philips has published for this bulb\'s hardware ($platform) since the version it runs now, ${d.softwareBuild}. '
                    'The update file does not say which of these versions it is, so the newest may not be in it yet.',
          );
        }
        return UpdateNotes(text: own, sourceUrl: hueNotesUrl, explanation: 'Philips has not published notes for this bulb\'s hardware ($platform) newer than version ${d.softwareBuild}.');
      }
      if (d.vendor.toUpperCase() == 'IKEA' && own.isEmpty) {
        final entries = selectNewer(parseIkeaNotes(await _page(ikeaNotesUrl)), d.model.toUpperCase(), d.softwareBuild);
        return UpdateNotes(
          entries: entries,
          sourceUrl: ikeaNotesUrl,
          explanation: entries.isEmpty ? 'IKEA has not published notes for this update.' : 'Published by IKEA for ${d.model} since version ${d.softwareBuild}.',
        );
      }
      if (own.isEmpty && thirdRealityTitles[d.model] != null && d.vendor.toUpperCase() == 'THIRD REALITY') {
        final m = (await _maker(d, u))!;
        final to = _fileVersion(u.source);
        final entries = [for (final e in m.entries) if (to != null && e.versions.any((v) => _newer(v, d.softwareBuild) && !_newer(v, to))) e];
        return UpdateNotes(
          entries: entries,
          sourceUrl: m.url,
          explanation: entries.isEmpty ? 'Third Reality has not published notes for this update.' : 'Published by Third Reality.${m.shared ? _sharedNote : ''}',
        );
      }
    } catch (_) {
      final page = switch (d.vendor.toUpperCase()) { 'IKEA' => ikeaNotesUrl, 'THIRD REALITY' => thirdRealityNotesUrl, _ => hueNotesUrl };
      return UpdateNotes(text: own, sourceUrl: page, unread: true, explanation: 'The maker\'s release notes could not be read just now. Check the phone\'s internet connection, or open the page.');
    }
    final link = _link(u.notes);
    return UpdateNotes(
      text: own,
      sourceUrl: link,
      explanation: own.isNotEmpty ? 'From the maker, passed on by Zigbee2MQTT.' : (link != null ? 'The maker keeps the notes for this update on its own page.' : 'The maker has not published what this update changes.'),
    );
  }
}

String? _link(String notes) => RegExp(r'https?://\S+').firstMatch(notes)?.group(0);

/// Philips numbers some bulbs 67.x and others 1.x: separate series.
bool _newer(String a, String b) {
  final x = _numbers(a), y = _numbers(b);
  return x.isNotEmpty && y.isNotEmpty && x.first == y.first && _compare(x, y) > 0;
}

/// `…/Zigbee_A19_Bulb_OTA_V74_1.00.74.ota` → `1.00.74`.
String? _fileVersion(String source) => RegExp(r'(\d+\.\d+\.\d+)\)?\.ota$').firstMatch(source)?.group(1);

/// Whether the maker updates it through Matter alone.
bool matterOnly(Device d) => !d.supportsOta && d.vendor.toUpperCase() == 'IKEA' && d.product.contains('(Matter)');

/// Zigbee2MQTT may know only the kind of bulb ("KAJPLATS_CWS"), which then
/// fits several products ("KAJPLATS E27 CWS globe 1055lm").
bool matterProductFits(Device d, Map product) {
  final name = '${product['name']}'.trim().toLowerCase();
  final id = '${d.raw['model_id'] ?? ''}'.trim().toLowerCase();
  if (id.isNotEmpty) return name == id;
  final words = name.split(RegExp(r'\s+'));
  return d.model.split('/').contains(product['partNumber']) || d.model.toLowerCase().split('_').every(words.contains);
}

/// Index text with bare links and "Version: 47.0" removed.
String _usefulText(String notes) => notes
    .split(RegExp(r'\r?\n'))
    .map((l) => l.trim())
    .where((l) => l.isNotEmpty && !RegExp(r'^https?://\S+$').hasMatch(l) && !RegExp(r'^version:?\s*[\d.]+$', caseSensitive: false).hasMatch(l))
    .join('\n');

/// `…/Hue/100B-0129-01001200-Light-EFR32MG26.zigbee` → `100b-129`, the id
/// Philips' own notes use.
String? huePlatform(String source) {
  final m = RegExp(r'100B-0?([0-9A-F]{3})-[0-9A-F]{8}', caseSensitive: false).firstMatch(source);
  return m == null ? null : '100b-${m.group(1)!.toLowerCase()}';
}

List<NoteEntry> parseHueNotes(String html) => [
      for (final m in RegExp(r'<p\b[^>]*>((?:(?!</p>).)*)</p>\s*<ul\b[^>]*>(.*?)</ul>', dotAll: true).allMatches(html))
        ?_hueEntry(m.group(1)!, m.group(2)!),
    ];

NoteEntry? _hueEntry(String head, String list) {
  final text = _strip(head);
  final date = RegExp(r'[A-Z][a-z]+ \d{1,2}, \d{4}').firstMatch(text)?.group(0);
  final versionLine = RegExp(r'Software versions?:?\s*(.*)', caseSensitive: false).firstMatch(text)?.group(1);
  if (date == null || versionLine == null) return null;
  return NoteEntry(
    date: date,
    versions: [for (final v in RegExp(r'\d+(?:\.\d+)+').allMatches(versionLine)) v.group(0)!],
    platforms: {for (final p in RegExp(r'100b-[0-9a-f]{3}', caseSensitive: false).allMatches(text)) p.group(0)!.toLowerCase()},
    appliesToAll: RegExp(r'\bAll Philips Hue lights\b', caseSensitive: false).hasMatch(text),
    changes: [
      for (final li in RegExp(r'<li\b[^>]*>(.*?)</li>', dotAll: true).allMatches(list))
        if (_strip(li.group(1)!) case final t when t.isNotEmpty) t,
    ],
  );
}

List<NoteEntry> parseIkeaNotes(String html) {
  final out = <NoteEntry>[];
  for (final release in html.split(RegExp(r'<h3>\s*Release Version', caseSensitive: false)).skip(1)) {
    final date = _strip(RegExp(r'<h4>(.*?)</h4>', dotAll: true).firstMatch(release)?.group(1) ?? '');
    final product = RegExp(r'<b\b[^>]*>((?:(?!</b>).)*?)\(([\d.]+)\)\s*</b>\s*(?:<br\s*/?>\s*)*<b\b[^>]*>\s*Product ID:((?:(?!</b>).)*)</b>(.*?)(?=<b\b|<h[34]>|$)', dotAll: true);
    for (final m in product.allMatches(release)) {
      out.add(NoteEntry(
        date: date,
        versions: [m.group(2)!],
        platforms: {for (final id in _strip(m.group(3)!).split(',')) id.trim().toUpperCase()},
        changes: [
          for (final line in _strip(m.group(4)!).split(RegExp('[\u25C6\n]')))
            if (line.trim().isNotEmpty) line.trim(),
        ],
      ));
    }
  }
  return out;
}

/// Third Reality's page names its products, not their model numbers.
const thirdRealityTitles = {
  '3RCB01057Z': 'Smart Color Bulb ZL1/ZL4/ZB3',
  '3RSNL02043Z': 'Multifunction Night Light',
  '3RDS17BZ': 'Door Sensor',
  '3RDTS01056Z': 'Garage Door Tilt Sensor',
  '3RMS16BZ': 'Motion Sensor',
  '3RSMR01067Z': 'Smart Motion Sensor R1',
  '3RPS01083Z': 'Smart Presence Sensor R2',
  '3RPL01084Z': 'Smart Presence Sensor R3',
  '3RAQ1096Z': 'Smart Air Quality Sensor A10',
  '3RAP0149BZ': 'Smart Filter Sensor',
  '3RVS01031Z': 'Vibration Sensor',
  '3RWS18BZ': 'Water Leak Sensor Gen1',
  '3RWS0218Z': 'Smart Water Leak Sensor WL2',
  '3RTHS24BZ': 'Temperature & Humidity Sensor LCD',
  '3RTHS0224Z': 'Temperature & Humidity Sensor Lite',
  '3RSM0147Z': 'Smart Soil Moisture Sensor Gen1',
  '3RSM0347Z': 'Smart Soil Moisture Sensor Gen2',
  '3RWK0148Z': 'Smart Watering Kit',
  '3RSB015BZ': 'Smart Blind Gen1',
  '3RSB02015Z': 'Smart Blind Gen2',
  '3RSB22BZ': 'Smart Button',
  '3RSB01085Z': 'Smart Button ZB2',
  '3RSS009Z': 'Smart Switch Gen3',
  '3RSP019BZ': 'Smart Plug Gen1/Gen2/E2',
  '3RSP02028BZ': 'Smart Plug Gen1/Gen2/E2',
  '3RSPE01044BZ': 'Smart Plug Gen1/Gen2/E2',
  '3RSP02064Z': 'Smart Plug Gen3/UZ1',
  '3RDP01072Z': 'Smart Dual Plug ZP1/ZW1',
  '3RWP01073Z': 'Smart Dual Plug ZP1/ZW1',
};

Map<String, NoteEntry> parseThirdRealityNotes(String html) {
  final out = <String, NoteEntry>{};
  for (final m in RegExp(r'<article\b[^>]*release-card[^>]*>(.*?)</article>', dotAll: true).allMatches(html)) {
    final card = m.group(1)!;
    String part(String pattern) => _strip(RegExp(pattern, dotAll: true).firstMatch(card)?.group(1) ?? '');
    final version = RegExp(r'\d+(?:\.\d+)+').firstMatch(part(r'<strong>(.*?)</strong>'))?.group(0);
    final text = part(r'</strong>\s*</p>(.*)');
    if (version == null || text.isEmpty) continue;
    out[part(r'<h3[^>]*>(.*?)</h3>')] = NoteEntry(date: part(r'card__date[^>]*>(.*?)</p>'), versions: [version], changes: [text]);
  }
  return out;
}

/// Entries for [platform] with a version newer than [installed], newest first
/// as on the page. Without a known version, only the latest entry.
List<NoteEntry> selectNewer(List<NoteEntry> all, String platform, String installed) {
  final mine = all.where((e) => e.appliesToAll || e.platforms.contains(platform));
  if (_numbers(installed).isEmpty) return mine.take(1).toList();
  return mine.where((e) => e.versions.any((v) => _newer(v, installed))).toList();
}

List<int> _numbers(String v) => RegExp(r'^\d+(?:\.\d+)+').hasMatch(v) ? [for (final p in RegExp(r'\d+').allMatches(v)) int.parse(p.group(0)!)] : const [];

int _compare(List<int> a, List<int> b) {
  for (var i = 0; i < a.length || i < b.length; i++) {
    final d = (i < a.length ? a[i] : 0) - (i < b.length ? b[i] : 0);
    if (d != 0) return d;
  }
  return 0;
}

String _strip(String html) => html
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
    .replaceAll(RegExp(r'<[^>]*>'), '')
    .replaceAll('&nbsp;', ' ').replaceAll('&#9670;', '\u25C6').replaceAll('&#39;', "'").replaceAll('&quot;', '"')
    .replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&amp;', '&')
    .split('\n').map((l) => l.trim()).join('\n').trim();

Future<String> _httpGet(String url) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..userAgent = 'Mozilla/5.0 (Android)';
  try {
    final response = await (await client.getUrl(Uri.parse(url))).close().timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) throw HttpException('HTTP ${response.statusCode}');
    return await response.transform(const Utf8Decoder(allowMalformed: true)).join().timeout(const Duration(seconds: 20));
  } finally {
    client.close(force: true);
  }
}
