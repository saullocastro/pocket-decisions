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
import 'project_screen.dart';

/// A message to a project's session, in the author's own words.
class MessageScreen extends StatefulWidget {
  const MessageScreen({super.key, required this.machine, required this.project});

  final String machine, project;

  @override
  State<MessageScreen> createState() => _MessageScreenState();
}

class _MessageScreenState extends State<MessageScreen> {
  static const _limit = 6000;
  final _text = TextEditingController();
  bool _sending = false;
  Decisions? _decisions;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_decisions != null) return;
    final decisions = _decisions = DecisionsScope.read(context)..addListener(_restored);
    final e = decisions.find(widget.machine, widget.project);
    if (e != null) _text.text = decisions.draft(e, Pending.message)?.note ?? '';
    _text.addListener(_draft);
  }

  @override
  void dispose() {
    _decisions?.removeListener(_restored);
    _text.dispose();
    super.dispose();
  }

  /// A message that was taken back is in the box again.
  void _restored() {
    final e = _decisions!.find(widget.machine, widget.project);
    if (e == null || _sending) return;
    final words = _decisions!.draft(e, Pending.message)?.note ?? '';
    if (words != _text.text) _text.text = words;
  }

  void _draft() {
    final decisions = DecisionsScope.read(context);
    final e = decisions.find(widget.machine, widget.project);
    if (e != null && !_sending) decisions.setDraft(e, Pending.message, Reply.custom, _text.text);
  }

  Future<void> _send(Entry e) async {
    setState(() => _sending = true);
    try {
      await DecisionsScope.read(context).write(e, _text.text);
    } catch (error) {
      if (!mounted) return;
      setState(() => _sending = false);
      return snack(context, 'Could not save your message on this phone: $error');
    }
    if (mounted) Navigator.pop(context);
  }

  /// Puts a phrase into the box, to be added to or sent.
  void _start(String phrase) => _text.value = TextEditingValue(text: phrase, selection: TextSelection.collapsed(offset: phrase.length));

  @override
  Widget build(BuildContext context) {
    final decisions = DecisionsScope.of(context);
    final e = decisions.find(widget.machine, widget.project);
    if (e == null) {
      return Scaffold(
        appBar: AppBar(),
        body: EmptyState(
          icon: Icons.folder_off_outlined,
          title: 'This project is no longer in the list',
          message: _text.text.isEmpty ? null : 'What you were writing:\n\n${_text.text}',
        ),
      );
    }
    final p = e.project, s = p.session;
    final can = decisions.takesMessages(e);
    final quiet = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Scaffold(
      appBar: AppBar(title: Text(decisions.nameOf(e))),
      body: LayoutBuilder(
        builder: (context, room) => Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 16),
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  if (!can) HelperNotice(e.machine, always: true),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Text(placeOf(decisions, e), style: quiet),
                  ),
                  MessagesUnderWay(e),
                  if (p.message case final m?)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Your last message${m.read == null ? '' : ', read ${ago(m.read!)}'}', style: quiet),
                          const SizedBox(height: 4),
                          Text(m.note, maxLines: 6, overflow: TextOverflow.ellipsis),
                        ],
                      ),
                    ),
                  if (s?.last case final said?) LastMessage(text: said, at: s!.lastAt),
                ],
              ),
            ),
            const Divider(height: 1),
            SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: room.maxHeight * 0.7),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (can)
                        ListenableBuilder(
                          listenable: _text,
                          builder: (_, _) => _text.text.isEmpty ? _Phrases(p, onChosen: _start) : const SizedBox.shrink(),
                        ),
                      Flexible(
                        child: TextField(
                          controller: _text,
                          minLines: 2,
                          maxLines: 10,
                          maxLength: _limit,
                          // Words that came back are not to be cut; Send looks at the length.
                          maxLengthEnforcement: MaxLengthEnforcement.none,
                          buildCounter: (_, {required currentLength, required isFocused, maxLength}) =>
                              currentLength > _limit - 500 ? Text('$currentLength / $_limit') : null,
                          textCapitalization: TextCapitalization.sentences,
                          keyboardType: TextInputType.multiline,
                          decoration: const InputDecoration(
                            isDense: true,
                            border: OutlineInputBorder(),
                            hintText: 'What should Claude do next?',
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: ListenableBuilder(
                          listenable: _text,
                          builder: (_, _) {
                            final text = _text.text.trim();
                            return FilledButton.icon(
                              onPressed: can && !_sending && text.isNotEmpty && text.length <= _limit ? () => _send(e) : null,
                              icon: const Icon(Icons.send),
                              label: const Text('Send'),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What is often said at this point, to be put into the empty box.
class _Phrases extends StatelessWidget {
  const _Phrases(this.project, {required this.onChosen});

  final Project project;
  final ValueChanged<String> onChosen;

  @override
  Widget build(BuildContext context) {
    final phrases = [
      if (project.stopped && project.work != 'finished') ('Go on', 'Go on as you proposed.'),
      if (project.stopped) ('What next?', 'What do you suggest to do next, and why? Put what I have to decide in the questions file.'),
      ('How does it stand?', 'Tell me briefly how the work stands: what is done, what is not, and what you are unsure of.'),
      if (project.stopped) ('Check it', 'Check what you did once more, run the tests, and tell me what you found.'),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SizedBox(
        width: double.infinity,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            spacing: 8,
            children: [for (final (label, text) in phrases) ActionChip(label: Text(label), tooltip: text, onPressed: () => onChosen(text))],
          ),
        ),
      ),
    );
  }
}

/// What Claude said last, folded away if there is something else to see.
class LastMessage extends StatelessWidget {
  const LastMessage({super.key, required this.text, this.at, this.open = true});

  final String text;
  final DateTime? at;
  final bool open;

  @override
  Widget build(BuildContext context) => ExpansionTile(
        initiallyExpanded: open,
        leading: const Icon(Icons.chat_outlined),
        title: const Text('Claude\'s last message'),
        subtitle: at == null ? null : Text(ago(at!)),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [SelectionArea(child: Prose(text, style: Theme.of(context).textTheme.bodyMedium))],
      );
}

/// The author's messages that Claude hasn't read yet. Those they take back
/// are in the box again.
class MessagesUnderWay extends StatelessWidget {
  const MessagesUnderWay(this.entry, {super.key});

  final Entry entry;

  @override
  Widget build(BuildContext context) {
    final decisions = DecisionsScope.of(context), e = entry;
    final there = e.project.asks.where((a) => a.kind == Pending.message).toList();
    final here = decisions.pendingOf(e).where((p) => p.isMessage && !there.any((a) => a.id == p.id)).toList();
    Widget one(String note, String state, String label, Future<bool?> Function()? back) => Notice(
          icon: Icons.outgoing_mail,
          text: '${note.length > 300 ? '${note.substring(0, 300).trimRight()}…' : note}\n\n$state',
          actions: [
            if (back != null)
              TextButton(
                onPressed: () async {
                  try {
                    if (await back() == false && context.mounted) snack(context, 'Claude had already read it.');
                  } catch (error) {
                    if (context.mounted) snack(context, 'Could not save it on this phone: $error');
                  }
                },
                child: Text(label),
              ),
          ],
        );
    return Column(
      children: [
        for (final a in there)
          decisions.isTakenBack(a.id)
              ? one(a.note, 'You are taking this back. ${e.machine.title} hasn\'t confirmed it yet.', '', null)
              : one(
                  a.note,
                  a.typed ? 'Claude was told to read it.' : 'On ${e.machine.title}. Claude is told as soon as it is idle.',
                  'Take it back',
                  () => decisions.takeBack(e, a.id, a.note),
                ),
        for (final p in here)
          one(
            p.note,
            decisions.isTakenBack(p.id)
                ? 'You are taking this back. ${e.machine.title} hasn\'t confirmed it yet.'
                : p.state != PendingState.waiting
                ? 'On ${e.machine.title}.'
                : p.reason == null
                ? 'Saved on the phone, to be sent.'
                : 'Not accepted yet: ${p.reason}',
            'Don\'t send',
            decisions.isTakenBack(p.id) || p.state != PendingState.waiting ? null : () => decisions.dontSend(p),
          ),
      ],
    );
  }
}

/// Takes standard prompts back that Claude hasn't received.
Future<void> takeBack(BuildContext context, Entry e, Iterable<String> ids) async {
  final decisions = DecisionsScope.read(context);
  final link = decisions.open(e.machine);
  var refused = false;
  try {
    for (final id in ids) {
      final reply = await link.request({'op': 'cancel', 'project': e.project.key, 'id': id});
      if (reply['error'] != null) throw LinkError('Not taken back: ${reply['error']}');
      if (reply['result'] == 'received') throw LinkError('Not taken back: Claude had already received it.');
    }
  } on LinkError catch (error) {
    refused = error is KeyRefused;
    if (context.mounted) snack(context, error.message);
  } finally {
    link.close();
    if (!refused) await decisions.sync(e.machine.id);
  }
}
