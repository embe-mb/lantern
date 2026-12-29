import 'package:material_ui/material_ui.dart';

import '../core/effects.dart';
import '../core/hub.dart';
import '../core/models.dart';
import '../core/scenes.dart';
import '../main.dart';
import 'controls.dart';
import 'device_card.dart';
import 'room_page.dart';
import 'theme.dart';

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final rooms = hub.visibleGroups;
    final grouped = {for (final g in hub.groups) ...g.memberIds};
    final loose = hub.devices.where((d) => d.isLight && !grouped.contains(d.ieee)).toList();
    final lit = hub.devices.where((d) => d.isLight && hub.isOn(d)).length;
    return CustomScrollView(slivers: [
      SliverAppBar.large(
        title: const Text('Home'),
        actions: [
          IconButton(tooltip: 'Arrange rooms', icon: const Icon(Icons.swap_vert), onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const ArrangeRoomsPage()))),
          IconButton(tooltip: 'Add a room', icon: const Icon(Icons.add), onPressed: () => addRoom(context, hub)),
          const SizedBox(width: 8),
        ],
      ),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        sliver: SliverList.list(children: [
          for (final d in hub.devices)
            if (DeviceCard.fits(d)) Padding(padding: const EdgeInsets.only(bottom: 14), child: DeviceCard(d)),
          Row(children: [
            Expanded(child: Text(lit == 0 ? 'All lights are off' : '$lit ${lit == 1 ? 'light' : 'lights'} on', style: Theme.of(context).textTheme.titleMedium)),
            if (lit > 0) TextButton.icon(onPressed: hub.everythingOff, icon: const Icon(Icons.power_settings_new), label: const Text('All off')),
          ]),
          const SizedBox(height: 8),
          if (hub.groups.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(children: [
                  const Text('Put lights in a room to switch them together and give them scenes.', textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: () => addRoom(context, hub), child: const Text('Add a room')),
                ]),
              ),
            ),
          for (final g in rooms) Padding(padding: const EdgeInsets.only(bottom: 14), child: RoomCard(g)),
          if (loose.isNotEmpty) ...[
            Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text('Not in a room', style: Theme.of(context).textTheme.titleMedium)),
            for (final d in loose) Padding(padding: const EdgeInsets.only(bottom: 8), child: LightTile(d)),
          ],
        ]),
      ),
    ]);
  }
}

Future<void> addRoom(BuildContext context, Hub hub) async {
  final name = await askName(context, title: 'New room', action: 'Add');
  if (name == null || !context.mounted) return;
  int? id;
  if (!await attempt(context, () async => id = await hub.addGroup(name)) || !context.mounted) return;
  await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MembersPage(id!)));
}

class RoomCard extends StatelessWidget {
  const RoomCard(this.group, {super.key});
  final Group group;

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final lights = hub.controllable(group);
    final scenes = hub.scenes(group);
    final on = lights.where(hub.isOn).toList();
    final looks = [for (final d in on) Look.fromState(d, hub.stateOf(d))];
    final glow = [for (final l in looks) lookColor(l)!].take(4).toList();
    final playing = {for (final l in looks) if (l.effect != null) effectById(l.effect!).name};
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final dimmable = lights.any((d) => d.brightness != null);
    return Card(
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 500),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: glow.isEmpty
                ? [scheme.surfaceContainerLow, scheme.surfaceContainerLow]
                : [for (final c in glow.length == 1 ? [glow.first, glow.first] : glow) Color.alphaBlend(c.withValues(alpha: .28), scheme.surfaceContainerLow)],
          ),
        ),
        child: InkWell(
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => RoomPage(group.id))),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 12, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(group.name, style: text.titleLarge, maxLines: 1, overflow: TextOverflow.ellipsis),
                    Text(
                      lights.isEmpty
                          ? 'No lights yet'
                          : [
                              on.isEmpty ? 'Off' : (on.length == lights.length ? (lights.length == 1 ? 'On' : 'All on') : '${on.length} of ${lights.length} on'),
                              if (playing.isNotEmpty) '${playing.join(', ')} playing',
                            ].join(' · '),
                      style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ]),
                ),
                if (hub.groupMixed(group)) TextButton(onPressed: () => hub.setGroupPower(group, true), child: const Text('All on')),
                if (lights.isNotEmpty) Switch(value: on.isNotEmpty, onChanged: (v) => hub.setGroupPower(group, v)),
              ]),
              if (on.isNotEmpty && dimmable)
                LiveSlider(label: '${group.name} brightness', value: hub.groupBrightness(group), min: 0, max: 254, activeColor: scheme.primary, onChanged: (v) => hub.setGroup(group, {'brightness': v.round().clamp(1, 254)})),
              if (scenes.isNotEmpty) ...[
                const SizedBox(height: 6),
                SizedBox(
                  height: 40,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: scenes.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (_, i) => SceneChip(group, scenes[i]),
                  ),
                ),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

/// The colors a scene paints, for its icon. Null for one made elsewhere.
List<Color>? sceneColors(Recipe? r) {
  if (r == null) return null;
  final out = <Color>[];
  for (final l in r.looks.values) {
    if (!l.on) continue;
    if (l.effect != null && !l.tint) {
      out.addAll(effectById(l.effect!).palette.take(2));
    } else {
      out.add(lookColor(l)!);
    }
  }
  return out.take(6).toList();
}

class SceneDot extends StatelessWidget {
  const SceneDot(this.recipe, {super.key, this.size = 24});
  final Recipe? recipe;
  final double size;
  @override
  Widget build(BuildContext context) {
    final c = sceneColors(recipe);
    final scheme = Theme.of(context).colorScheme;
    if (c == null || c.isEmpty) return Icon(c == null ? Icons.wb_twilight : Icons.power_settings_new, size: size * .85, color: scheme.onSurfaceVariant);
    return Container(width: size, height: size, decoration: BoxDecoration(shape: BoxShape.circle, color: c.first, gradient: c.length == 1 ? null : SweepGradient(colors: [...c, c.first])));
  }
}

class SceneChip extends StatelessWidget {
  const SceneChip(this.group, this.scene, {super.key});
  final Group group;
  final SceneRef scene;
  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    return ChoiceChip(
      showCheckmark: false,
      avatar: SceneDot(hub.recipes(group)[scene.id]),
      label: Text(scene.name),
      selected: hub.activeScene[group.id] == scene.id,
      onSelected: (_) => hub.recall(group, scene.id),
    );
  }
}

class LightTile extends StatelessWidget {
  const LightTile(this.device, {super.key, this.onTap});
  final Device device;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final look = Look.fromState(device, hub.stateOf(device));
    final gone = hub.availability(device) == false;
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(16, 4, 10, 4),
        leading: LookDot(look, icon: device.isLight ? Icons.lightbulb_outline : Icons.power_outlined),
        title: Text(device.name),
        subtitle: Text(gone ? 'Not reachable' : lookSummary(look, dimmable: device.brightness != null)),
        trailing: Switch(value: look.on, onChanged: (v) => hub.setPower(device, v)),
        onTap: onTap ?? (device.isLight ? () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => LightPage(device.ieee))) : null),
      ),
    );
  }
}

class ArrangeRoomsPage extends StatelessWidget {
  const ArrangeRoomsPage({super.key});
  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final rooms = hub.orderedGroups;
    return Scaffold(
      appBar: AppBar(title: const Text('Arrange rooms')),
      body: Column(children: [
        const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Drag to reorder. Hidden rooms keep working; they are only left off the home screen on this phone.')),
        Expanded(
          child: ReorderableListView(
            onReorderItem: (from, to) {
              final list = [...rooms];
              list.insert(to, list.removeAt(from));
              hub.setOrder(list);
            },
            children: [
              for (final g in rooms)
                ListTile(
                  key: ValueKey(g.id),
                  leading: const Icon(Icons.drag_handle),
                  title: Text(g.name),
                  trailing: IconButton(
                    tooltip: hub.isHidden(g) ? 'Show ${g.name}' : 'Hide ${g.name}',
                    icon: Icon(hub.isHidden(g) ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                    onPressed: () => hub.setHidden(g, !hub.isHidden(g)),
                  ),
                ),
            ],
          ),
        ),
      ]),
    );
  }
}
