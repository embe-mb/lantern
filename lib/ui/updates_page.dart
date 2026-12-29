import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/models.dart';
import '../core/release_notes.dart';
import '../core/z2m_update.dart';
import '../main.dart';
import 'theme.dart';

class UpdatesPage extends StatefulWidget {
  const UpdatesPage({super.key});
  @override
  State<UpdatesPage> createState() => _UpdatesPageState();
}

class _UpdatesPageState extends State<UpdatesPage> {
  int _checked = -1, _total = 0;
  String? _seen;
  Future<void> _allNotes = Future.value();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final hub = HubScope.of(context);
    if (_seen == null) hub.releaseNotes.retryUnread();
    final keys = [for (final d in hub.devices) ReleaseNotes.key(d, hub.update(d))].join('\n');
    if (keys == _seen) return;
    _seen = keys;
    // The cards show their notes together, so the page grows once and not
    // whenever another maker's page arrives.
    _allNotes = Future.wait([for (final d in hub.devices) hub.releaseNotes.about(d, hub.update(d))]);
  }

  Future<void> _checkAll() async {
    final hub = HubScope.of(context);
    final devices = hub.devices.where((d) => d.supportsOta && !(hub.update(d)?.updating ?? false)).toList();
    setState(() {
      _checked = 0;
      _total = devices.length;
    });
    try {
      await hub.checkZ2m(now: true);
    } catch (_) {
      // Without internet the devices can still be checked.
    }
    if (!mounted) return;
    final silent = <String>[];
    // One at a time: each check wakes the device over the radio.
    for (final d in devices) {
      try {
        await hub.checkUpdate(d);
      } catch (_) {
        silent.add(d.name);
      }
      if (!mounted) return;
      setState(() => _checked++);
    }
    setState(() => _checked = -1);
    toast(context, silent.isEmpty ? 'Checked ${devices.length} devices' : 'No answer from ${silent.join(', ')}. The rest are checked.');
  }

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final waiting = hub.withUpdates;
    // Equal bulbs on the same version share a card.
    final rest = <String, List<Device>>{};
    for (final d in hub.devices) {
      if (!waiting.contains(d)) (rest[ReleaseNotes.key(d, hub.update(d))] ??= []).add(d);
    }
    final text = Theme.of(context).textTheme;
    final checking = _checked >= 0;
    return CustomScrollView(slivers: [
      SliverAppBar.large(title: const Text('Updates')),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        // Not a lazy list: the cards are few and differ a lot in height, and
        // one rebuilt above the screen would push everything below it.
        sliver: SliverToBoxAdapter(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Z2mCard(),
          Row(children: [
            Expanded(child: Text(waiting.isEmpty ? 'No device has an update' : '${waiting.length} ${waiting.length == 1 ? 'device has' : 'devices have'} an update', style: text.titleMedium)),
            TextButton(onPressed: checking ? null : _checkAll, child: Text(checking ? 'Checking $_checked of $_total' : 'Check now')),
          ]),
          const SizedBox(height: 8),
          for (final d in waiting) Padding(padding: const EdgeInsets.only(bottom: 14), child: FirmwareCard(d, key: ValueKey(d.ieee), title: d.name, after: _allNotes)),
          if (waiting.isNotEmpty && rest.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(0, 10, 0, 10), child: Text('Your other devices', style: text.titleMedium)),
          for (final same in rest.values)
            Padding(padding: const EdgeInsets.only(bottom: 14), child: FirmwareCard(same.first, key: ValueKey(same.first.ieee), title: same.map((d) => d.name).join(', '), after: _allNotes)),
        ])),
      ),
    ]);
  }
}

/// Zigbee2MQTT's own update: what is new for this home, and its progress.
class Z2mCard extends StatefulWidget {
  const Z2mCard({super.key});
  @override
  State<Z2mCard> createState() => _Z2mCardState();
}

class _Z2mCardState extends State<Z2mCard> {
  bool _busy = false;

  Future<void> _do(Future<void> Function() work) async {
    setState(() => _busy = true);
    await attempt(context, work);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final u = hub.z2mUpdate;
    final result = u != null && (u.running || u.done || u.failed);
    final newer = hub.newerZ2m;
    if (!result && newer.isEmpty) return const SizedBox();
    final text = Theme.of(context).textTheme;
    final quiet = text.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final now = hub.info['version'];
    // The newest one that needs no special steps, if there is any.
    final to = newer.where((r) => sameSeries(r.version, now)).firstOrNull;
    final busyDevice = hub.devices.where((d) => hub.update(d)?.updating ?? false).firstOrNull;
    final changes = to == null ? const <String>[] : changesFor(newer.where((r) => sameSeries(r.version, now)).toList(), hub.devices);
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Zigbee2MQTT', style: text.titleLarge),
            if (result) ...[
              const SizedBox(height: 8),
              if (u.running) ...[LinearProgressIndicator(value: u.progress), const SizedBox(height: 8)],
              Text(u.says),
              if (!u.running)
                Align(alignment: Alignment.centerRight, child: TextButton(onPressed: _busy ? null : () => _do(hub.dismissZ2mUpdate), child: const Text('OK'))),
            ] else ...[
              Text('Now on $now', style: text.bodyMedium),
              const SizedBox(height: 14),
              Text('Version ${(to ?? newer.first).version} is out', style: text.titleSmall),
              if (to == null)
                const Padding(padding: EdgeInsets.only(top: 6), child: Text('This is a big change with instructions to read first, so it has to be done on the computer.'))
              else ...[
                for (final c in changes) Padding(padding: const EdgeInsets.only(top: 6), child: Text('•  $c')),
                const SizedBox(height: 8),
                Text(changes.isEmpty ? 'Nothing in it mentions your devices.' : 'These are the changes that mention your devices, and general notes.', style: quiet),
              ],
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(style: TextButton.styleFrom(padding: EdgeInsets.zero), onPressed: () => launchUrl(Uri.parse((to ?? newer.first).url), mode: LaunchMode.externalApplication), child: const Text('Read all changes')),
              ),
              if (to != null) ...[
                if (busyDevice != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('Wait until ${busyDevice.name} has finished its own update.')),
                FilledButton.icon(
                  icon: const Icon(Icons.system_update_alt),
                  label: Text(_busy ? 'Starting…' : 'Update Zigbee2MQTT'),
                  onPressed: _busy || busyDevice != null
                      ? null
                      : () async {
                          if (await confirm(context,
                              title: 'Update Zigbee2MQTT to ${to.version}?',
                              body: 'Your lights keep working while it is prepared. Then Zigbee2MQTT stops, and nothing can be controlled for a few minutes. If the new version does not start, the old one is put back.\n\n'
                                  'Zigbee2MQTT must be set up to start again by itself, and the computer has to stay on. You can close the app.',
                              action: 'Update')) {
                            await _do(() => hub.updateZ2m(to.version));
                          }
                        },
                ),
              ],
            ],
          ]),
        ),
      ),
    );
  }
}

class FirmwareCard extends StatefulWidget {
  const FirmwareCard(this.device, {super.key, this.title, this.after});
  final Device device;

  /// Shown when the card stands on its own, for one or more equal devices.
  final String? title;

  /// Holds the notes back until this is done.
  final Future<void>? after;
  @override
  State<FirmwareCard> createState() => _FirmwareCardState();
}

class _FirmwareCardState extends State<FirmwareCard> {
  Future<FirmwareNotes>? _notes;
  String? _notesFor;
  bool _checking = false;

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final d = widget.device;
    final u = hub.update(d);
    final text = Theme.of(context).textTheme;
    final pending = u != null && u.pending;
    final key = ReleaseNotes.key(d, u);
    if (_notesFor != key) {
      _notesFor = key;
      final found = hub.releaseNotes.about(d, u);
      _notes = widget.after == null ? found : widget.after!.then((_) => found);
    }
    void retry() => setState(() {
          hub.releaseNotes.retryUnread();
          _notesFor = null;
        });
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (widget.title != null) Text(widget.title!, style: text.titleLarge),
          Text([if (widget.title != null) d.product.isEmpty ? '${d.vendor} ${d.model}' : '${d.vendor} ${d.product}', if (d.softwareBuild.isNotEmpty) 'Now on ${d.softwareBuild}'].join('\n'), style: text.bodyMedium),
          if (!pending)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(children: [
                Expanded(child: Text(!d.supportsOta ? (matterOnly(d) ? 'Only updates through Matter' : 'Zigbee2MQTT cannot update this model') : (u == null ? 'Not checked yet' : 'No update waiting'))),
                if (d.supportsOta && widget.title == null)
                  TextButton(
                    onPressed: _checking
                        ? null
                        : () async {
                            setState(() => _checking = true);
                            await attempt(context, () => hub.checkUpdate(d));
                            if (mounted) setState(() => _checking = false);
                          },
                    child: Text(_checking ? 'Checking…' : 'Check now'),
                  ),
              ]),
            ),
          FutureBuilder<FirmwareNotes>(
            future: _notes,
            initialData: hub.releaseNotes.known(d, u),
            builder: (_, s) {
              final n = s.data;
              if (n == null) return const Padding(padding: EdgeInsets.symmetric(vertical: 14), child: LinearProgressIndicator());
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final (title, notes) in [('What the update changes', n.changes), ('What the current version does', n.current), ('Newer version, not available here', n.listed)])
                  if (notes != null) ...[
                    const SizedBox(height: 14),
                    Text(title, style: text.titleSmall),
                    _NotesView(notes, retry: retry),
                  ],
              ]);
            },
          ),
          if (pending) ...[
            const SizedBox(height: 14),
            if (u.updating) ...[
              LinearProgressIndicator(value: u.progress > 0 ? u.progress / 100 : null),
              const SizedBox(height: 8),
              Text(u.progress > 0 ? '${u.progress.round()}% done${u.remainingSeconds == null ? '' : ', about ${_minutes(u.remainingSeconds!)} left'}. Keep it powered.' : 'Starting. Keep it powered.'),
            ] else if (u.scheduled)
              const Text('Will update the next time the device wakes up.')
            else
              FilledButton.icon(
                icon: const Icon(Icons.system_update_alt),
                label: const Text('Update'),
                onPressed: () async {
                  if (await confirm(context, title: 'Update ${d.name}?', body: 'This can take from ten minutes to over an hour, and other devices may respond slowly meanwhile. Keep it powered until it is done; it may switch off and on once. You can close the app.', action: 'Update')) hub.startUpdate(d);
                },
              ),
          ],
        ]),
      ),
    );
  }

  static String _minutes(num seconds) => seconds < 90 ? 'a minute' : '${(seconds / 60).round()} minutes';
}

class _NotesView extends StatelessWidget {
  const _NotesView(this.notes, {required this.retry});
  final UpdateNotes notes;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final quiet = text.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final e in notes.entries) ...[
        const SizedBox(height: 8),
        Text('${e.versions.join(', ')} · ${e.date}', style: text.labelLarge),
        for (final c in e.changes) Padding(padding: const EdgeInsets.only(top: 2), child: Text('•  $c')),
      ],
      if (notes.text.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(notes.text)),
      const SizedBox(height: 8),
      Text(notes.explanation, style: quiet),
      if (notes.sourceUrl != null)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(style: TextButton.styleFrom(padding: EdgeInsets.zero), onPressed: () => launchUrl(Uri.parse(notes.sourceUrl!), mode: LaunchMode.externalApplication), child: const Text('Open the maker\'s page')),
        ),
      if (notes.unread) Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: retry, child: const Text('Try again'))),
    ]);
  }
}
