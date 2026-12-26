import 'package:material_ui/material_ui.dart';

import '../services/background.dart';
import '../services/notices.dart';
import '../services/store.dart';
import '../theme.dart';
import '../version.dart';
import '../widgets/lock_gate.dart';
import '../widgets/scope.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> with WidgetsBindingObserver {
  bool? _lock;
  bool _canAsk = true;
  NotifyAbout? _about;
  bool _stops = false;
  bool _permitted = true;

  @override
  void initState() {
    super.initState();
    Store.lock().then((v) => mounted ? setState(() => _lock = v) : null, onError: (Object _) {});
    if (Background.possible) {
      // What can't be read is as good as off.
      Store.notifyAbout().catchError((Object _) => NotifyAbout.nothing).then((v) => mounted ? setState(() => _about = v) : null);
      Store.notifyStops().then((v) => mounted ? setState(() => _stops = v) : null, onError: (Object _) {});
      WidgetsBinding.instance.addObserver(this);
      _look();
    }
    LockGate.phoneCanAsk().then((v) => mounted ? setState(() => _canAsk = v) : null);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _look(); // maybe from the phone's settings
  }

  void _look() => Notices.phone.permitted().then((v) => mounted ? setState(() => _permitted = v) : null, onError: (Object _) {});

  Future<void> _save(Future<void> Function() step) async {
    try {
      await step();
    } catch (e) {
      if (mounted) snack(context, 'Could not save the setting: $e');
    }
  }

  Future<void> _notify({NotifyAbout? about, bool? stops}) async {
    final decisions = DecisionsScope.read(context);
    final more = about != null && about != NotifyAbout.nothing || stops == true;
    if (more && !await Notices.phone.allowed()) {
      if (mounted) snack(context, 'First allow notifications for Pocket Decisions, in the phone\'s settings.');
      return;
    }
    // In this order, a check that isn't wanted finds nothing to do.
    if (about != null) await Store.setNotifyAbout(about);
    if (stops != null) await Store.setNotifyStops(stops);
    final any = await Store.notifies();
    await Background.schedule(any);
    if (!any) {
      await Herald.hush();
    } else if (decisions.loaded) {
      await Herald.tell(decisions, seen: true); // only what comes from now on
    }
    if (!mounted) return;
    setState(() {
      _about = about ?? _about;
      _stops = stops ?? _stops;
    });
    _look();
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
          if (_about != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Notify me of new questions', style: text.titleMedium),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<NotifyAbout>(
                      showSelectedIcon: false,
                      segments: [for (final n in NotifyAbout.values) ButtonSegment(value: n, label: Text(n.label))],
                      selected: {_about!},
                      onSelectionChanged: (s) => _save(() => _notify(about: s.first)),
                    ),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Also when Claude stops'),
                    subtitle: const Text('Once each time that nothing goes on in a project without you.'),
                    value: _stops,
                    onChanged: (v) => _save(() => _notify(stops: v)),
                  ),
                  if (!_permitted && (_about != NotifyAbout.nothing || _stops))
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'The phone doesn\'t let this app show notifications.',
                            style: text.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.error),
                          ),
                        ),
                        TextButton(onPressed: () => _save(() => _notify(about: _about, stops: _stops)), child: const Text('Allow')),
                      ],
                    ),
                  const SizedBox(height: 8),
                  Text(
                    'While the app is closed, it looks about every 15 minutes, less often while the phone sleeps. '
                    'It also sends what couldn\'t be sent before. The notification names the projects, not what is asked or said there.',
                    style: text.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          SwitchListTile(
            title: const Text('App lock'),
            subtitle: Text(_canAsk
                ? 'Ask for my fingerprint, face or PIN on opening, and after a minute away. Your answers go to Claude in your name.'
                : 'This phone has no screen lock, so the app has nothing to ask for and opens for anyone. Set one in the phone\'s settings.'),
            value: _lock ?? true,
            onChanged: _lock == null
                ? null
                : (v) => _save(() async {
                      if (!v && !(await LockGate.ask()).open) return;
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
              applicationLegalese: 'Free and open source (BSD 3-Clause). No ads, accounts or tracking.\ngithub.com/saullocastro/pocket-decisions',
              children: const [
                // The dialog indents its own text by this much, but not these.
                Padding(
                  padding: EdgeInsets.fromLTRB(24, 12, 24, 0),
                  child: Text('Implementation by Claude (Anthropic). Conceptualisation and requirements definition by Saullo G. P. Castro.'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
