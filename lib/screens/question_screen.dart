import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/overview.dart';
import '../models/pending.dart';
import '../services/decisions.dart';
import '../widgets/empty_state.dart';
import '../widgets/parts.dart';
import '../widgets/prose.dart';
import '../widgets/scope.dart';

/// One question, and the reply to it.
class QuestionScreen extends StatefulWidget {
  const QuestionScreen({super.key, required this.machine, required this.project, required this.question});

  final String machine, project, question;

  @override
  State<QuestionScreen> createState() => _QuestionScreenState();
}

class _QuestionScreenState extends State<QuestionScreen> {
  static const _limit = 6000;
  final _note = TextEditingController();
  final _focus = FocusNode();
  Reply? _reply;
  bool _again = false, _sending = false, _ready = false;

  /// The question as it was when the author began to read it: an answer is
  /// always to what was on the screen.
  Question? _shown;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    _ready = true;
    final decisions = DecisionsScope.read(context);
    final e = decisions.find(widget.machine, widget.project);
    if (e == null) return;
    if (decisions.draft(e, widget.question) case final d?) {
      _reply = d.reply;
      _note.text = d.note;
      _again = true;
    }
    // An answer the rewording overtook: to start from.
    final p = decisions.pending(e, widget.question);
    if (_note.text.isEmpty && p?.state == PendingState.changed) {
      _reply = p!.reply;
      _note.text = p.note;
    }
    _note.addListener(_draft);
  }

  @override
  void dispose() {
    _note.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _draft() {
    final decisions = DecisionsScope.read(context);
    final e = decisions.find(widget.machine, widget.project);
    if (e == null || _sending) return;
    // The answer that was given, untouched, is no draft.
    final given = _standingAnswer(decisions, e);
    final same = _again && given?.reply == _reply && given?.note == _note.text;
    decisions.setDraft(e, widget.question, _reply, same ? '' : _note.text);
  }

  Draft? _standingAnswer(Decisions decisions, Entry e) {
    final p = decisions.pending(e, widget.question);
    if (p != null) return Draft(p.reply, p.note);
    final a = e.project.questions.where((q) => q.id == widget.question).firstOrNull?.answer;
    return a == null ? null : Draft(a.reply, a.note);
  }

  void _choose(Reply? reply) {
    setState(() => _reply = reply);
    _draft();
  }

  String _picked = '';

  static String _line(MapEntry<String, String> o) => 'Option ${o.key}: ${o.value.replaceAll('\n', ' ')}';

  void _pick(MapEntry<String, String> option, Question q) {
    // Another option takes the place of the one tapped before, and of
    // nothing else: also words written right behind it stay.
    final before = [
      _picked,
      ...q.options.entries.map(_line),
    ].where((l) => l.isNotEmpty && _note.text.startsWith(l)).fold('', (a, b) => b.length > a.length ? b : a);
    final own = _note.text.substring(before.length).trim();
    _picked = _line(option);
    setState(() => _reply = Reply.custom);
    _note.value = TextEditingValue(
      text: '$_picked\n$own',
      selection: TextSelection.collapsed(offset: _picked.length + 1 + own.length),
    );
  }

  /// Back to the answer as it stands.
  void _leave(Entry e) {
    setState(() {
      _reply = null;
      _note.clear();
      _again = false;
    });
  }

  Future<void> _send(Entry e, Question q) async {
    final decisions = DecisionsScope.read(context);
    final reply = _reply!;
    setState(() => _sending = true);
    try {
      await decisions.answer(e, q, reply, _note.text);
    } catch (error) {
      if (mounted) {
        setState(() => _sending = false);
        snack(context, 'Could not save your answer on this phone: $error');
      }
      return;
    }
    if (!mounted) return;
    final now = decisions.find(widget.machine, widget.project);
    final next = now == null ? null : decisions.waiting(now).where((o) => o.id != q.id && o.stuck == null).firstOrNull;
    // Not long over the replies to the next question.
    snack(context, 'Saved ${q.id}: ${reply.label}', brief: true);
    if (next == null) {
      Navigator.pop(context);
    } else {
      await Navigator.pushReplacement(
        context,
        MaterialPageRoute<void>(
          builder: (_) => QuestionScreen(machine: widget.machine, project: widget.project, question: next.id),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final decisions = DecisionsScope.of(context);
    final e = decisions.find(widget.machine, widget.project);
    final latest = e?.project.questions.where((q) => q.id == widget.question).firstOrNull;
    if (e == null || latest == null) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.question)),
        body: EmptyState(
          icon: Icons.task_alt,
          title: e == null
              ? 'This project is no longer in the list'
              : decisions.closed(e, widget.question)
              ? '${widget.question} is no longer open'
              : e.project.status == FileStatus.problems
              ? '${widget.question} can\'t be read at the moment'
              : '${widget.question} is no longer in the questions file',
          message: _note.text.isEmpty ? null : 'What you were writing:\n\n${_note.text}',
          actions: [
            if (_note.text.isNotEmpty)
              FilledButton(
                onPressed: () => Clipboard.setData(ClipboardData(text: _note.text)),
                child: const Text('Copy it'),
              ),
          ],
        ),
      );
    }
    _shown ??= latest;
    final reworded = _shown!.wording != latest.wording;
    // What doesn't belong to the wording is always the latest.
    final q = reworded ? _shown! : latest;
    final standing = decisions.standing(e, latest);
    // What was typed stays in sight, also when the question turns out to
    // have an answer.
    final answering = decisions.needsAuthor(e, latest) || _again || (!_sending && _note.text.isNotEmpty);
    final theme = Theme.of(context);
    final quiet = TextStyle(color: theme.colorScheme.onSurfaceVariant);
    return Scaffold(
      appBar: AppBar(title: Text('${q.id} · ${decisions.nameOf(e)}')),
      // The height that the keyboard leaves.
      body: LayoutBuilder(
        builder: (context, room) => Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 24),
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  if (reworded)
                    Notice(
                      icon: Icons.edit_note,
                      text: 'Claude has just reworded this question.',
                      actions: [TextButton(onPressed: () => setState(() => _shown = latest), child: const Text('Show the new wording'))],
                    )
                  else if (standing == Standing.changed)
                    Notice(icon: Icons.edit_note, text: 'Reworded since your answer${_before(decisions, e, latest)}'),
                  if (latest.stuck != null)
                    Notice(icon: Icons.build_outlined, text: 'It can\'t be answered yet: ${latest.stuck}. Claude is asked to mend that.'),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: SelectionArea(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(q.title, style: theme.textTheme.titleLarge),
                          const SizedBox(height: 8),
                          Wrap(spacing: 8, children: [Tag.needed(context, q.needed), if (q.follows != null) Tag('Follows ${q.follows}')]),
                          if (q.meanwhile != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text('Meanwhile: ${q.meanwhile}', style: quiet),
                            ),
                          const SizedBox(height: 16),
                          Prose(q.text),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  for (final o in q.options.entries)
                    _Option(
                      letter: o.key,
                      text: o.value,
                      recommended: q.recommended.contains(o.key),
                      onTap: answering ? () => _pick(o, q) : null,
                    ),
                  if (q.recommendation.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Recommendation', style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
                          const SizedBox(height: 4),
                          Prose(q.recommendation),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            SafeArea(
              top: false,
              child: answering
                  ? _form(e, q, latest, max(room.maxHeight * 0.65, min(room.maxHeight - 1, 200)), standing)
                  : _given(decisions, e, latest, room.maxHeight * 0.4),
            ),
          ],
        ),
      ),
    );
  }

  String _before(Decisions decisions, Entry e, Question q) {
    final p = decisions.pending(e, q.id);
    final reply = p?.reply ?? q.answer?.reply, note = p?.note ?? q.answer?.note ?? '';
    return reply == null ? '.' : ', which was: ${reply.label}${note.isEmpty ? '' : '. $note'}';
  }

  Widget _given(Decisions decisions, Entry e, Question q, double most) {
    final p = decisions.pending(e, q.id);
    final reply = p?.reply ?? q.answer!.reply, note = p?.note ?? q.answer!.note;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: most),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Your answer: ${reply.label}', style: Theme.of(context).textTheme.titleSmall),
            if (note.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(note)),
            Row(
              children: [
                Expanded(child: Text(progress(decisions, e, q), style: Theme.of(context).textTheme.bodySmall)),
                TextButton(
                  onPressed: () {
                    setState(() {
                      _again = true;
                      _reply = reply;
                    });
                    _note.text = note;
                  },
                  child: const Text('Change'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _form(Entry e, Question q, Question latest, double most, Standing standing) {
    final canAgree = q.recommendation.isNotEmpty;
    final reply = _reply;
    final reworded = q.wording != latest.wording;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: most),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (standing.index > Standing.changed.index)
                    Row(
                      children: [
                        Expanded(child: Text('Changing your answer', style: Theme.of(context).textTheme.titleSmall)),
                        TextButton(onPressed: () => _leave(e), child: const Text('Keep it as it was')),
                      ],
                    ),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<Reply>(
                      // Below each other when the words don't fit side by side.
                      direction: MediaQuery.textScalerOf(context).scale(330) > MediaQuery.sizeOf(context).width
                          ? Axis.vertical
                          : Axis.horizontal,
                      emptySelectionAllowed: true,
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(value: Reply.agree, label: Text(Reply.agree.label), enabled: canAgree),
                        ButtonSegment(value: Reply.explain, label: Text(Reply.explain.label)),
                        ButtonSegment(value: Reply.custom, label: Text(Reply.custom.label)),
                      ],
                      selected: {?reply},
                      onSelectionChanged: (s) {
                        _choose(s.firstOrNull);
                        if (_reply == Reply.custom) _focus.requestFocus();
                      },
                    ),
                  ),
                  if (reply != null) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: _note,
                      focusNode: _focus,
                      minLines: 1,
                      maxLines: 6,
                      maxLength: _limit,
                      buildCounter: (_, {required currentLength, required isFocused, maxLength}) =>
                          currentLength > _limit - 500 ? Text('$currentLength / $_limit') : null,
                      textCapitalization: TextCapitalization.sentences,
                      keyboardType: TextInputType.multiline,
                      decoration: InputDecoration(
                        isDense: true,
                        border: const OutlineInputBorder(),
                        hintText: switch (reply) {
                          Reply.agree => 'Add a note (optional)',
                          Reply.explain => 'What isn\'t clear? (optional)',
                          Reply.custom => 'Your answer',
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          // Always in sight, whatever the keyboard leaves.
          if (reply == null)
            const SizedBox(height: 10)
          else
            Padding(
              padding: EdgeInsets.fromLTRB(12, most < 80 ? 0 : 8, 12, most < 80 ? 0 : 8),
              child: SizedBox(
                width: double.infinity,
                child: ListenableBuilder(
                  listenable: _note,
                  builder: (_, _) {
                    final ready =
                        !_sending &&
                        !reworded &&
                        latest.stuck == null &&
                        (reply != Reply.agree || canAgree) &&
                        _note.text.trim().length <= _limit &&
                        (reply != Reply.custom || _note.text.trim().isNotEmpty);
                    return FilledButton.icon(
                      onPressed: ready ? () => _send(e, latest) : null,
                      icon: const Icon(Icons.send),
                      label: Text(reworded ? 'Look at the new wording first' : 'Send'),
                    );
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Option extends StatelessWidget {
  const _Option({required this.letter, required this.text, required this.recommended, this.onTap});

  final String letter, text;
  final bool recommended;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: recommended ? c.primary : c.outlineVariant, width: recommended ? 2 : 1),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(letter, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.primary)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Prose(text, style: Theme.of(context).textTheme.bodyMedium),
                    if (recommended)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text('Recommended', style: Theme.of(context).textTheme.labelSmall?.copyWith(color: c.primary)),
                      ),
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
