import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/machine.dart';
import '../models/overview.dart';
import '../models/pending.dart';
import 'link.dart';
import 'store.dart';

/// What is known of one machine.
class MachineState {
  Overview? overview;

  /// When [overview] was fetched, or null for one kept from an earlier run
  /// of an older app.
  DateTime? at;
  LinkError? error;
  bool busy = false;
}

/// Where a question stands for the author.
enum Standing {
  /// It waits for an answer.
  open,

  /// It was reworded after, or before, the answer: it waits again.
  changed,

  /// Answered on the phone, not yet on the machine.
  waiting,

  /// The machine has the answer.
  answered,
}

typedef Entry = ({Machine machine, Project project});

/// The machines, their questions, and the answers on their way: what the
/// screens show. Answers are saved on the phone before they are sent.
class Decisions extends ChangeNotifier {
  Decisions({Link Function(Machine)? link}) : _link = link ?? SshLink.new;

  final Link Function(Machine) _link;
  final Map<String, MachineState> _states = {};
  final Map<String, Future<void>> _running = {};
  final Set<String> _again = {};
  List<Machine> machines = [];
  List<Pending> outbox = [];
  Map<String, String> _drafts = {};
  bool loaded = false;
  bool _disposed = false;
  Timer? _draftTimer;
  final Map<String, List<Timer>> _looks = {};

  MachineState state(String machine) => _states.putIfAbsent(machine, MachineState.new);

  @override
  void dispose() {
    _disposed = true;
    _draftTimer?.cancel();
    _looks.values.expand((t) => t).forEach((t) => t.cancel());
    super.dispose();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> load() async {
    machines = await Store.machines();
    outbox = await Store.outbox();
    _drafts = await Store.drafts();
    for (final m in machines) {
      final saved = await Store.overview(m.id);
      if (saved == null) continue;
      state(m.id)
        ..overview = Overview((saved['overview'] as Map).cast())
        ..at = DateTime.tryParse('${saved['at']}');
    }
    loaded = true;
    _changed();
  }

  // -------------------------------------------------------------- reading

  List<Entry> get projects => [
        for (final m in machines)
          for (final p in state(m.id).overview?.projects ?? const <Project>[]) (machine: m, project: p),
      ]..sort((a, b) {
          int count(Entry e, [Needed? n]) =>
              e.project.questions.where((q) => (n == null || q.needed == n) && needsAuthor(e, q)).length;
          var c = count(b, Needed.blocking).compareTo(count(a, Needed.blocking));
          if (c == 0) c = count(b).compareTo(count(a));
          return c != 0 ? c : a.project.name.toLowerCase().compareTo(b.project.name.toLowerCase());
        });

  /// The project as it is now, or null once it is gone.
  Entry? find(String machine, String project) {
    for (final m in machines) {
      if (m.id != machine) continue;
      for (final p in state(m.id).overview?.projects ?? const <Project>[]) {
        if (p.key == project) return (machine: m, project: p);
      }
    }
    return null;
  }

  Iterable<Pending> pendingOf(Entry e) =>
      outbox.where((p) => p.machine == e.machine.id && p.project == e.project.key);

  Pending? pending(Entry e, String question) => pendingOf(e).where((p) => p.question == question).lastOrNull;

  Standing standing(Entry e, Question q) {
    final p = pending(e, q.id);
    if (p != null && p.state != PendingState.closed) {
      // One that was sent for another wording than the one now shown is
      // for the machine to judge; it says "changed" if it is refused.
      return switch (p.state) {
        PendingState.changed => Standing.changed,
        PendingState.sent => Standing.answered,
        _ => Standing.waiting,
      };
    }
    final a = q.answer;
    if (a == null) return Standing.open;
    return a.stale ? Standing.changed : Standing.answered;
  }

  bool needsAuthor(Entry e, Question q) => standing(e, q).index <= Standing.changed.index;

  /// Answers whose question, or whole project, was gone when they arrived.
  List<Pending> strays(Entry e) => pendingOf(e)
      .where((p) => p.kind == null && p.state != PendingState.sent)
      .where((p) => p.state == PendingState.closed || !e.project.questions.any((q) => q.id == p.question))
      .toList();

  List<Pending> get lost => outbox
      .where((p) => state(p.machine).overview != null && p.state != PendingState.sent && find(p.machine, p.project) == null)
      .toList();

  /// The questions that wait for the author, the most urgent first.
  List<Question> waiting(Entry e) {
    final found = e.project.questions.where((q) => needsAuthor(e, q)).toList();
    return [for (final n in Needed.values) ...found.where((q) => q.needed == n)];
  }

  // ------------------------------------------------------------- changing

  Future<void> _saveOutbox() => Store.saveOutbox(outbox);

  /// Answers a question. Returns once the answer is safe on the phone.
  Future<void> answer(Entry e, Question q, Reply reply, String note) async {
    final p = Pending(
      id: Pending.newId(),
      machine: e.machine.id,
      project: e.project.key,
      at: DateTime.now(),
      question: q.id,
      title: q.title,
      wording: q.wording,
      reply: reply,
      note: note.trim(),
    );
    // It takes the place of an earlier one.
    await _put(p, (o) => o.machine == p.machine && o.project == p.project && o.question == p.question);
    setDraft(e, q.id, '');
  }

  /// Sends a standard prompt to the project's session.
  Future<void> ask(Entry e, String kind) => _put(
        Pending(id: Pending.newId(), machine: e.machine.id, project: e.project.key, at: DateTime.now(), kind: kind),
        (o) => o.machine == e.machine.id && o.project == e.project.key && o.kind == kind,
      );

  Future<void> _put(Pending p, bool Function(Pending) replaced) async {
    final before = outbox;
    outbox = [...outbox.where((o) => !replaced(o)), p];
    try {
      await _saveOutbox();
    } catch (_) {
      outbox = before;
      rethrow;
    }
    _changed();
    unawaited(sync(p.machine));
  }

  /// Takes something that hasn't arrived out of the outbox.
  Future<void> discard(Pending p) async {
    outbox = [...outbox.where((o) => o.id != p.id)];
    _changed();
    await _saveOutbox();
  }

  String _draftKey(Entry e, String question) => '${e.machine.id}/${e.project.key}/$question';
  String draft(Entry e, String question) => _drafts[_draftKey(e, question)] ?? '';

  void setDraft(Entry e, String question, String text) {
    final key = _draftKey(e, question);
    if ((_drafts[key] ?? '') == text) return;
    text.isEmpty ? _drafts.remove(key) : _drafts[key] = text;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), saveDrafts);
  }

  Future<void> saveDrafts() async {
    _draftTimer?.cancel();
    try {
      await Store.saveDrafts(_drafts);
    } catch (e) {
      // Nothing is lost yet: the words are still on the screen.
      debugPrint('Could not save the drafts: $e');
    }
  }

  Future<void> saveMachine(Machine m) async {
    final known = machines.any((o) => o.id == m.id);
    final next = [for (final o in machines) o.id == m.id ? m : o, if (!known) m];
    await Store.saveMachines(next);
    machines = next;
    state(m.id).error = null;
    _changed();
    unawaited(sync(m.id));
  }

  Future<void> removeMachine(Machine m) async {
    final next = [...machines.where((o) => o.id != m.id)];
    await Store.saveMachines(next);
    machines = next;
    outbox = [...outbox.where((p) => p.machine != m.id)];
    _drafts.removeWhere((k, _) => k.startsWith('${m.id}/'));
    _states.remove(m.id);
    _changed();
    await _saveOutbox();
    await saveDrafts();
    await Store.saveOverview(m.id, null);
  }

  // -------------------------------------------------------------- syncing

  Future<void> syncAll() => Future.wait([for (final m in machines) sync(m.id)]);

  /// Sends what waits for a machine and fetches its questions. One at a
  /// time for each: asked for meanwhile, it runs once more.
  Future<void> sync(String id) {
    final running = _running[id];
    if (running != null) {
      _again.add(id);
      return running;
    }
    // In braces: a future returned here (its own) would be waited for.
    return _running[id] = _syncAll(id).whenComplete(() {
      _running.remove(id);
    });
  }

  Future<void> _syncAll(String id) async {
    do {
      _again.remove(id);
      await _sync(id);
    } while (_again.contains(id) && !_disposed);
  }

  Future<void> _sync(String id) async {
    final m = machines.where((m) => m.id == id).firstOrNull;
    if (m == null || _disposed) return;
    final s = state(id)..busy = true;
    _changed();
    final link = _link(m);
    try {
      for (final p in outbox.where((p) => p.machine == id && p.state == PendingState.waiting).toList()) {
        if (!outbox.contains(p)) continue; // replaced or discarded meanwhile
        final reply = await link.request(p.request);
        switch (reply['result']) {
          case 'stored':
            p
              ..state = PendingState.sent
              ..reason = null;
          case 'changed':
            p
              ..state = PendingState.changed
              ..reason = null;
          case 'closed':
            p
              ..state = PendingState.closed
              ..reason = null;
          default:
            p.reason = '${reply['error'] ?? 'The machine gave no proper answer.'}';
        }
        await _saveOutbox();
        _changed();
      }
      final sent = outbox.where((p) => p.machine == id && p.state == PendingState.sent).toSet();
      final reply = await link.request({'op': 'list'});
      if (reply['projects'] is! List) throw LinkError('${reply['error'] ?? '${m.title} gave no proper answer.'}');
      if (!machines.contains(m)) return; // removed or edited meanwhile
      s
        ..overview = Overview(reply)
        ..at = DateTime.now()
        ..error = null;
      if (sent.isNotEmpty) {
        // The overview shows these now.
        outbox = [...outbox.where((p) => !sent.contains(p))];
        await _saveOutbox();
        _lookAgain(id);
      }
      await Store.saveOverview(id, {'at': s.at!.toIso8601String(), 'overview': reply});
    } on LinkError catch (e) {
      s.error = e;
    } catch (e) {
      s.error = LinkError('Could not save on this phone: $e');
    } finally {
      link.close();
      s.busy = false;
      _changed();
    }
  }

  /// Shortly after something was sent: has Claude read it?
  void _lookAgain(String id) {
    _looks.remove(id)?.forEach((t) => t.cancel());
    if (_disposed) return;
    _looks[id] = [for (final s in const [5, 20]) Timer(Duration(seconds: s), () => sync(id))];
  }

  /// A connection to ask a machine more: browsing its folders, its prompts.
  Link open(Machine m) => _link(m);
}
