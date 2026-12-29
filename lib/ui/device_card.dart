import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../main.dart';
import 'devices_page.dart';
import 'theme.dart';

const _good = Color(0xFF5BC58A), _fair = Color(0xFFE9B949), _bad = Color(0xFFE5654B);

/// One reading as a labelled meter. [fill] is null when the number has no
/// scale to be measured against.
class Meter {
  const Meter(this.label, this.value, {this.detail = '', this.fill, this.color});
  final String label, value, detail;
  final double? fill;
  final Color? color;
}

/// The readings worth a glance, most telling first. Anything else is on the
/// device's own page.
List<Meter> metersOf(Device d, Json s) {
  final out = <Meter>[];
  num? n(String name) => s[d.expose(name)?.property] is num ? s[d.expose(name)!.property] as num : null;
  bool has(String name) => d.expose(name) != null;

  if (has('pm25') || has('air_quality')) {
    final pm = n('pm25');
    final word = '${s['air_quality'] ?? ''}'.replaceAll('_', ' ');
    final color = switch (word) {
      'excellent' || 'good' => _good,
      'moderate' => _fair,
      'poor' || 'unhealthy' || 'hazardous' => _bad,
      _ => pm == null ? null : (pm <= 35 ? _good : pm <= 85 ? _fair : _bad),
    };
    out.add(Meter(
      'Air',
      word.isEmpty || word == 'unknown' ? (pm == null ? '–' : '$pm µg/m³') : word[0].toUpperCase() + word.substring(1),
      detail: pm == null ? '' : '$pm µg/m³ of fine dust',
      // Full is clean, so all the meters read the same way.
      fill: pm == null ? null : (1 - pm / 150).clamp(0, 1).toDouble(),
      color: color,
    ));
  }
  if (n('filter_age') case final age?) {
    // The service life is only given in words: "older than 6 months".
    final months = int.tryParse(RegExp(r'older than (\d+) months').firstMatch(d.expose('replace_filter')?.description ?? '')?.group(1) ?? '');
    final due = s['replace_filter'] == true;
    final left = months == null ? null : (1 - age / (months * 30 * 1440)).clamp(0, 1).toDouble();
    out.add(Meter(
      'Filter',
      due ? 'Replace it' : (left == null ? duration(age) : '${(left * 100).round()}% left'),
      detail: 'Used for ${duration(age)}',
      fill: due ? 0 : left,
      color: due || (left != null && left < .1) ? _bad : (left != null && left < .3 ? _fair : _good),
    ));
  }
  if (n('device_age') case final age?) {
    final year = age ~/ 525600;
    out.add(Meter('Running time', duration(age), detail: 'Year ${year + 1}', fill: (age % 525600) / 525600));
  }
  if (n('temperature') case final t?) out.add(Meter('Temperature', '$t ${d.expose('temperature')!.unit}'));
  if (n('humidity') case final h?) out.add(Meter('Humidity', '$h%', fill: (h / 100).clamp(0, 1).toDouble(), color: h < 25 || h > 65 ? _fair : _good));
  if (n('co2') case final c?) out.add(Meter('CO₂', '$c ppm', fill: (1 - (c - 400) / 1600).clamp(0, 1).toDouble(), color: c < 1000 ? _good : (c < 1500 ? _fair : _bad)));
  if (n('power') case final p?) out.add(Meter('Power', '$p W'));
  for (final (name, label, yes, no) in const [('occupancy', 'Motion', 'Detected', 'None'), ('contact', 'Door', 'Closed', 'Open'), ('water_leak', 'Water', 'Leak!', 'Dry'), ('smoke', 'Smoke', 'Smoke!', 'None')]) {
    final e = d.expose(name);
    if (e == null || s[e.property] == null) continue;
    final on = s[e.property] == e.valueOn;
    out.add(Meter(label, on ? yes : no, color: on && (name == 'water_leak' || name == 'smoke') ? _bad : null));
  }
  if (n('battery') case final b?) out.add(Meter('Battery', '$b%', fill: (b / 100).clamp(0, 1).toDouble(), color: b < 15 ? _bad : (b < 30 ? _fair : _good)));
  return out;
}

/// A device that is not a light, at the top of the home screen.
class DeviceCard extends StatelessWidget {
  const DeviceCard(this.device, {super.key});
  final Device device;

  static bool fits(Device d) => d.supported && !d.isLight && !d.disabled;

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final d = device;
    final s = hub.stateOf(d);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final power = d.mainSwitch;
    final on = power != null && s[power.property] == power.valueOn;
    final meters = metersOf(d, s);
    final mode = s[d.exposes.where((e) => e.type == 'fan').firstOrNull?.feature('mode')?.property];
    final speed = s['fan_speed'];
    final status = [
      if (hub.availability(d) == false) 'Not reachable' else if (power != null) on ? 'On' : 'Off',
      if (on && mode != null) mode == 'auto' ? 'Automatic' : 'Manual',
      if (on && speed is num) 'Fan speed $speed of ${d.expose('fan_speed')?.max ?? 9}',
      if (power == null) d.product,
    ].join(' · ');
    return Card(
      child: InkWell(
        onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => DevicePage(d.ieee))),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 12, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Icon(deviceIcon(d), color: on ? scheme.primary : scheme.onSurfaceVariant),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(d.name, style: text.titleLarge, maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(status, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                ]),
              ),
              if (power != null) Switch(value: on, onChanged: (v) => hub.setDevice(d, {power.property: v ? power.valueOn : power.valueOff})),
            ]),
            for (final m in meters) Padding(padding: const EdgeInsets.only(top: 14, right: 6), child: _MeterRow(m)),
          ]),
        ),
      ),
    );
  }
}

class _MeterRow extends StatelessWidget {
  const _MeterRow(this.meter);
  final Meter meter;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Text(meter.label, style: text.labelLarge),
          const SizedBox(width: 10),
          Expanded(child: Text(meter.detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant))),
          Text(meter.value, style: text.labelLarge),
        ]),
        if (meter.fill != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: ExcludeSemantics(
              child: LinearProgressIndicator(value: meter.fill, minHeight: 8, borderRadius: BorderRadius.circular(4), color: meter.color ?? scheme.primary, backgroundColor: scheme.surfaceContainerHighest),
            ),
          ),
      ]),
    );
  }
}
