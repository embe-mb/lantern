import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/models.dart';
import '../core/release_notes.dart';
import '../main.dart';
import 'theme.dart';

class UpdatesPage extends StatefulWidget {
  const UpdatesPage({super.key});
  @override
  State<UpdatesPage> createState() => _UpdatesPageState();
}

class _UpdatesPageState extends State<UpdatesPage> {
  int _checked = -1, _total = 0;

  Future<void> _checkAll() async {
    final hub = HubScope.of(context);
    final devices = hub.devices.where((d) => d.supportsOta && !(hub.update(d)?.updating ?? false)).toList();
    setState(() {
      _checked = 0;
      _total = devices.length;
    });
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
    final current = hub.devices.where((d) => d.supportsOta && !waiting.contains(d)).toList();
    final never = hub.devices.where((d) => !d.supportsOta).toList();
    final text = Theme.of(context).textTheme;
    final checking = _checked >= 0;
    return CustomScrollView(slivers: [
      SliverAppBar.large(title: const Text('Updates')),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        // Not a lazy list: the cards are few and differ a lot in height, and
        // one rebuilt above the screen would push everything below it.
        sliver: SliverToBoxAdapter(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(waiting.isEmpty ? 'Nothing to update' : '${waiting.length} ${waiting.length == 1 ? 'device has' : 'devices have'} an update', style: text.titleMedium)),
            TextButton(onPressed: checking ? null : _checkAll, child: Text(checking ? 'Checking $_checked of $_total' : 'Check now')),
          ]),
          const SizedBox(height: 8),
          for (final d in waiting) Padding(padding: const EdgeInsets.only(bottom: 14), child: FirmwareCard(d, key: ValueKey(d.ieee), showName: true)),
          if (current.isNotEmpty) ExpansionTile(title: Text('No update waiting (${current.length})'), children: [for (final d in current) ListTile(title: Text(d.name), trailing: Text(d.softwareBuild))]),
          if (never.isNotEmpty) ExpansionTile(title: Text('Cannot be updated here (${never.length})'), children: [for (final d in never) ListTile(title: Text(d.name), subtitle: Text('Zigbee2MQTT has no update support for ${d.vendor} ${d.model}'))]),
        ])),
      ),
    ]);
  }
}

class FirmwareCard extends StatefulWidget {
  const FirmwareCard(this.device, {super.key, this.showName = false});
  final Device device;
  final bool showName;
  @override
  State<FirmwareCard> createState() => _FirmwareCardState();
}

class _FirmwareCardState extends State<FirmwareCard> {
  Future<UpdateNotes>? _notes;
  Object? _notesFor;
  bool _checking = false;

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final d = widget.device;
    final u = hub.update(d);
    final text = Theme.of(context).textTheme;
    final pending = u != null && u.pending;
    if (pending && _notesFor != u.latest) {
      _notesFor = u.latest;
      _notes = hub.releaseNotes.lookUp(d, u);
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (widget.showName) Text(d.name, style: text.titleLarge),
          Text([if (widget.showName) d.product, if (d.softwareBuild.isNotEmpty) 'Now on ${d.softwareBuild}'].join('\n'), style: text.bodyMedium),
          if (!pending)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(children: [
                Expanded(child: Text(!d.supportsOta ? 'Zigbee2MQTT cannot update this model.' : (u == null ? 'Not checked yet' : 'No update waiting'))),
                if (d.supportsOta)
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
            )
          else ...[
            const SizedBox(height: 14),
            Text('What changes', style: text.titleSmall),
            FutureBuilder<UpdateNotes>(
              future: _notes,
              initialData: hub.releaseNotes.known(d, u),
              builder: (_, s) => s.hasData ? _NotesView(s.data!, retry: () => setState(() => _notesFor = null)) : const Padding(padding: EdgeInsets.symmetric(vertical: 14), child: LinearProgressIndicator()),
            ),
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
