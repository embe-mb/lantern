/// Finds out what a firmware update changes.
///
/// Zigbee2MQTT passes on whatever its firmware index says, which for Philips
/// Hue is only "Version: 47.0". Philips and IKEA publish the real notes on
/// their own pages, so for those the page is read and matched to the device.
library;

import 'dart:convert';
import 'dart:io';

import 'models.dart';

const hueNotesUrl = 'https://www.philips-hue.com/en-us/support/release-notes/lamps';
const ikeaNotesUrl = 'https://ww8.ikea.com/ikeahomesmart/releasenotes/releasenotes.html';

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

  final Map<String, UpdateNotes> _known = {};
  static String _key(Device d, UpdateInfo u) => '${d.ieee} ${u.latest} ${d.softwareBuild}';

  /// Notes looked up before, at once.
  UpdateNotes? known(Device d, UpdateInfo u) => _known[_key(d, u)];

  Future<UpdateNotes> lookUp(Device d, UpdateInfo u) async {
    final notes = await _lookUp(d, u);
    if (!notes.unread) _known[_key(d, u)] = notes;
    return notes;
  }

  Future<UpdateNotes> _lookUp(Device d, UpdateInfo u) async {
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
    } catch (_) {
      return UpdateNotes(text: own, sourceUrl: huePlatform(u.source) != null ? hueNotesUrl : ikeaNotesUrl, unread: true, explanation: 'The maker\'s release notes could not be read just now. Check the phone\'s internet connection, or open the page.');
    }
    final link = RegExp(r'https?://\S+').firstMatch(u.notes)?.group(0);
    return UpdateNotes(
      text: own,
      sourceUrl: link,
      explanation: own.isNotEmpty ? 'From the maker, passed on by Zigbee2MQTT.' : (link != null ? 'The maker keeps the notes for this update on its own page.' : 'The maker has not published what this update changes.'),
    );
  }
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

/// Entries for [platform] with a version newer than [installed], newest first
/// as on the page. Without a known version, only the latest entry.
List<NoteEntry> selectNewer(List<NoteEntry> all, String platform, String installed) {
  final mine = all.where((e) => e.appliesToAll || e.platforms.contains(platform));
  final current = _numbers(installed);
  if (current.isEmpty) return mine.take(1).toList();
  return mine.where((e) => e.versions.any((v) {
        final n = _numbers(v);
        // Philips numbers some bulbs 67.x and others 1.x: separate series.
        return n.isNotEmpty && n.first == current.first && _compare(n, current) > 0;
      })).toList();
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
