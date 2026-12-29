import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/hub.dart';
import '../core/models.dart';
import '../main.dart';
import 'controls.dart';
import 'room_page.dart';
import 'theme.dart';
import 'updates_page.dart';

IconData deviceIcon(Device d) {
  if (d.isLight) return Icons.lightbulb_outline;
  bool has(String n) => d.expose(n) != null;
  if (d.exposes.any((e) => e.type == 'fan')) return Icons.air;
  if (d.exposes.any((e) => e.type == 'cover')) return Icons.blinds_outlined;
  if (d.exposes.any((e) => e.type == 'lock')) return Icons.lock_outline;
  if (d.exposes.any((e) => e.type == 'climate')) return Icons.thermostat;
  if (d.switchable) return Icons.power_outlined;
  if (has('occupancy') || has('presence')) return Icons.directions_walk;
  if (has('contact')) return Icons.sensor_door_outlined;
  if (has('water_leak')) return Icons.water_drop_outlined;
  if (has('temperature')) return Icons.thermostat;
  if (has('action')) return Icons.touch_app_outlined;
  return Icons.sensors;
}

class DevicesPage extends StatelessWidget {
  const DevicesPage({super.key});
  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    return CustomScrollView(slivers: [
      SliverAppBar.large(title: const Text('Devices'), actions: [
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: FilledButton.tonalIcon(onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const PairPage())), icon: const Icon(Icons.add), label: const Text('Add device')),
        ),
      ]),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        sliver: SliverList.list(children: [for (final d in hub.devices) Padding(padding: const EdgeInsets.only(bottom: 8), child: DeviceTile(d))]),
      ),
    ]);
  }
}

class DeviceTile extends StatelessWidget {
  const DeviceTile(this.device, {super.key});
  final Device device;
  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final s = hub.stateOf(device);
    final battery = s['battery'];
    return Card(
      child: ListTile(
        leading: Icon(deviceIcon(device)),
        title: Text(device.name),
        subtitle: Text(!device.supported ? 'Not supported by Zigbee2MQTT yet' : '${device.vendor} ${device.product}'.trim(), maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (hub.availability(device) == false) const Icon(Icons.cloud_off, semanticLabel: 'Not reachable'),
          if (battery is num) ...[Icon(battery < 15 ? Icons.battery_alert : Icons.battery_std, size: 18), Text('${battery.round()}%')],
          if (hub.update(device)?.available ?? false) const Padding(padding: EdgeInsets.only(left: 8), child: Icon(Icons.system_update_alt, size: 20, semanticLabel: 'Update available')),
        ]),
        onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => DevicePage(device.ieee))),
      ),
    );
  }
}

class DevicePage extends StatelessWidget {
  const DevicePage(this.ieee, {super.key});
  final String ieee;

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final d = hub.device(ieee);
    if (d == null) return Scaffold(appBar: AppBar(), body: const Center(child: Text('This device is no longer on the network.')));
    final text = Theme.of(context).textTheme;
    final state = hub.stateOf(d);

    // Lights have a page of their own; here only what is left over.
    const elsewhere = {'effect', 'effect_speed', 'effect_color', 'gradient_scene', 'linkquality', 'identify'};
    final controls = <Expose>[], settings = <Expose>[], readings = <Expose>[];
    void sort(Expose e) {
      if (elsewhere.contains(e.name)) return;
      if (e.type == 'light') return;
      if (const {'switch', 'fan', 'cover', 'lock', 'climate'}.contains(e.type)) return e.features.forEach(sort);
      if (e.category == 'config') return settings.add(e);
      (e.settable ? controls : readings).add(e);
    }
    d.exposes.forEach(sort);
    final canIdentify = d.effectValues.contains('blink') || d.expose('identify') != null;
    final quality = state['linkquality'];

    return Scaffold(
      appBar: AppBar(
        title: Text(d.name),
        actions: [
          PopupMenuButton<String>(
            onSelected: (v) => v == 'rename' ? _rename(context, hub, d) : _remove(context, hub, d),
            itemBuilder: (_) => const [PopupMenuItem(value: 'rename', child: Text('Rename')), PopupMenuItem(value: 'remove', child: Text('Remove from network'))],
          ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
        Text('${d.vendor} ${d.product}'.trim(), style: text.titleMedium),
        if (d.note.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(d.note)),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (d.isLight) FilledButton.icon(onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => LightPage(ieee))), icon: const Icon(Icons.lightbulb_outline), label: const Text('Light controls')),
          if (canIdentify)
            OutlinedButton.icon(
              // Straight through: a blink is not a change of mood or scene.
              onPressed: () => hub.identify(d),
              icon: const Icon(Icons.notifications_active_outlined),
              label: const Text('Find it'),
            ),
          OutlinedButton.icon(onPressed: () => _rename(context, hub, d), icon: const Icon(Icons.edit_outlined), label: const Text('Rename')),
        ]),
        if (!d.supported) const Padding(padding: EdgeInsets.only(top: 16), child: Text('Zigbee2MQTT does not know this model yet, so there is nothing to control.')),
        _section(context, 'Controls', [for (final e in controls) ExposeRow(d, e)]),
        _section(context, 'Readings', [for (final e in readings) ExposeRow(d, e)]),
        _section(context, 'Settings', [for (final e in settings) ExposeRow(d, e)]),
        const SizedBox(height: 20),
        Text('Firmware', style: text.titleMedium),
        const SizedBox(height: 8),
        FirmwareCard(d, key: ValueKey(ieee)),
        _section(context, 'About', [
          ListTile(title: const Text('Model'), trailing: Text(d.model)),
          if (quality is num) ListTile(title: const Text('Signal'), subtitle: Text(d.isRouter ? 'Also passes on signals for other devices' : 'Battery or end device'), trailing: Text('${quality > 120 ? 'Strong' : quality > 60 ? 'Good' : 'Weak'} ($quality)')),
          ListTile(title: const Text('Address'), trailing: SelectableText(d.ieee)),
        ]),
      ]),
    );
  }

  Widget _section(BuildContext context, String title, List<Widget> rows) => rows.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Card(child: Column(children: rows)),
          ]),
        );

  Future<void> _rename(BuildContext context, Hub hub, Device d) async {
    final name = await askName(context, title: 'Rename ${d.name}', initial: d.name);
    if (name != null && name != d.name && context.mounted) await attempt(context, () => hub.renameDevice(d, name));
  }

  Future<void> _remove(BuildContext context, Hub hub, Device d) async {
    if (!await confirm(context, title: 'Remove ${d.name}?', body: 'It leaves the network and its rooms and scenes. To use it again you have to pair it again.', action: 'Remove') || !context.mounted) return;
    try {
      await hub.removeDevice(d);
    } catch (e) {
      if (!context.mounted) return;
      if (!await confirm(context, title: 'It did not answer', body: '$e\n\nForget it anyway? If it is still working somewhere, reset it before pairing it again.', action: 'Forget it') || !context.mounted) return;
      if (!await attempt(context, () => hub.removeDevice(d, force: true))) return;
    }
    if (context.mounted) Navigator.pop(context);
  }
}

/// One property of any device, drawn from its description.
class ExposeRow extends StatelessWidget {
  const ExposeRow(this.device, this.expose, {super.key});
  final Device device;
  final Expose expose;

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final e = expose;
    final value = hub.stateOf(device)[e.property];
    void set(Object? v) => hub.setDevice(device, {e.property: v});
    final hint = e.description.isEmpty ? null : Text(e.description);
    final title = Text(e.label);

    if (e.settable && e.type == 'binary') {
      return SwitchListTile(title: title, subtitle: hint, value: value == e.valueOn, onChanged: (v) => set(v ? e.valueOn : e.valueOff));
    }
    if (e.settable && e.type == 'enum') {
      if (e.values.length == 1) return ListTile(title: title, subtitle: hint, trailing: OutlinedButton(onPressed: () => set(e.values.first), child: const Text('Run')));
      return ListTile(
        title: title,
        subtitle: hint,
        trailing: DropdownButton<String>(
          value: e.values.contains('$value') ? '$value' : null,
          hint: const Text('Choose'),
          items: [for (final v in e.values) DropdownMenuItem(value: v, child: Text(_words(v)))],
          onChanged: set,
        ),
      );
    }
    if (e.settable && e.type == 'numeric' && e.min != null && e.max != null && e.max! > e.min!) {
      final step = e.step ?? 1;
      return ListTile(
        title: Row(children: [Expanded(child: title), Text(_show(value))]),
        subtitle: LiveSlider(
          label: e.label,
          value: value is num ? value.toDouble() : e.min!.toDouble(),
          min: e.min!.toDouble(),
          max: e.max!.toDouble(),
          onChanged: (v) {
            final stepped = e.min! + ((v - e.min!) / step).round() * step;
            set(step is int && e.min is int ? stepped.round() : double.parse(stepped.toStringAsFixed(3)));
          },
        ),
      );
    }
    if (e.settable && (e.type == 'numeric' || e.type == 'text')) {
      return ListTile(
        title: title,
        subtitle: hint,
        trailing: Text(_show(value)),
        onTap: () async {
          final typed = await askName(context, title: e.label, initial: value == null ? '' : '$value', action: 'Set');
          if (typed == null) return;
          final n = num.tryParse(typed);
          if (e.type == 'numeric' && n == null) {
            if (context.mounted) toast(context, 'That is not a number.');
            return;
          }
          set(e.type == 'numeric' ? n : typed);
        },
      );
    }
    return ListTile(title: title, subtitle: hint, trailing: Text(_show(value)));
  }

  String _show(Object? v) {
    final e = expose;
    if (v == null) return '–';
    if (e.type == 'binary') return v == e.valueOn ? 'Yes' : 'No';
    if (v is num) {
      if (e.unit == 'minutes' && v >= 2880) return '${(v / 1440).round()} days';
      return '$v${e.unit.isEmpty ? '' : ' ${e.unit}'}';
    }
    if (v is Map || v is List) return '…';
    return _words('$v');
  }

  static String _words(String v) {
    final t = v.replaceAll('_', ' ');
    return t.isEmpty ? '–' : t[0].toUpperCase() + t.substring(1);
  }
}

class PairPage extends StatefulWidget {
  const PairPage({super.key});
  @override
  State<PairPage> createState() => _PairPageState();
}

class _PairPageState extends State<PairPage> {
  static const _seconds = 240;
  Hub? _hub;
  int _left = 0;
  Timer? _tick;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hub != null) return;
    _hub = HubScope.of(context);
    _hub!.joins.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _start() async {
    if (!mounted || !await attempt(context, () => _hub!.permitJoin(_seconds))) return;
    if (!mounted) {
      unawaited(_hub!.permitJoin(0).catchError((_) {}));
      return;
    }
    setState(() => _left = _seconds);
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 1), (t) {
      if (_left <= 1) t.cancel();
      setState(() => _left--);
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    // Never leave the network open for strangers' devices.
    if (_left > 0) unawaited(_hub!.permitJoin(0).catchError((_) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Add a device')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        if (_left > 0) ...[
          LinearProgressIndicator(value: _left / _seconds),
          const SizedBox(height: 12),
          Text('Looking for new devices (${_left ~/ 60}:${(_left % 60).toString().padLeft(2, '0')})', style: text.titleMedium),
        ] else
          FilledButton(onPressed: _start, child: const Text('Search for devices')),
        const SizedBox(height: 12),
        const Text('Put the device in pairing mode. New bulbs usually start by themselves when switched on; one used before must be reset first. Its manual says how. The first few minutes work best close to the Zigbee stick or another powered device.'),
        const SizedBox(height: 20),
        for (final j in hub.joins)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: switch (j.stage) {
                'ready' => const Icon(Icons.check_circle, color: Colors.green),
                'failed' || 'unsupported' => const Icon(Icons.error_outline),
                _ => const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 3)),
              },
              title: Text(hub.device(j.ieee)?.product.isNotEmpty ?? false ? hub.device(j.ieee)!.product : j.name),
              subtitle: Text(switch (j.stage) {
                'ready' => 'Ready. Tap to name it.',
                'failed' => 'It stopped answering. Reset it and try again.',
                'unsupported' => 'Joined, but Zigbee2MQTT does not know this model yet.',
                'reading' => 'Finding out what it can do…',
                _ => 'Joined the network',
              }),
              onTap: hub.device(j.ieee) == null
                  ? null
                  : () async {
                      final d = hub.device(j.ieee)!;
                      final name = await askName(context, title: 'Name this device', initial: d.name == d.ieee ? '' : d.name);
                      if (name != null && name != d.name && context.mounted) await attempt(context, () => hub.renameDevice(d, name));
                    },
            ),
          ),
      ]),
    );
  }
}
