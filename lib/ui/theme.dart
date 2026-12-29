import 'package:material_ui/material_ui.dart';

import '../core/color.dart';
import '../core/effects.dart';
import '../core/scenes.dart';

const _ember = Color(0xFFE8912D);

ThemeData lanternTheme(Brightness b) {
  final dark = b == Brightness.dark;
  final scheme = ColorScheme.fromSeed(seedColor: _ember, brightness: b).copyWith(
    surface: dark ? const Color(0xFF15120F) : const Color(0xFFFBF7F1),
    surfaceContainerLow: dark ? const Color(0xFF1E1A16) : const Color(0xFFFFFFFF),
    surfaceContainer: dark ? const Color(0xFF231F1A) : const Color(0xFFF5EEE4),
  );
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(backgroundColor: scheme.surface, scrolledUnderElevation: 0, centerTitle: false),
    navigationBarTheme: NavigationBarThemeData(backgroundColor: scheme.surfaceContainer, height: 68),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22), side: BorderSide(color: scheme.outlineVariant.withValues(alpha: .5))),
      clipBehavior: Clip.antiAlias,
    ),
    inputDecorationTheme: InputDecorationTheme(border: OutlineInputBorder(borderRadius: BorderRadius.circular(14))),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

/// The color to paint for a look, or null when the light is off.
Color? lookColor(Look l) {
  if (!l.on) return null;
  if (l.effect != null && !l.tint) return effectById(l.effect!).palette.first;
  if (l.mired != null) return miredToColor(l.mired!);
  if (l.xy != null) return xyToColor(l.xy!);
  return const Color(0xFFFFD9A0);
}

String percent(num brightness) => '${(brightness / 254 * 100).round().clamp(1, 100)}%';

String lookSummary(Look l, {bool dimmable = true}) {
  if (!l.on) return 'Off';
  final what = l.effect != null ? effectById(l.effect!).name : (l.mired != null ? '${miredToKelvin(l.mired!)} K white' : (l.xy != null ? 'Color' : 'On'));
  return dimmable ? '$what · ${percent(l.brightness)}' : what;
}

/// Minutes as people say them.
String duration(num minutes) => minutes < 120 ? '${minutes.round()} min' : (minutes < 2880 ? '${(minutes / 60).round()} hours' : '${(minutes / 1440).round()} days');

void toast(BuildContext context, String message) {
  final m = ScaffoldMessenger.maybeOf(context);
  m?..hideCurrentSnackBar()..showSnackBar(SnackBar(content: Text(message)));
}

/// Runs an action and shows its failure, if any. Returns whether it worked.
Future<bool> attempt(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
    return true;
  } catch (e) {
    if (context.mounted) toast(context, '$e');
    return false;
  }
}

Future<bool> confirm(BuildContext context, {required String title, required String body, required String action}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(action)),
        ],
      ),
    ) ??
    false;

Future<String?> askName(BuildContext context, {required String title, String initial = '', String action = 'Save'}) => showDialog<String>(
      context: context,
      builder: (c) => _NameDialog(title: title, initial: initial, action: action),
    );

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.title, required this.initial, required this.action});
  final String title, initial, action;
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _text = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() {
    final t = _text.text.trim();
    if (t.isNotEmpty) Navigator.pop(context, t);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: TextField(
          controller: _text,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Name'),
          onSubmitted: (_) => _done(),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _done, child: Text(widget.action)),
        ],
      );
}
