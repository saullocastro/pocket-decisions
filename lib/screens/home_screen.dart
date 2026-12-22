import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/machine.dart';
import '../models/overview.dart';
import '../models/pending.dart';
import '../services/decisions.dart';
import '../services/store.dart';
import '../version.dart';
import '../widgets/empty_state.dart';
import '../widgets/parts.dart';
import '../widgets/scope.dart';
import 'browse_screen.dart';
import 'machine_edit_screen.dart';
import 'machines_screen.dart';
import 'project_screen.dart';

/// All projects on all machines, those that wait for an answer first.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  static const _every = Duration(minutes: 1);
  Timer? _timer;
  Object? _failed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final decisions = DecisionsScope.read(context);
    try {
      await decisions.load();
      if (mounted) setState(() => _failed = null);
      _start();
    } catch (e) {
      if (mounted) setState(() => _failed = e);
    }
  }

  void _start() {
    if (!mounted) return;
    final decisions = DecisionsScope.read(context);
    _timer?.cancel();
    _timer = Timer.periodic(_every, (_) => decisions.syncAll());
    unawaited(decisions.syncAll());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final decisions = DecisionsScope.read(context);
    if (!decisions.loaded) return;
    if (state == AppLifecycleState.resumed) {
      _start();
    } else if (state == AppLifecycleState.paused) {
      _timer?.cancel();
      unawaited(decisions.saveDrafts());
    }
  }

  void _open(Widget screen) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen));

  Future<void> _addProject(Decisions decisions) async {
    final machine = decisions.machines.length == 1
        ? decisions.machines.first
        : await showModalBottomSheet<Machine>(
            context: context,
            showDragHandle: true,
            builder: (ctx) => SafeArea(
              child: ListView(
                shrinkWrap: true,
                children: [
                  const ListTile(title: Text('On which machine?')),
                  for (final m in decisions.machines)
                    ListTile(
                      leading: const Icon(Icons.dns_outlined),
                      title: Text(m.title),
                      subtitle: Text(m.address),
                      onTap: () => Navigator.pop(ctx, m),
                    ),
                ],
              ),
            ),
          );
    if (machine != null && mounted) _open(BrowseScreen(machine: machine));
  }

  @override
  Widget build(BuildContext context) {
    final decisions = DecisionsScope.of(context);
    final projects = decisions.projects;
    final waiting = [for (final e in projects) ...decisions.waiting(e)];
    final blocking = waiting.where((q) => q.needed == Needed.blocking).length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pocket Decisions'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(2),
          child: decisions.machines.any((m) => decisions.state(m.id).busy)
              ? const LinearProgressIndicator(minHeight: 2)
              : const SizedBox(height: 2),
        ),
        actions: [
          IconButton(
            tooltip: 'Machines',
            icon: const Icon(Icons.dns_outlined),
            onPressed: () => _open(const MachinesScreen()),
          ),
          PopupMenuButton<VoidCallback>(
            onSelected: (f) => f(),
            itemBuilder: (_) => [
              PopupMenuItem(value: _lockSetting, child: const Text('App lock')),
              PopupMenuItem(
                value: () => showAboutDialog(
                  context: context,
                  applicationName: 'Pocket Decisions',
                  applicationVersion: appVersion,
                  applicationLegalese: 'Free and open source (MIT). No ads, accounts or tracking.\n'
                      'github.com/saullocastro/pocket-decisions',
                ),
                child: const Text('About'),
              ),
            ],
          ),
        ],
      ),
      floatingActionButton: decisions.machines.isEmpty || projects.isEmpty
          ? null
          : FloatingActionButton(
              tooltip: 'Add a project',
              onPressed: () => _addProject(decisions),
              child: const Icon(Icons.create_new_folder_outlined),
            ),
      body: _failed != null
          ? EmptyState(
              icon: Icons.error_outline,
              title: 'Could not read what is saved on this phone',
              message: '$_failed',
              actions: [FilledButton(onPressed: _load, child: const Text('Try again'))],
            )
          : !decisions.loaded
              ? const Center(child: CircularProgressIndicator())
              : decisions.machines.isEmpty
                  ? EmptyState(
                      icon: Icons.inbox_outlined,
                      title: 'Your Claude sessions\' questions, in one place',
                      message: 'Add a computer where Claude Code runs. You reach it over SSH, as you do with a terminal.',
                      actions: [
                        FilledButton.icon(
                          icon: const Icon(Icons.add),
                          label: const Text('Add a machine'),
                          onPressed: () => _open(const MachineEditScreen()),
                        ),
                      ],
                    )
                  : RefreshIndicator(
                      onRefresh: decisions.syncAll,
                      child: ListView(
                        padding: const EdgeInsets.only(bottom: 96),
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [
                          if (projects.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                              child: Text(
                                waiting.isEmpty
                                    ? 'Nothing waits for you.'
                                    : '${count(waiting.length, 'question waits', 'questions wait')} for you'
                                        '${blocking == 0 ? '.' : ', $blocking blocking.'}',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                          for (final m in decisions.machines) MachineNotice(m),
                          for (final p in decisions.lost) _Lost(p),
                          for (final e in projects) _ProjectCard(e, onTap: () => _open(ProjectScreen.of(e))),
                          for (final m in decisions.machines)
                            if (decisions.state(m.id).overview?.projects.isEmpty ?? false)
                              Notice(
                                icon: Icons.folder_open,
                                text: 'No projects chosen on ${m.title} yet.',
                                actions: [
                                  TextButton(
                                    onPressed: () => _open(BrowseScreen(machine: m)),
                                    child: const Text('Choose folders'),
                                  ),
                                ],
                              ),
                        ],
                      ),
                    ),
    );
  }

  Future<void> _lockSetting() async {
    var on = await Store.lock();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('App lock'),
          content: SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Ask for my fingerprint, face or PIN'),
            subtitle: const Text('On opening, and after a minute away. Your answers go to Claude in your name.'),
            value: on,
            onChanged: (v) async {
              await Store.setLock(v);
              if (ctx.mounted) setState(() => on = v);
            },
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done'))],
        ),
      ),
    );
  }
}

/// An answer whose project is no longer there.
class _Lost extends StatelessWidget {
  const _Lost(this.pending);

  final Pending pending;

  @override
  Widget build(BuildContext context) => Notice(
        text: pending.kind != null
            ? 'A prompt was not sent: its project is no longer in the list.'
            : 'Your answer to ${pending.question} (${pending.title}) was not sent: its project is no longer in the '
                'list. You answered: ${pending.reply.label}${pending.note.isEmpty ? '' : ', ${pending.note}'}',
        actions: [
          TextButton(onPressed: () => DecisionsScope.read(context).discard(pending), child: const Text('Dismiss')),
        ],
      );
}

class _ProjectCard extends StatelessWidget {
  const _ProjectCard(this.entry, {required this.onTap});

  final Entry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final decisions = DecisionsScope.of(context);
    final theme = Theme.of(context);
    final p = entry.project;
    final waiting = decisions.waiting(entry);
    final quiet = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 4, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      p.topic == null ? p.name : '${p.name}: ${p.topic}',
                      style: theme.textTheme.titleMedium,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Where it runs',
                    icon: const Icon(Icons.info_outline),
                    onPressed: () => showPlace(context, entry),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (p.now != null) ...[
                      Text(p.now!, maxLines: 2, overflow: TextOverflow.ellipsis),
                      const SizedBox(height: 8),
                    ],
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final n in Needed.values)
                          if (waiting.where((q) => q.needed == n).length case final c when c > 0)
                            Tag.needed(context, n, text: '$c ${n.label.toLowerCase()}'),
                        if (waiting.isEmpty && p.status == FileStatus.ok) const Tag('Nothing waits', icon: Icons.check),
                        if (p.status != FileStatus.ok)
                          Tag(p.status.label, icon: Icons.description_outlined),
                        if (p.trouble != null) const Tag('Something waits there', icon: Icons.hourglass_empty),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text('${entry.machine.title} · ${stateOf(p)}', style: quiet),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
