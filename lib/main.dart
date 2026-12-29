import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/hub.dart';
import 'core/release_notes.dart';
import 'core/z2m_update.dart';
import 'ui/connect_page.dart';
import 'ui/shell.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final hub = Hub(await SharedPreferences.getInstance(), fetchReleases: httpGet, loadUpdater: () => rootBundle.loadString('assets/$updaterFile'));
  await hub.connectSaved();
  runApp(LanternApp(hub));
}

/// Gives every screen the hub, and rebuilds those that read it.
class HubScope extends InheritedNotifier<Hub> {
  const HubScope({super.key, required Hub hub, required super.child}) : super(notifier: hub);
  static Hub of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<HubScope>()!.notifier!;
}

class LanternApp extends StatefulWidget {
  const LanternApp(this.hub, {super.key});
  final Hub hub;
  @override
  State<LanternApp> createState() => _LanternAppState();
}

class _LanternAppState extends State<LanternApp> {
  late final AppLifecycleListener _life;
  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: widget.hub.resume);
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HubScope(
        hub: widget.hub,
        child: MaterialApp(
          title: 'Lantern',
          debugShowCheckedModeBanner: false,
          theme: lanternTheme(Brightness.light),
          darkTheme: lanternTheme(Brightness.dark),
          home: ListenableBuilder(
            listenable: widget.hub,
            builder: (_, _) => widget.hub.address != null && widget.hub.loaded ? const Shell() : const ConnectPage(),
          ),
        ),
      );
}
