import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/connection.dart';
import '../main.dart';
import 'devices_page.dart';
import 'home_page.dart';
import 'settings_page.dart';
import 'theme.dart';
import 'updates_page.dart';

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _tab = 0;
  StreamSubscription<String>? _notices;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _notices ??= HubScope.of(context).notices.listen((m) {
      if (mounted) toast(context, m);
    });
  }

  @override
  void dispose() {
    _notices?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final updates = hub.withUpdates.length + (hub.newerZ2m.isEmpty ? 0 : 1);
    final bridgeDown = hub.status != LinkStatus.online;
    return Scaffold(
      body: Column(children: [
        if (bridgeDown)
          Material(
            color: Theme.of(context).colorScheme.errorContainer,
            child: SafeArea(
              bottom: false,
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.cloud_off),
                title: Text(hub.status == LinkStatus.unauthorized ? 'Zigbee2MQTT no longer accepts the token' : (hub.z2mUpdate?.switching ?? false) ? 'Zigbee2MQTT is switching to its new version…' : 'Reconnecting to Zigbee2MQTT…'),
                trailing: TextButton(onPressed: hub.resume, child: const Text('Try now')),
              ),
            ),
          ),
        Expanded(
          child: MediaQuery.removePadding(
            context: context,
            removeTop: bridgeDown,
            child: [const HomePage(), const DevicesPage(), const UpdatesPage(), const SettingsPage()][_tab],
          ),
        ),
      ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          const NavigationDestination(icon: Icon(Icons.light_outlined), selectedIcon: Icon(Icons.light), label: 'Home'),
          const NavigationDestination(icon: Icon(Icons.sensors), label: 'Devices'),
          NavigationDestination(icon: Badge(isLabelVisible: updates > 0, label: Text('$updates'), child: const Icon(Icons.system_update_alt)), label: 'Updates'),
          const NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
        ],
      ),
    );
  }
}
