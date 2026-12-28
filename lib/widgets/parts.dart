import 'package:clock/clock.dart';
import 'package:material_ui/material_ui.dart';

import '../models/machine.dart';
import '../models/overview.dart';
import '../models/pending.dart';
import '../screens/machine_setup_screen.dart';
import '../services/decisions.dart';
import '../services/link.dart';
import '../services/store.dart';
import 'scope.dart';

String ago(DateTime at) {
  final d = DateTime.now().difference(at);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  return d.inDays == 1 ? 'yesterday' : '${d.inDays} days ago';
}

/// How long until [at], roughly.
String until(DateTime at) {
  final m = (at.difference(clock.now()).inSeconds / 60).ceil().clamp(1, 24 * 60);
  return m < 60 ? '$m min' : '${(m / 60).round()} h';
}

String count(int n, String one, [String? many]) => '$n ${n == 1 ? one : many ?? '${one}s'}';

/// A small coloured label.
class Tag extends StatelessWidget {
  const Tag(this.text, {super.key, this.color, this.onColor, this.icon});

  factory Tag.needed(BuildContext context, Needed needed, {String? text}) {
    final c = Theme.of(context).colorScheme;
    final (color, on) = switch (needed) {
      Needed.blocking => (c.errorContainer, c.onErrorContainer),
      Needed.soon => (c.tertiaryContainer, c.onTertiaryContainer),
      Needed.whenever => (c.surfaceContainerHighest, c.onSurfaceVariant),
    };
    return Tag(text ?? needed.label, color: color, onColor: on);
  }

  final String text;
  final Color? color, onColor;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final on = onColor ?? c.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: color ?? c.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) Padding(padding: const EdgeInsets.only(right: 4), child: Icon(icon, size: 14, color: on)),
          Flexible(child: Text(text, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: on))),
        ],
      ),
    );
  }
}

/// A line that asks for attention, with what can be done about it.
class Notice extends StatelessWidget {
  const Notice({super.key, required this.text, this.icon = Icons.info_outline, this.error = false, this.actions = const []});

  final String text;
  final IconData icon;
  final bool error;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final on = error ? c.onErrorContainer : c.onSecondaryContainer;
    return Card(
      elevation: 0,
      color: error ? c.errorContainer : c.secondaryContainer,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Padding(
        padding: EdgeInsets.fromLTRB(12, 12, 12, actions.isEmpty ? 12 : 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 20, color: on),
                const SizedBox(width: 10),
                Expanded(child: Text(text, style: TextStyle(color: on))),
              ],
            ),
            if (actions.isNotEmpty) Align(alignment: Alignment.centerRight, child: Wrap(spacing: 4, children: actions)),
          ],
        ),
      ),
    );
  }
}

/// What is wrong with a machine, and the way out.
class MachineNotice extends StatelessWidget {
  const MachineNotice(this.machine, {super.key, this.setup = true, this.old = true});

  final Machine machine;

  /// Whether to offer the setup screen.
  final bool setup;

  /// Whether what was fetched before is shown beside it.
  final bool old;

  @override
  Widget build(BuildContext context) {
    final decisions = DecisionsScope.of(context);
    final s = decisions.state(machine.id);
    final e = s.error;
    if (e == null) return const SizedBox.shrink();
    return Notice(
      text: [
        e.message,
        // Both are kept in the home folder, which may be on another machine.
        if (s.at != null && s.from == machine.address && (e is KeyRefused || e is NoHelper))
          'It worked ${ago(s.at!)}. If nothing was changed since, there or on this phone, its home folder may be away for '
              'the moment, or the account may be blocked.',
        if (decisions.leftAloneUntil(machine.id) case final at?)
          '${e is KeyRefused ? 'Servers may ban who tries that too often' : 'It refused this phone\'s key before, and may ban who tries that too often'}, '
              'so the app tries by itself again only in about ${until(at)}. '
              '"Try again" tries at once, but each refusal makes the app wait longer.',
        if (s.at != null && old) 'What is shown was fetched ${ago(s.at!)}.',
      ].join(' '),
      icon: Icons.cloud_off_outlined,
      error: true,
      actions: [
        if (e is UnknownHost)
          TextButton(onPressed: () => trustHost(context, e), child: const Text('Check the key'))
        else if (e is KeyUnreadable)
          TextButton(
            onPressed: () async {
              if (await eraseUnreadable(context)) await decisions.sync(machine.id);
            },
            child: const Text('Erase it'),
          )
        else if (setup && (e is KeyRefused || e is NoHelper))
          TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => MachineSetupScreen(machine: machine)),
            ),
            child: const Text('Set up'),
          ),
        TextButton(onPressed: s.busy ? null : () => decisions.sync(machine.id), child: const Text('Try again')),
      ],
    );
  }
}

/// Says when a machine's helper is older than the app's, and renews it.
class HelperNotice extends StatelessWidget {
  const HelperNotice(this.machine, {super.key, this.setup = true, this.always = false});

  final Machine machine;

  /// Whether to offer the setup screen.
  final bool setup;

  /// Also without a connection, where nothing else says what is missing.
  final bool always;

  Future<void> _renew(BuildContext notice, Decisions decisions) async {
    // This notice may have been scrolled away, or its page left, by then.
    final context = Navigator.of(notice, rootNavigator: true).context;
    try {
      final change = await decisions.renew(machine);
      if (change != null) {
        if (!context.mounted || !await _agrees(context, change)) return;
        final other = await decisions.renew(machine, seen: change);
        if (other != null) throw LinkError('Not renewed: the settings on ${machine.title} changed just now. Try again.');
      }
      if (context.mounted) snack(context, 'The helper on ${machine.title} is renewed. Your sessions can stay open.');
    } on LinkError catch (e) {
      if (context.mounted) snack(context, e.message);
    }
  }

  Future<bool> _agrees(BuildContext context, SettingsChange c) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true, // also its buttons, with very large letters
          title: const Text('Change Claude Code\'s settings?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('The new helper needs this in ${c.path} on ${machine.title}. The settings as they are now are kept beside the helper.'),
              const SizedBox(height: 12),
              SelectableText(c.change.trimRight(), style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Change and renew')),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) {
    final decisions = DecisionsScope.of(context), s = decisions.state(machine.id), o = s.overview;
    // One that wasn't asked yet, or can't be, may have been renewed already.
    if (o == null || !o.outdated || (!s.fresh || s.error != null) && !always) return const SizedBox.shrink();
    final busy = decisions.renewing(machine.id);
    return Notice(
      icon: Icons.system_update_alt,
      text: busy
          ? 'Renewing the helper on ${machine.title}…'
          : o.renews
          ? 'The helper on ${machine.title} is older than this app. Renewing it takes a few seconds, and your sessions can stay open.'
          : 'The helper on ${machine.title} is older than this app. Run the two commands of step 1 of the setup there again. '
                'From then on you can renew it from here.',
      actions: [
        if (setup)
          TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => MachineSetupScreen(machine: machine)),
            ),
            child: Text(o.renews ? 'By hand' : 'Set up'),
          ),
        if (o.renews) TextButton(onPressed: busy ? null : () => _renew(context, decisions), child: const Text('Renew')),
      ],
    );
  }
}

/// For when trying again doesn't help. Says whether it is done.
Future<bool> eraseUnreadable(BuildContext context) async {
  final sure = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Erase what can\'t be read?'),
      content: const SingleChildScrollView(
        child: Text(
          'Try again first, also after restarting the phone. Only what can\'t be read is erased from this phone, '
          'which may be all of it: answers that were not sent yet, your machines, and this phone\'s key. '
          'You would then set these up again. Nothing changes on your machines.',
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Erase')),
      ],
    ),
  );
  if (sure != true) return false;
  try {
    await Store.eraseUnreadable();
    return true;
  } catch (e) {
    if (context.mounted) snack(context, 'Could not erase it. Clearing the app\'s storage in the phone\'s settings may help. ($e)');
    return false;
  }
}

/// Asks for the author's own name for a project. [usual] is what it is
/// called without one.
Future<void> renameProject(BuildContext context, String machine, String folder, String usual) async {
  final decisions = DecisionsScope.read(context);
  final name = await showDialog<String>(
    context: context,
    builder: (_) => _NameDialog(name: decisions.ownName(machine, folder) ?? '', usual: usual),
  );
  if (name == null) return;
  try {
    await decisions.rename(machine, folder, name);
  } catch (e) {
    if (context.mounted) snack(context, 'Could not save the name: $e');
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.name, required this.usual});

  final String name, usual;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.name);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Name of this project'),
        content: TextField(
          controller: _name,
          autofocus: true,
          maxLength: 80,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            hintText: widget.usual,
            helperText: 'Only on this phone. Leave it empty for the usual name.',
            helperMaxLines: 3,
          ),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, _name.text), child: const Text('Save')),
        ],
      );
}

/// Shows a machine's host key; the author says whether it is the right one.
Future<bool> trustHost(BuildContext context, UnknownHost e) async {
  final decisions = DecisionsScope.read(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: Icon(e.changed ? Icons.warning_amber : Icons.verified_user_outlined),
      title: Text(e.changed ? 'The host key has changed' : 'Is this the right machine?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(e.changed
                ? '${e.machine.hostname} shows another key than before. It may have been reinstalled, or '
                    'someone may be in between. Go on only if you know why it changed.'
                : 'First connection to ${e.machine.hostname}. Compare its key with the one Pocket SSH shows for it, or ask '
                    'whoever runs it.'),
            const SizedBox(height: 12),
            SelectableText('${e.type}\n${e.fingerprint}', style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(e.changed ? 'Trust the new key' : 'Trust')),
      ],
    ),
  );
  if (ok != true) return false;
  await e.trust();
  await decisions.sync(e.machine.id);
  return true;
}

/// How far an answer has got, in words.
String progress(Decisions decisions, Entry e, Question q) {
  final p = decisions.pending(e, q.id);
  if (p != null && p.state == PendingState.waiting) {
    return p.reason == null ? 'Saved on the phone, to be sent' : 'Not accepted yet: ${p.reason}';
  }
  final a = q.answer;
  if (p != null || a == null || !(a.typed || a.delivered)) return 'On ${e.machine.title}, Claude hasn\'t read it yet';
  return a.delivered ? 'Claude has read it' : 'Claude was told';
}
