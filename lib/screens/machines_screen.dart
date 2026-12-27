import 'package:material_ui/material_ui.dart';

import '../models/machine.dart';
import '../widgets/empty_state.dart';
import '../widgets/parts.dart';
import '../widgets/scope.dart';
import 'browse_screen.dart';
import 'machine_edit_screen.dart';
import 'machine_setup_screen.dart';

class MachinesScreen extends StatelessWidget {
  const MachinesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final decisions = DecisionsScope.of(context);
    void open(Widget screen) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen));
    return Scaffold(
      appBar: AppBar(title: const Text('Machines')),
      floatingActionButton: FloatingActionButton(
        tooltip: 'Add a machine',
        onPressed: () => open(const MachineEditScreen()),
        child: const Icon(Icons.add),
      ),
      body: decisions.machines.isEmpty
          ? const EmptyState(icon: Icons.dns_outlined, title: 'No machines yet')
          : ListView(
              padding: const EdgeInsets.only(bottom: 96),
              children: [
                for (final m in decisions.machines) ...[
                  ListTile(
                    leading: const Icon(Icons.dns_outlined),
                    title: Text(m.title),
                    subtitle: Text([
                      m.address,
                      if (decisions.state(m.id) case final s when s.at != null && s.from == m.address) '${s.error == null ? 'checked' : 'last reached'} ${ago(s.at!)}',
                    ].join('\n')),
                    trailing: PopupMenuButton<VoidCallback>(
                      onSelected: (f) => f(),
                      itemBuilder: (_) => [
                        PopupMenuItem(value: () => open(BrowseScreen(machine: m)), child: const Text('Choose projects')),
                        PopupMenuItem(value: () => open(MachineSetupScreen(machine: m)), child: const Text('Set up')),
                        PopupMenuItem(value: () => open(MachineEditScreen(machine: m)), child: const Text('Edit')),
                        PopupMenuItem(value: () => _remove(context, m), child: const Text('Remove')),
                      ],
                    ),
                    onTap: () => open(BrowseScreen(machine: m)),
                  ),
                  MachineNotice(m, old: false),
                  HelperNotice(m),
                ],
              ],
            ),
    );
  }

  Future<void> _remove(BuildContext context, Machine m) async {
    final decisions = DecisionsScope.read(context);
    final unsent = decisions.outbox.where((p) => p.machine == m.id).length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove ${m.title}?'),
        content: Text('It is removed from this phone only.'
            '${unsent == 0 ? '' : ' ${count(unsent, 'answer or prompt', 'answers or prompts')} not yet sent will be lost.'}'
            '\n\nTo shut this phone out, also delete the line that ends in "pocket-decisions" from ~/.ssh/authorized_keys there.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok == true) await decisions.removeMachine(m);
  }
}
