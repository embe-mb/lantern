import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/connection.dart';
import '../core/discovery.dart';
import '../main.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key});
  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  final _address = TextEditingController();
  final _token = TextEditingController();
  final _found = <Uri>[];
  StreamSubscription<Uri>? _search;
  bool _searching = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final a = HubScope.of(context).address;
      if (a == null) return _look();
      _address.text = '${a.url}';
      _token.text = a.token;
    });
  }

  @override
  void dispose() {
    _search?.cancel();
    _address.dispose();
    _token.dispose();
    super.dispose();
  }

  void _look() {
    _search?.cancel();
    setState(() {
      _found.clear();
      _searching = true;
    });
    _search = findServers().listen((u) => setState(() => _found.add(u)), onDone: () => setState(() => _searching = false));
  }

  void _connect([Uri? found]) {
    final url = found ?? ServerAddress.parse(_address.text);
    if (url == null) return setState(() => _error = 'That does not look like an address.');
    _search?.cancel();
    setState(() {
      _error = null;
      _searching = false;
      _address.text = '$url';
    });
    HubScope.of(context).connect(ServerAddress(url, token: _token.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final hub = HubScope.of(context);
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final trying = hub.address != null && hub.status != LinkStatus.unauthorized;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: ListView(padding: const EdgeInsets.all(24), children: [
              const SizedBox(height: 24),
              Icon(Icons.light, size: 72, color: scheme.primary),
              const SizedBox(height: 12),
              Text('Lantern', textAlign: TextAlign.center, style: text.headlineMedium),
              const SizedBox(height: 8),
              Text('Connect to the Zigbee2MQTT that runs your Zigbee network.', textAlign: TextAlign.center, style: text.bodyLarge),
              const SizedBox(height: 24),
              if (trying)
                Card(
                  child: ListTile(
                    leading: const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 3)),
                    title: Text(hub.status == LinkStatus.offline ? 'Cannot reach ${hub.address!.label}' : 'Connecting to ${hub.address!.label}'),
                    subtitle: hub.status == LinkStatus.offline ? const Text('Still trying. Is this phone on the home network, and is Zigbee2MQTT running?') : null,
                    trailing: IconButton(tooltip: 'Stop', icon: const Icon(Icons.close), onPressed: () => hub.disconnect(forget: true)),
                  ),
                )
              else ...[
                Row(children: [
                  Expanded(child: Text('On this network', style: text.titleMedium)),
                  TextButton(onPressed: _searching ? null : _look, child: Text(_searching ? 'Searching…' : 'Search again')),
                ]),
                if (_searching) const LinearProgressIndicator(),
                for (final u in _found)
                  Card(
                    margin: const EdgeInsets.only(top: 8),
                    child: ListTile(leading: const Icon(Icons.hub_outlined), title: const Text('Zigbee2MQTT'), subtitle: Text('${u.host}:${u.port}'), trailing: const Icon(Icons.chevron_right), onTap: () => _connect(u)),
                  ),
                if (!_searching && _found.isEmpty) const Padding(padding: EdgeInsets.only(top: 8), child: Text('Nothing found yet. You can type the address below.')),
              ],
              const SizedBox(height: 28),
              Text('Or type its address', style: text.titleMedium),
              const SizedBox(height: 12),
              TextField(
                controller: _address,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: InputDecoration(labelText: 'Address', hintText: '192.168.1.20:8080', errorText: _error),
                onSubmitted: (_) => _connect(),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _token,
                obscureText: true,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: 'Access token (only if you set one)',
                  errorText: hub.status == LinkStatus.unauthorized ? 'Zigbee2MQTT did not accept this token.' : null,
                ),
                onSubmitted: (_) => _connect(),
              ),
              const SizedBox(height: 16),
              FilledButton(onPressed: _connect, child: const Text('Connect')),
              const SizedBox(height: 16),
              Text('It is the same address you open in a browser to see the Zigbee2MQTT page.', style: text.bodySmall, textAlign: TextAlign.center),
            ]),
          ),
        ),
      ),
    );
  }
}
