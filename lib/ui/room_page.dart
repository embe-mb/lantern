import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../core/scenes.dart';
import '../main.dart';
import 'controls.dart';
import 'devices_page.dart';
import 'home_page.dart';
import 'scene_editor.dart';
import 'theme.dart';

class RoomPage extends StatelessWidget {
  const RoomPage(this.groupId, {super.key});
  final int groupId;

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final g = hub.group(groupId);
    if (g == null) return Scaffold(appBar: AppBar(), body: const Center(child: Text('This room no longer exists.')));
    final members = hub.members(g);
    final text = Theme.of(context).textTheme;
    final switchable = hub.controllable(g);
    void edit([SceneRef? s]) => Navigator.push(context, MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => SceneEditor(groupId: g.id, scene: s)));

    return Scaffold(
      appBar: AppBar(
        title: Text(g.name),
        actions: [
          if (hub.groupMixed(g)) TextButton(onPressed: () => hub.setGroupPower(g, true), child: const Text('All on')),
          if (switchable.isNotEmpty) Switch(value: hub.groupOn(g), onChanged: (v) => hub.setGroupPower(g, v)),
          PopupMenuButton<String>(
            onSelected: (v) async {
              switch (v) {
                case 'members':
                  await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MembersPage(g.id)));
                case 'rename':
                  final name = await askName(context, title: 'Rename room', initial: g.name);
                  if (name != null && name != g.name && context.mounted) await attempt(context, () => hub.renameGroup(g, name));
                case 'delete':
                  if (await confirm(context, title: 'Delete ${g.name}?', body: 'Its lights stay on the network, but its ${hub.scenes(g).length} scenes are deleted.', action: 'Delete') && context.mounted) {
                    if (await attempt(context, () => hub.removeGroup(g)) && context.mounted) Navigator.pop(context);
                  }
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'members', child: Text('Choose lights')),
              PopupMenuItem(value: 'rename', child: Text('Rename')),
              PopupMenuItem(value: 'delete', child: Text('Delete room')),
            ],
          ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
        if (hub.groupOn(g) && switchable.any((d) => d.brightness != null))
          LiveSlider(label: 'Room brightness', value: hub.groupBrightness(g), min: 0, max: 254, onChanged: (v) => hub.setGroup(g, {'brightness': v.round().clamp(1, 254)})),
        const SizedBox(height: 8),
        if (switchable.isNotEmpty) ...[
          Row(children: [
            Expanded(child: Text('Scenes', style: text.titleMedium)),
            TextButton.icon(onPressed: edit, icon: const Icon(Icons.add), label: const Text('New scene')),
          ]),
          if (hub.scenes(g).isEmpty)
            const Card(child: Padding(padding: EdgeInsets.all(18), child: Text('A scene remembers how every light in this room looks, animations included, and brings it back in one tap.'))),
          for (final s in hub.scenes(g))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                child: ListTile(
                  selected: hub.activeScene[g.id] == s.id,
                  leading: SizedBox.square(dimension: 40, child: Center(child: SceneDot(hub.recipes(g)[s.id], size: 36))),
                  title: Text(s.name),
                  subtitle: Text(_describe(hub.recipes(g)[s.id])),
                  onTap: () => hub.recall(g, s.id),
                  trailing: IconButton(tooltip: 'Edit ${s.name}', icon: const Icon(Icons.edit_outlined), onPressed: () => edit(s)),
                ),
              ),
            ),
          const SizedBox(height: 16),
        ],
        Row(children: [
          Expanded(child: Text('Lights and devices', style: text.titleMedium)),
          TextButton(onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MembersPage(g.id))), child: const Text('Choose')),
        ]),
        for (final d in members)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: d.switchable ? LightTile(d) : DeviceTile(d),
          ),
      ]),
    );
  }

  static String _describe(Recipe? r) {
    if (r == null) return 'Made outside this app';
    final on = r.looks.values.where((l) => l.on);
    if (on.isEmpty) return 'Everything off';
    final moving = on.where((l) => l.effect != null).length;
    return '${on.length} ${on.length == 1 ? 'light' : 'lights'} on${moving > 0 ? ', $moving animated' : ''}';
  }
}

class LightPage extends StatelessWidget {
  const LightPage(this.ieee, {super.key});
  final String ieee;

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final d = hub.device(ieee);
    if (d == null) return Scaffold(appBar: AppBar(), body: const Center(child: Text('This light is no longer on the network.')));
    final look = Look.fromState(d, hub.stateOf(d));
    return Scaffold(
      appBar: AppBar(
        title: Text(d.name),
        actions: [
          IconButton(tooltip: 'Device details', icon: const Icon(Icons.tune), onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => DevicePage(ieee)))),
          Switch(value: look.on, onChanged: (v) => hub.setPower(d, v)),
          const SizedBox(width: 8),
        ],
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 32), children: [
        if (d.note.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 14), child: Text(d.note, style: Theme.of(context).textTheme.bodyMedium)),
        LookControls(device: d, look: look, onChanged: (l) => hub.applyLook(d, l, transition: .3)),
      ]),
    );
  }
}

class MembersPage extends StatefulWidget {
  const MembersPage(this.groupId, {super.key});
  final int groupId;
  @override
  State<MembersPage> createState() => _MembersPageState();
}

class _MembersPageState extends State<MembersPage> {
  final _busy = <String>{};

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final g = hub.group(widget.groupId);
    if (g == null) return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));
    final inside = g.memberIds.toSet();
    final all = hub.devices.where((d) => d.switchable || inside.contains(d.ieee)).toList();
    return Scaffold(
      appBar: AppBar(title: Text('Lights in ${g.name}')),
      body: ListView(children: [
        for (final d in all)
          CheckboxListTile(
            value: inside.contains(d.ieee),
            title: Text(d.name),
            subtitle: Text(d.note.isNotEmpty ? d.note : d.product),
            secondary: _busy.contains(d.ieee) ? const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 3)) : null,
            onChanged: _busy.contains(d.ieee)
                ? null
                : (v) async {
                    setState(() => _busy.add(d.ieee));
                    await attempt(context, () => hub.setMember(g, d, v!));
                    if (mounted) setState(() => _busy.remove(d.ieee));
                  },
          ),
        const Padding(padding: EdgeInsets.all(20), child: Text('A light can be in several rooms. After adding one, edit the room\'s scenes to include it.')),
      ]),
    );
  }
}
