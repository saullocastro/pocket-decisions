import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/overview.dart';
import '../models/pending.dart';
import '../services/decisions.dart';
import '../services/link.dart';
import '../widgets/empty_state.dart';
import '../widgets/parts.dart';
import '../widgets/prose.dart';
import '../widgets/scope.dart';
import 'message_screen.dart';
import 'prompts_screen.dart';
import 'question_screen.dart';

/// What the session of a project is doing, in words.
String stateOf(Project p) {
  final s = p.session;
  if (p.silent) return 'Claude runs here, not heard from yet';
  if (s == null || !s.running) return 'no session running';
  // An older helper doesn't know of jobs in the background.
  return s.turn == null && s.doing == Doing.idle ? 'Claude is idle, or waits for a background job' : s.doing.label;
}

/// For how long it has been so, if that matters to the author.
String? sinceOf(Project p) => p.silent || !p.stopped || p.session?.since == null ? null : ago(p.session!.since!);

/// The machine of a project and what its session is doing: as it was, if the
/// machine was not reached lately.
String placeOf(Decisions decisions, Entry e) {
  final s = decisions.state(e.machine.id);
  final before = !s.old
      ? ''
      : s.at == null
      ? 'as last known: '
      : 'as it was ${ago(s.at!)}: ';
  return [e.machine.title, '$before${stateOf(e.project)}', ?sinceOf(e.project)].join(' · ');
}

/// Where the project's Claude session runs.
Future<void> showPlace(BuildContext context, Entry e) {
  final p = e.project, s = p.session;
  Widget row(IconData icon, String label, String? value) => value == null
      ? const SizedBox.shrink()
      : ListTile(
          leading: Icon(icon),
          title: Text(value),
          subtitle: Text(label),
          trailing: IconButton(
            tooltip: 'Copy',
            icon: const Icon(Icons.copy, size: 20),
            onPressed: () => Clipboard.setData(ClipboardData(text: value)),
          ),
        );
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          ListTile(title: Text(DecisionsScope.read(context).nameOf(e), style: Theme.of(context).textTheme.titleLarge), subtitle: Text(placeOf(DecisionsScope.read(context), e))),
          row(Icons.dns_outlined, 'Machine', e.machine.address),
          if (s?.host != null && s!.host != e.machine.hostname) row(Icons.computer, 'Its own name', s.host),
          row(Icons.folder_outlined, 'Folder', s?.dir ?? p.folder),
          row(Icons.view_quilt_outlined, 'zellij session', s?.zellij),
          row(Icons.tab, 'zellij tab', s?.tab),
          row(Icons.description_outlined, 'Questions file', p.file),
          if (s == null && !p.silent)
            const ListTile(
              leading: Icon(Icons.info_outline),
              title: Text('No Claude session was seen in this folder since the helper was installed.'),
            ),
          if (s?.since != null)
            ListTile(leading: const Icon(Icons.schedule), title: Text('${s!.running && s.doing != Doing.idle ? 'Since' : 'Last active'} ${ago(s.since!)}')),
        ],
      ),
    ),
  );
}

/// One project: every question, and how its answers get on.
class ProjectScreen extends StatelessWidget {
  const ProjectScreen({super.key, required this.machine, required this.project});

  ProjectScreen.of(Entry e, {super.key})
      : machine = e.machine.id,
        project = e.project.key;

  final String machine, project;

  @override
  Widget build(BuildContext context) {
    final decisions = DecisionsScope.of(context);
    final e = decisions.find(machine, project);
    if (e == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const EmptyState(icon: Icons.folder_off_outlined, title: 'This project is no longer in the list'),
      );
    }
    final p = e.project;
    final waiting = decisions.waiting(e);
    final answered = p.questions.where((q) => !decisions.needsAuthor(e, q)).toList();
    final asked = decisions.pendingOf(e).where((a) => a.kind != null && !a.isMessage).toList();
    final theme = Theme.of(context);
    Widget heading(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
          child: Text(text, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
        );
    return Scaffold(
      appBar: AppBar(
        title: Text(decisions.nameOf(e)),
        actions: [
          IconButton(
            tooltip: 'Where it runs',
            icon: const Icon(Icons.info_outline),
            onPressed: () => showPlace(context, e),
          ),
          PopupMenuButton<VoidCallback>(
            onSelected: (f) => f(),
            itemBuilder: (_) => [
              PopupMenuItem(value: () => _prompts(context, e, null), child: const Text('Send a prompt')),
              PopupMenuItem(value: () => renameProject(context, machine, p.folder, p.name), child: const Text('Rename')),
              PopupMenuItem(value: () => _remove(context, e), child: const Text('Remove from the list')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        icon: const Icon(Icons.edit_outlined),
        label: const Text('Write to Claude'),
        onPressed: () => _write(context, e),
      ),
      body: RefreshIndicator(
        onRefresh: () => decisions.syncAfresh(const Duration(seconds: 5), true, e.machine.id),
        child: ListView(
          padding: const EdgeInsets.only(bottom: 96), // the button
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (p.topic != null) Text(p.topic!, style: theme.textTheme.titleMedium),
                  if (p.now != null) Text(p.now!),
                  const SizedBox(height: 4),
                  Text(
                    [placeOf(decisions, e), if (p.changed != null) 'file changed ${ago(p.changed!)}'].join(' · '),
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            MachineNotice(e.machine),
            if (p.silent)
              const Notice(
                text: 'Claude runs here, but was already open when the helper was installed. Type any message in it, such as '
                    '"hello", and it shows up. If it doesn\'t, close it when it is idle, and continue it with "claude -c".',
                icon: Icons.hearing_disabled_outlined,
              )
            else if (p.trouble != null)
              Notice(text: 'On ${e.machine.title}: ${p.trouble}', icon: Icons.hourglass_empty),
            if (p.session == null && !p.silent) _elsewhere(context, e),
            if (decisions.yourTurn(e) || decisions.isAside(e)) _stopped(context, e),
            _status(context, e, asked),
            MessagesUnderWay(e),
            if (p.session?.last case final said?) LastMessage(text: said, at: p.session!.lastAt, open: waiting.isEmpty),
            for (final s in decisions.strays(e))
              Notice(
                text: decisions.closed(e, s.question!)
                    ? '${s.question} (${s.title}) was closed before your answer arrived. You answered: '
                        '${s.reply.label}${s.note.isEmpty ? '' : ', ${s.note}'}'
                    : 'Your answer to ${s.question} (${s.title}) is still on this phone: '
                        '${s.reason ?? 'the question is not in the file at the moment.'} You answered: '
                        '${s.reply.label}${s.note.isEmpty ? '' : ', ${s.note}'}',
                actions: [TextButton(onPressed: () => decisions.discard(s), child: const Text('Dismiss'))],
              ),
            if (waiting.isNotEmpty) heading('Waiting for you'),
            for (final q in waiting) _QuestionTile(e, q),
            if (waiting.isEmpty && p.status == FileStatus.ok)
              const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No questions wait for you here.'))),
            if (answered.isNotEmpty) heading('Answered'),
            for (final q in answered) _QuestionTile(e, q),
            if (p.recent.isNotEmpty) heading('Settled recently'),
            for (final c in p.recent)
              ExpansionTile(
                leading: const Icon(Icons.task_alt),
                title: Text(c.title.isEmpty ? c.question : c.title),
                subtitle: Text([
                  c.question,
                  switch (c.how) {
                    'applied' => 'carried out',
                    'withdrawn' => 'withdrawn',
                    'explained' => 'explained: the question was rewritten',
                    'asked-again' => 'asked again',
                    'too-late' => 'closed before your answer',
                    _ => c.how,
                  },
                ].join(' · ')),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('You: ${c.reply.label}${c.note.isEmpty ? '' : '. ${c.note}'}'),
                  if (c.what.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Prose('Claude: ${c.what}')),
                ],
              ),
          ],
        ),
      ),
    );
  }

  void _write(BuildContext context, Entry e) =>
      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MessageScreen(machine: e.machine.id, project: e.project.key)));

  /// Nothing goes on here until the author says so.
  Widget _stopped(BuildContext context, Entry e) {
    final decisions = DecisionsScope.read(context), p = e.project, s = p.session!;
    final aside = decisions.isAside(e);
    return Notice(
      icon: aside ? Icons.bookmark_remove_outlined : Icons.pause_circle_outline,
      text: aside
          ? 'You left this for now. It comes back once Claude has done more.'
          : s.doing == Doing.asking
          ? 'Claude shows something in its session that only you can answer there${s.dialog == null ? '' : ' (${s.dialog})'}. '
                'What you send from here waits until then.'
          : switch (p.work) {
              'finished' => 'Claude says the work is finished. Tell it what comes next, or leave it at that.',
              'paused' => 'Claude has paused the work. Tell it how to go on, or leave it for now.',
              _ => 'Claude has stopped. Tell it how to go on, or leave it for now.',
            },
      actions: [
        TextButton(
          onPressed: () async {
            try {
              await decisions.setAside(e, !aside);
            } catch (error) {
              if (context.mounted) snack(context, 'Could not save it: $error');
            }
          },
          child: Text(aside ? 'Bring it back' : 'Leave it for now'),
        ),
      ],
    );
  }

  /// The session may run in another folder than the one that was chosen.
  Widget _elsewhere(BuildContext context, Entry e) {
    final folders = DecisionsScope.of(context).state(e.machine.id).overview?.elsewhere ?? const [];
    if (folders.isEmpty) return const SizedBox.shrink();
    final few = folders.take(3).toList();
    return Notice(
      icon: Icons.folder_outlined,
      text: [
        'Claude doesn\'t run here, but it does in ${folders.length == 1 ? 'a folder' : 'folders'} that you didn\'t choose:',
        for (final f in few) '• $f',
        if (folders.length > 3) 'and ${folders.length - 3} more, see "Choose projects"',
      ].join('\n'),
      actions: [
        for (final f in few) TextButton(onPressed: () => _add(context, e, f), child: Text('Add ${f.split('/').last}')),
      ],
    );
  }

  Future<void> _add(BuildContext context, Entry e, String folder) async {
    final decisions = DecisionsScope.read(context);
    try {
      await decisions.choose(e.machine, folder, true);
      if (context.mounted) snack(context, 'Added to your projects');
      await decisions.sync(e.machine.id);
    } on LinkError catch (error) {
      if (context.mounted) snack(context, error.message);
    }
  }

  Widget _status(BuildContext context, Entry e, List<Pending> asked) {
    final p = e.project;
    final asks = p.asks.where((a) => a.kind != Pending.message).toList();
    if (asked.isNotEmpty || asks.isNotEmpty) {
      final told = asked.isEmpty && asks.every((a) => a.typed);
      final refused = asked.where((a) => a.reason != null).firstOrNull;
      return Notice(
        icon: Icons.outgoing_mail,
        text: refused != null
            ? 'Your prompt was not accepted yet: ${refused.reason}'
            : asked.any((a) => a.state == PendingState.waiting)
                ? 'Your prompt is saved on the phone, to be sent.'
                : told
                    ? 'Your prompt was typed into the session.'
                    : 'Your prompt is on ${e.machine.title}, and is typed as soon as Claude is idle.',
        actions: [
          for (final a in asked.where((a) => a.state == PendingState.waiting))
            TextButton(onPressed: () => DecisionsScope.read(context).discard(a), child: const Text('Don\'t send')),
          if (asked.isEmpty) TextButton(onPressed: () => takeBack(context, e, asks.map((a) => a.id)), child: const Text('Take it back')),
        ],
      );
    }
    if (p.status == FileStatus.ok) return const SizedBox.shrink();
    return Notice(
      icon: Icons.description_outlined,
      text: [
        '${p.status.label}.',
        for (final m in p.problems.take(5)) '• $m',
        if (p.problems.length > 5) 'and ${p.problems.length - 5} more',
      ].join('\n'),
      actions: [
        if (p.prompt != null)
          TextButton(
            onPressed: () => _prompts(context, e, p.prompt),
            child: Text(switch (p.status) {
              FileStatus.missing => 'Ask Claude to write it',
              FileStatus.older => 'Ask Claude to convert it',
              _ => 'Ask Claude to mend it',
            }),
          ),
      ],
    );
  }

  void _prompts(BuildContext context, Entry e, String? kind) => Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => PromptsScreen(entry: e, suggested: kind ?? e.project.prompt)),
      );

  Future<void> _remove(BuildContext context, Entry e) async {
    final decisions = DecisionsScope.read(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove ${decisions.nameOf(e)}?'),
        content: const Text('The helper leaves this folder alone from then on. No file is changed, and you can add it again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await decisions.choose(e.machine, e.project.folder, false);
      if (context.mounted) Navigator.pop(context);
      await decisions.sync(e.machine.id);
    } on LinkError catch (error) {
      if (context.mounted) snack(context, error.message);
    }
  }
}

class _QuestionTile extends StatelessWidget {
  const _QuestionTile(this.entry, this.question);

  final Entry entry;
  final Question question;

  @override
  Widget build(BuildContext context) {
    final decisions = DecisionsScope.of(context);
    final q = question, standing = decisions.standing(entry, q);
    final p = decisions.pending(entry, q.id);
    final done = !decisions.needsAuthor(entry, q);
    return ListTile(
      title: Text(q.title),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(q.id),
            if (!done) Tag.needed(context, q.needed),
            if (standing == Standing.changed) const Tag('Reworded since your answer', icon: Icons.edit_note),
            if (q.stuck != null) const Tag('Has a mistake', icon: Icons.build_outlined),
            if (done) Text('${(p?.reply ?? q.answer!.reply).label} · ${progress(decisions, entry, q)}'),
          ],
        ),
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => QuestionScreen(machine: entry.machine.id, project: entry.project.key, question: q.id)),
      ),
    );
  }
}
