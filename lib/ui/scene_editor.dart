import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/hub.dart';
import '../core/models.dart';
import '../core/scenes.dart';
import '../main.dart';
import 'controls.dart';
import 'theme.dart';

class SceneEditor extends StatefulWidget {
  const SceneEditor({super.key, required this.groupId, this.scene});
  final int groupId;
  final SceneRef? scene;
  @override
  State<SceneEditor> createState() => _SceneEditorState();
}

class _SceneEditorState extends State<SceneEditor> {
  Hub? _hub;
  final _name = TextEditingController();
  final Map<String, Look> _looks = {};
  final Set<String> _included = {};
  final Map<String, Look> _before = {}; // to put the room back on cancel
  int _transition = 1;
  bool _preview = true;
  bool _loading = false;
  bool _touched = false; // lights were changed and may need putting back
  double? _saving;
  bool _finished = false; // saved: nothing to put back

  Group? get _group => _hub!.group(widget.groupId);
  List<Device> get _lights => _group == null ? [] : _hub!.controllable(_group!);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hub != null) return;
    _hub = HubScope.of(context);
    for (final d in _lights) {
      _before[d.ieee] = Look.fromState(d, _hub!.stateOf(d));
    }
    final scene = widget.scene;
    final recipe = scene == null ? null : _hub!.recipes(_group!)[scene.id];
    _name.text = scene?.name ?? '';
    if (recipe != null) {
      _transition = recipe.transition;
      for (final d in _lights) {
        final l = recipe.looks[d.ieee];
        _looks[d.ieee] = l ?? _before[d.ieee]!;
        if (l != null) _included.add(d.ieee);
      }
      _applyAll();
    } else {
      _readLights();
      if (scene != null) unawaited(_showForeign(scene));
    }
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _readLights() {
    for (final d in _lights) {
      _looks[d.ieee] = Look.fromState(d, _hub!.stateOf(d));
      _included.add(d.ieee);
    }
  }

  /// Zigbee2MQTT will not say what is in a scene made elsewhere, so turn it
  /// on and read the lights.
  Future<void> _showForeign(SceneRef s) async {
    _loading = true;
    _touched = true;
    await _hub!.recall(_group!, s.id); // reads the lights when it is done
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (!mounted) return;
    setState(() {
      _readLights();
      _loading = false;
    });
  }

  void _applyAll() {
    if (!_preview) return;
    _touched = true;
    for (final d in _lights) {
      if (_included.contains(d.ieee)) unawaited(_hub!.applyLook(d, _looks[d.ieee]!, transition: .3));
    }
  }

  void _change(Device d, Look l) {
    setState(() {
      _looks[d.ieee] = l;
      _included.add(d.ieee);
    });
    if (!_preview) return;
    _touched = true;
    unawaited(_hub!.applyLook(d, l, transition: .3));
  }

  void _putBack() {
    if (!_touched) return;
    for (final d in _lights) {
      if (_before[d.ieee] case final l?) unawaited(_hub!.putBack(d, l));
    }
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) return toast(context, 'Give the scene a name first.');
    if (_included.isEmpty) return toast(context, 'Include at least one light.');
    setState(() => _saving = 0);
    List<String>? failed;
    final ok = await attempt(context, () async {
      failed = await _hub!.saveScene(
        _group!,
        Recipe(name: name, transition: _transition, looks: {for (final d in _lights) if (_included.contains(d.ieee)) d.ieee: _looks[d.ieee]!.fitTo(d)}),
        id: widget.scene?.id,
        progress: (p) {
          if (mounted) setState(() => _saving = p);
        },
      );
    });
    if (!mounted) return;
    setState(() => _saving = null);
    if (!ok) return;
    final bad = failed!;
    toast(context, bad.isEmpty ? 'Saved $name' : 'Saved, but ${bad.join(', ')} did not answer. Check that it has power, then save again.');
    _finished = true;
    if (bad.isEmpty) Navigator.pop(context);
  }

  Future<void> _delete() async {
    if (!await confirm(context, title: 'Delete ${widget.scene!.name}?', body: 'Remotes and automations that use this scene will stop working.', action: 'Delete') || !mounted) return;
    if (await attempt(context, () => _hub!.deleteScene(_group!, widget.scene!.id)) && mounted) {
      Navigator.pop(context); // which puts the lights back
    }
  }

  Future<void> _openLight(Device d) => _sheet(d, d.name, () => _looks[d.ieee]!, (l) => _change(d, l));

  Future<void> _openAll() {
    final targets = _lights.where((d) => _included.contains(d.ieee) && d.isLight).toList();
    if (targets.isEmpty) return Future.value();
    // Offer what the most capable light can do; the others get the nearest.
    targets.sort((a, b) => b.effectValues.length.compareTo(a.effectValues.length));
    var all = _looks[targets.first.ieee]!;
    return _sheet(targets.first, 'All ${targets.length} lights', () => all, (l) {
      all = l;
      for (final d in targets) {
        _change(d, l.fitTo(d));
      }
    }, note: 'Lights that cannot play an animation get a matching color instead.');
  }

  Future<void> _sheet(Device d, String title, Look Function() look, ValueChanged<Look> changed, {String? note}) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        useSafeArea: true,
        builder: (_) => StatefulBuilder(
          builder: (context, refresh) => DraggableScrollableSheet(
            expand: false,
            initialChildSize: .75,
            maxChildSize: .95,
            builder: (context, scroll) => ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(20, 0, 20, 32), children: [
              Text(title, style: Theme.of(context).textTheme.titleLarge),
              if (note != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(note)),
              const SizedBox(height: 16),
              LookControls(
                device: d,
                look: look(),
                onChanged: (l) {
                  changed(l);
                  if (context.mounted) refresh(() {});
                },
              ),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    HubScope.of(context);
    final busy = _saving != null;
    final text = Theme.of(context).textTheme;
    if (_group == null) return Scaffold(appBar: AppBar(), body: const Center(child: Text('This room no longer exists.')));
    return PopScope(
      canPop: !busy,
      // Covers the cancel button and the back gesture alike.
      onPopInvokedWithResult: (popped, _) {
        if (popped && !_finished) _putBack();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Cancel',
            icon: const Icon(Icons.close),
            onPressed: busy ? null : () => Navigator.pop(context),
          ),
          title: Text(widget.scene == null ? 'New scene' : 'Edit scene'),
          actions: [
            if (widget.scene != null) IconButton(tooltip: 'Delete scene', icon: const Icon(Icons.delete_outline), onPressed: busy ? null : _delete),
            Padding(padding: const EdgeInsets.only(right: 12), child: FilledButton(onPressed: busy || _loading ? null : _save, child: const Text('Save'))),
          ],
          bottom: busy ? PreferredSize(preferredSize: const Size.fromHeight(4), child: LinearProgressIndicator(value: _saving == 0 ? null : _saving)) : null,
        ),
        body: AbsorbPointer(
          absorbing: busy,
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
            TextField(controller: _name, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Scene name', hintText: 'Movie night')),
            if (widget.scene != null && _hub!.recipes(_group!)[widget.scene!.id] == null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Card(
                  child: ListTile(
                    leading: _loading ? const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 3)) : const Icon(Icons.info_outline),
                    title: Text(_loading ? 'Turning the scene on to read it…' : 'This scene was made outside the app'),
                    subtitle: const Text('Below is how the lights look with it on. Pick an animation for any light that should have one, then save.'),
                  ),
                ),
              ),
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              title: const Text('Show changes on the lights'),
              value: _preview,
              onChanged: (v) {
                setState(() => _preview = v);
                if (v) _applyAll();
              },
            ),
            Row(children: [
              const SizedBox(width: 4),
              Expanded(child: Text('Fade in over', style: text.bodyLarge)),
              DropdownButton<int>(
                value: _transition,
                items: [for (final s in {0, 1, 2, 3, 5, 10, 30, 60, _transition}.toList()..sort()) DropdownMenuItem(value: s, child: Text(s == 0 ? 'No fade' : '$s s'))],
                onChanged: (v) => setState(() => _transition = v!),
              ),
              const SizedBox(width: 8),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: Text('Lights', style: text.titleMedium)),
              TextButton.icon(onPressed: _openAll, icon: const Icon(Icons.format_paint_outlined), label: const Text('Set all')),
            ]),
            for (final d in _lights)
              Padding(padding: const EdgeInsets.only(bottom: 8), child: _row(d)),
            const Text('Unticked lights are left as they are when the scene is turned on.'),
          ]),
        ),
      ),
    );
  }

  Widget _row(Device d) {
    final look = _looks[d.ieee] ??= Look.fromState(d, _hub!.stateOf(d));
    final inside = _included.contains(d.ieee);
    return Card(
      child: Opacity(
        opacity: inside ? 1 : .5,
        child: ListTile(
          contentPadding: const EdgeInsets.only(left: 6, right: 10),
          leading: Row(mainAxisSize: MainAxisSize.min, children: [
            Checkbox(value: inside, semanticLabel: 'Include ${d.name}', onChanged: (v) => setState(() => v! ? _included.add(d.ieee) : _included.remove(d.ieee))),
            LookDot(look, size: 36),
          ]),
          title: Text(d.name),
          subtitle: Text(inside ? lookSummary(look, dimmable: d.brightness != null) : 'Left alone'),
          trailing: Switch(value: look.on, onChanged: inside ? (v) => _change(d, look.copyWith(on: v)) : null),
          onTap: inside && d.isLight ? () => _openLight(d) : null,
        ),
      ),
    );
  }
}
