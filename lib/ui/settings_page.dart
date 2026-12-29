import 'package:material_ui/material_ui.dart';

import '../main.dart';
import 'theme.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});
  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final stick = (hub.info['coordinator'] as Map?)?['type'];
    return CustomScrollView(slivers: [
      SliverAppBar.large(title: const Text('Settings')),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        sliver: SliverList.list(children: [
          Card(
            child: Column(children: [
              ListTile(leading: const Icon(Icons.hub_outlined), title: const Text('Zigbee2MQTT'), subtitle: Text(hub.address?.label ?? ''), trailing: Text('${hub.info['version'] ?? ''}')),
              if (stick != null) ListTile(leading: const Icon(Icons.usb), title: const Text('Zigbee stick'), trailing: Text('$stick')),
              ListTile(leading: const Icon(Icons.sensors), title: const Text('Devices'), trailing: Text('${hub.devices.length}')),
              ListTile(
                leading: const Icon(Icons.link_off),
                title: const Text('Connect to another'),
                onTap: () async {
                  if (await confirm(context, title: 'Disconnect?', body: 'This phone forgets the address. Your lights, rooms and scenes are not touched.', action: 'Disconnect')) hub.disconnect(forget: true);
                },
              ),
            ]),
          ),
          const SizedBox(height: 16),
          const Card(
            child: Padding(
              padding: EdgeInsets.all(18),
              child: Text('Scenes are stored in the lights themselves, so remotes can use them too. A light whose scene memory is full is set by this app instead. Their animations and settings are kept in Zigbee2MQTT, so every phone with this app sees the same scenes.'),
            ),
          ),
          const SizedBox(height: 16),
          ListTile(title: const Text('Open-source licenses'), onTap: () => showLicensePage(context: context, applicationName: 'Lantern')),
        ]),
      ),
    ]);
  }
}
