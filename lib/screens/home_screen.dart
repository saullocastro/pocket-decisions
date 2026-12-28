import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/machine.dart';
import '../models/overview.dart';
import '../models/pending.dart';
import '../services/background.dart';
import '../services/decisions.dart';
import '../services/link.dart';
import '../services/notices.dart';
import '../services/store.dart';
import '../widgets/empty_state.dart';
import '../widgets/lock_gate.dart';
import '../widgets/parts.dart';
import '../widgets/prose.dart';
import '../widgets/scope.dart';
import 'browse_screen.dart';
import 'machine_edit_screen.dart';
import 'machines_screen.dart';
import 'project_screen.dart';
import 'settings_screen.dart';

/// All projects on all machines, those that wait for an answer first.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  static const _every = Duration(minutes: 1);
  bool _away = false;
  Timer? _timer;
  Object? _failed;
  late final Decisions _decisions = DecisionsScope.read(context);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _decisions.addListener(_seen);
    LockGate.state.addListener(_seen);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _decisions.removeListener(_seen);
    LockGate.state.removeListener(_seen);
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final decisions = DecisionsScope.read(context);
    try {
      if (Background.possible) await Turns.appStarts(_check);
      await decisions.load();
      if (mounted) setState(() => _failed = null);
      _start();
      unawaited(_schedule());
    } catch (e) {
      if (mounted) setState(() => _failed = e);
    }
  }

  /// Again at each start: after an update, Android has to be told anew.
  Future<void> _schedule() async {
    try {
      if (Background.possible && await Store.notifies()) await Background.schedule(true);
    } catch (e) {
      debugPrint('Could not schedule the checks: $e');
    }
  }

  /// Whether the author has the questions before them.
  bool get _inSight =>
      !LockGate.shut && (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) == AppLifecycleState.resumed;

  /// What Android asks for now and then, while the app is out of sight.
  Future<void> _check() async {
    if (!mounted || !_decisions.loaded) return;
    await _decisions.look();
    if (mounted) await Herald.tell(_decisions, seen: _inSight);
  }

  void _seen() {
    if (!Background.possible || !_decisions.loaded || !_inSight) return;
    unawaited(Herald.tell(_decisions, seen: true).catchError((Object e) => debugPrint('Could not keep what was seen: $e')));
  }

  void _start({Duration? age}) {
    if (!mounted) return;
    final decisions = DecisionsScope.read(context);
    _timer?.cancel();
    _timer = Timer.periodic(_every, (_) => decisions.look());
    decisions.keepConnections(true);
    unawaited(age == null ? decisions.look() : decisions.syncAfresh(age, false));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final decisions = DecisionsScope.read(context);
    if (!decisions.loaded) return;
    if (state == AppLifecycleState.resumed) {
      // After a glance at the notifications, what goes well may go on.
      _start(age: _away ? Duration.zero : const Duration(seconds: 5));
      _away = false;
    } else if (state == AppLifecycleState.paused) {
      _away = true;
      _timer?.cancel();
      decisions.keepConnections(false);
      unawaited(decisions.saveDrafts());
    }
  }

  Future<void> _erase() async {
    if (await eraseUnreadable(context) && mounted) await _load();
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

  /// What it takes for [left] to be sent.
  String _untilSent(List<Pending> left) {
    final one = left.length == 1;
    final errors = [for (final p in left) DecisionsScope.read(context).state(p.machine).error];
    if (errors.contains(null)) return 'Keep the app open until ${one ? 'it is' : 'they are'} sent.';
    final alone = left.where((p) => DecisionsScope.read(context).leftAloneUntil(p.machine) != null).length;
    if (alone == left.length) return '${one ? 'It is' : 'They are'} sent once the key is let in: then tap "Try again".';
    return alone > 0 || errors.any((e) => e is KeyRefused || e is NoHelper || e is UnknownHost || e is KeyUnreadable)
        ? '${one ? 'It is' : 'They are'} sent once what is said above is settled.'
        : '${one ? 'It is' : 'They are'} sent when the app is open and reaches the machine.';
  }

  @override
  Widget build(BuildContext context) {
    final decisions = DecisionsScope.of(context);
    final projects = decisions.projects;
    final waiting = [for (final e in projects) ...decisions.waiting(e)];
    final blocking = waiting.where((q) => q.needed == Needed.blocking).length;
    final stopped = projects.where(decisions.yourTurn).length;
    final unsure = decisions.machines.any((m) => decisions.state(m.id).old);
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
          if (decisions.loaded)
            IconButton(tooltip: 'Machines', icon: const Icon(Icons.dns_outlined), onPressed: () => _open(const MachinesScreen())),
          IconButton(tooltip: 'Settings', icon: const Icon(Icons.settings_outlined), onPressed: () => _open(const SettingsScreen())),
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
              actions: [
                FilledButton(onPressed: _load, child: const Text('Try again')),
                TextButton(onPressed: _erase, child: const Text('Erase what can\'t be read')),
              ],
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
              onRefresh: () => decisions.syncAfresh(const Duration(seconds: 5)),
              child: ListView(
                padding: const EdgeInsets.only(bottom: 96),
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  if (projects.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: Text(
                        waiting.isEmpty && stopped > 0
                            ? 'Claude has stopped in ${count(stopped, 'project')}${unsure ? ', as far as is known' : ''}.'
                            : waiting.isEmpty
                            ? projects.any((e) => e.project.status == FileStatus.problems)
                                  ? 'Nothing waits for you in the files that can be read.'
                                  : unsure
                                  ? 'Nothing waits for you, as far as is known.'
                                  : 'Nothing waits for you.'
                            : '${count(waiting.length, 'question waits', 'questions wait')} for you'
                                  '${blocking == 0 ? '.' : ', $blocking blocking.'}'
                                  '${stopped == 0 ? '' : ' Claude has stopped in ${count(stopped, 'project')}${unsure ? ', as far as is known' : ''}.'}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  for (final m in decisions.machines) ...[MachineNotice(m), HelperNotice(m)],
                  if (decisions.unsent() case final left when left.isNotEmpty)
                    Notice(
                      icon: Icons.outbox_outlined,
                      text:
                          '${count(left.length, 'thing', 'things')} you sent ${left.length == 1 ? 'is' : 'are'} still only on this phone. '
                          '${left.map((p) => p.reason).nonNulls.firstOrNull ?? _untilSent(left)}',
                    ),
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
}

/// An answer whose project is no longer there.
class _Lost extends StatelessWidget {
  const _Lost(this.pending);

  final Pending pending;

  @override
  Widget build(BuildContext context) => Notice(
    text: pending.kind != null
        ? pending.isMessage
              ? 'Your message was not sent: its project is no longer in the list. You wrote: ${pending.note}'
              : 'A prompt was not sent: its project is no longer in the list.'
        : 'Your answer to ${pending.question} (${pending.title}) was not sent: its project is no longer in the '
              'list. You answered: ${pending.reply.label}${pending.note.isEmpty ? '' : ', ${pending.note}'}',
    actions: [TextButton(onPressed: () => DecisionsScope.read(context).discard(pending), child: const Text('Dismiss'))],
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
    final yours = decisions.yourTurn(entry), said = yours ? p.session!.last : null;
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
                      [decisions.nameOf(entry), ?p.topic].join(': '),
                      style: theme.textTheme.titleMedium,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(tooltip: 'Where it runs', icon: const Icon(Icons.info_outline), onPressed: () => showPlace(context, entry)),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (said ?? p.now case final text?) ...[
                      Text(
                        said == null ? text : Prose.plain(text),
                        maxLines: said == null ? 2 : 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 8),
                    ],
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (yours)
                          Tag(
                            stoppedAs(p),
                            icon: p.session!.doing == Doing.asking
                                ? Icons.touch_app_outlined
                                : p.work == 'finished'
                                ? Icons.done_all
                                : Icons.pause,
                            color: theme.colorScheme.primaryContainer,
                            onColor: theme.colorScheme.onPrimaryContainer,
                          ),
                        for (final n in Needed.values)
                          if (waiting.where((q) => q.needed == n).length case final c when c > 0)
                            Tag.needed(context, n, text: '$c ${n.label.toLowerCase()}'),
                        if (decisions.unsent(entry).isNotEmpty)
                          const Tag('Not sent yet', icon: Icons.outbox_outlined)
                        else if (waiting.isEmpty && !yours && p.status == FileStatus.ok)
                          const Tag('Nothing waits', icon: Icons.check),
                        if (p.status != FileStatus.ok) Tag(p.status.label, icon: Icons.description_outlined),
                        if (p.trouble != null) const Tag('Something waits there', icon: Icons.hourglass_empty),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(placeOf(decisions, entry), style: quiet),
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
