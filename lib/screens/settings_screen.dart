import 'package:material_ui/material_ui.dart';

import '../services/store.dart';
import '../theme.dart';
import '../version.dart';
import '../widgets/scope.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool? _lock;

  @override
  void initState() {
    super.initState();
    Store.lock().then((v) => mounted ? setState(() => _lock = v) : null, onError: (Object _) {});
  }

  Future<void> _save(Future<void> Function() step) async {
    try {
      await step();
    } catch (e) {
      if (mounted) snack(context, 'Could not save the setting: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Appearance', style: text.titleMedium),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: ValueListenableBuilder(
                    valueListenable: appearance,
                    builder: (_, mode, _) => SegmentedButton<ThemeMode>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: ThemeMode.system, label: Text('As phone')),
                        ButtonSegment(value: ThemeMode.light, label: Text('Light')),
                        ButtonSegment(value: ThemeMode.dark, label: Text('Dark')),
                      ],
                      selected: {mode},
                      onSelectionChanged: (s) {
                        appearance.value = s.first;
                        _save(() => Store.setAppearance(s.first.name));
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
          SwitchListTile(
            title: const Text('App lock'),
            subtitle: const Text('Ask for my fingerprint, face or PIN on opening, and after a minute away. Your answers go to Claude in your name.'),
            value: _lock ?? true,
            onChanged: _lock == null
                ? null
                : (v) => _save(() async {
                      await Store.setLock(v);
                      if (mounted) setState(() => _lock = v);
                    }),
          ),
          ListTile(
            title: const Text('About'),
            subtitle: const Text('Pocket Decisions $appVersion'),
            onTap: () => showAboutDialog(
              context: context,
              applicationName: 'Pocket Decisions',
              applicationVersion: appVersion,
              applicationLegalese: 'Free and open source (MIT). No ads, accounts or tracking.\ngithub.com/saullocastro/pocket-decisions',
            ),
          ),
        ],
      ),
    );
  }
}
