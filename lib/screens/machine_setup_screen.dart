import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/machine.dart';
import '../services/keys.dart';
import '../services/link.dart';
import '../services/store.dart';
import '../widgets/parts.dart';
import '../widgets/scope.dart';
import 'browse_screen.dart';

const _raw = 'https://raw.githubusercontent.com/saullocastro/pocket-decisions/main/helper/pocket_decisions.py';

/// Fetches the helper and shows the change it would make.
const showCommand = 'curl -fsSL -o ~/pocket_decisions.py $_raw && python3 ~/pocket_decisions.py install --allow';
const installCommand = 'python3 ~/pocket_decisions.py install --allow --yes';

/// What to run on a machine, once, to let the app in.
class MachineSetupScreen extends StatefulWidget {
  const MachineSetupScreen({super.key, required this.machine});

  final Machine machine;

  @override
  State<MachineSetupScreen> createState() => _MachineSetupScreenState();
}

class _MachineSetupScreenState extends State<MachineSetupScreen> {
  String? _line;

  bool _said = false;

  // Again whenever something changed: a key that couldn't be read may be
  // readable now, or have been erased here for a new one.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    DecisionsScope.of(context);
    _load();
  }

  Future<void> _load() async {
    try {
      final line = setupLine(publicLineFromPem(await Store.key()));
      if (mounted && line != _line) setState(() => _line = line);
    } catch (e) {
      if (!mounted || _said) return;
      _said = true;
      snack(context, 'Could not make a key: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final decisions = DecisionsScope.of(context);
    final m = widget.machine, s = decisions.state(m.id), e = s.error;
    final works = e == null && s.at != null;
    final text = Theme.of(context).textTheme;
    Widget step(String title, String about, List<String?> commands) => Padding(
          padding: const EdgeInsets.only(bottom: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: text.titleMedium),
              const SizedBox(height: 4),
              Text(about),
              for (final c in commands)
                Card(
                  elevation: 0,
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 0, 4),
                    child: Row(
                      children: [
                        Expanded(child: Text(c ?? '…', style: const TextStyle(fontFamily: 'monospace', fontSize: 12))),
                        IconButton(
                          tooltip: 'Copy',
                          icon: const Icon(Icons.copy),
                          onPressed: c == null
                              ? null
                              : () async {
                                  await Clipboard.setData(ClipboardData(text: c));
                                  if (context.mounted) snack(context, 'Copied. Paste it in a terminal on ${m.title}.');
                                },
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
    return Scaffold(
      appBar: AppBar(title: Text('Set up ${m.title}')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          HelperNotice(m, setup: false),
          Text('Run these once in a terminal on ${m.title}, in Pocket SSH for example.', style: text.bodyLarge),
          const SizedBox(height: 20),
          step(
            '1. Install the helper',
            'The first command only shows what would change in Claude Code\'s settings. The second makes the change. '
                'With "--allow", Claude may read your answers without asking you each time; leave it out to be asked. '
                'Later versions of the helper can be fetched from the app.',
            [showCommand, installCommand],
          ),
          step(
            '2. Let this phone in',
            'Adds this phone\'s key, for the helper only: it can\'t open a shell there.',
            [_line],
          ),
          Text('3. Check', style: text.titleMedium),
          const SizedBox(height: 8),
          if (e != null && !s.busy) MachineNotice(m, setup: false, old: false),
          if (works && !s.busy) Notice(text: 'It works. This phone reaches the helper on ${m.title}.', icon: Icons.check),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: s.busy ? null : () => decisions.sync(m.id),
                child: Text(s.busy ? 'Checking…' : 'Check the connection'),
              ),
              if (works)
                FilledButton(
                  onPressed: () => Navigator.pushReplacement(
                    context,
                    MaterialPageRoute<void>(builder: (_) => BrowseScreen(machine: m)),
                  ),
                  child: const Text('Choose projects'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
