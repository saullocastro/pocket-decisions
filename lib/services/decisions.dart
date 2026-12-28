import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';

import '../models/machine.dart';
import '../models/overview.dart';
import '../models/pending.dart';
import '../version.dart';
import 'link.dart';
import 'store.dart';

/// What is known of one machine.
class MachineState {
  Overview? overview;

  /// When [overview] was fetched, or null for one kept from an earlier run
  /// of an older app.
  DateTime? at;

  /// The address [overview] was fetched from, or null if that isn't known.
  String? from;
  LinkError? error;
  bool busy = false;

  /// Whether [overview] was fetched since the app started.
  bool fresh = false;

  /// Whether [overview] may no longer be how things stand.
  bool get old {
    final at = this.at;
    if (overview == null || error != null || at == null) return true;
    final age = DateTime.now().difference(at);
    // From the future: the phone's clock was set back.
    return age > const Duration(minutes: 5) || age < const Duration(minutes: -1);
  }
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

/// What renewing the helper would change in Claude Code's settings.
class SettingsChange {
  SettingsChange(this.path, this.change);
  final String path, change;
}

typedef Entry = ({Machine machine, Project project});

/// The machines, their questions, and the answers on their way: what the
/// screens show. Answers are saved on the phone before they are sent.
class Decisions extends ChangeNotifier {
  Decisions({Link Function(Machine)? link}) : _link = link ?? SshLink.new;

  final Link Function(Machine) _link;
  final Map<String, MachineState> _states = {};
  final Map<String, Future<void>> _running = {};
  final Map<String, ({Link link, DateTime since})> _links = {};
  final Set<String> _again = {}, _asked = {};

  /// The connections kept for the next time, while the app is on screen.
  final Map<String, Link> _kept = {};
  bool _keeps = false;

  /// The machines that refused this phone's key, and how often since it last
  /// worked. Kept on the phone: the checks in the background go by it too.
  Map<String, Refusal> _refused = {};

  /// The same for those that failed in another way.
  final Map<String, ({int times, DateTime until})> _failed = {};
  List<Machine> machines = [];
  List<Pending> outbox = [];
  Map<String, Draft> _drafts = {};
  Map<String, Map<String, String>> _names = {};
  Map<String, String> _aside = {};
  List<TakenBack> _back = [];

  /// Of those that were taken back, the ones that Claude had read.
  final Set<String> _read = {};
  bool loaded = false;
  bool _disposed = false;
  Timer? _draftTimer, _late;
  final Map<String, List<Timer>> _looks = {};

  MachineState state(String machine) => _states.putIfAbsent(machine, MachineState.new);

  @override
  void dispose() {
    _disposed = true;
    _draftTimer?.cancel();
    _late?.cancel();
    _looks.values.expand((t) => t).forEach((t) => t.cancel());
    keepConnections(false);
    super.dispose();
  }

  /// Stops what is under way, and returns once nothing is saved any more.
  Future<void> end() async {
    if (!_disposed) dispose();
    for (final l in [..._links.values]) {
      l.link.close();
    }
    await Future.wait([..._running.values]);
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> load() async {
    // All or nothing: saving what was read halfway would lose the rest.
    final (m, o, d, n, a, b, r) = (
      await Store.machines(),
      await Store.outbox(),
      await Store.drafts(),
      await Store.names(),
      await Store.aside(),
      await Store.takenBack(),
      await Store.refused(),
    );
    machines = m;
    outbox = o;
    _drafts = d;
    _names = n;
    _aside = a;
    _back = b;
    _refused = r;
    for (final m in machines) {
      if (_refused.containsKey(m.id)) state(m.id).error = KeyRefused(m)..before = true;
      final saved = await Store.overview(m.id);
      if (saved == null) continue;
      final s = state(m.id)
        ..overview = Overview((saved['overview'] as Map).cast())
        ..at = DateTime.tryParse('${saved['at']}')
        ..from = saved['from'] as String?;
      // The address was changed, and the new one not reached since.
      if (s.from != null && s.from != m.address) s.at = null;
    }
    loaded = true;
    _changed();
  }

  /// Before what is saved has been read, a change would overwrite it.
  void _mustBeLoaded() {
    if (!loaded) throw StateError('What is saved on this phone could not be read yet.');
  }

  // -------------------------------------------------------------- reading

  /// First where nothing goes on without the author, then by what is asked.
  List<Entry> get projects => [
        for (final m in machines)
          for (final p in state(m.id).overview?.projects ?? const <Project>[]) (machine: m, project: p),
      ]..sort((a, b) {
          int count(Entry e, [Needed? n]) =>
              e.project.questions.where((q) => (n == null || q.needed == n) && needsAuthor(e, q)).length;
          var c = (yourTurn(b) ? 1 : 0).compareTo(yourTurn(a) ? 1 : 0);
          if (c == 0) c = count(b, Needed.blocking).compareTo(count(a, Needed.blocking));
          if (c == 0) c = count(b).compareTo(count(a));
          return c != 0 ? c : nameOf(a).toLowerCase().compareTo(nameOf(b).toLowerCase());
        });

  static String _place(Entry e) => '${e.machine.id}/${e.project.key}';

  /// Whether something is on its way to the session, which it goes on with.
  bool underWay(Entry e) =>
      pendingOf(e).any((p) => p.state == PendingState.waiting || p.state == PendingState.sent) ||
      e.project.asks.isNotEmpty ||
      e.project.questions.any((q) => q.answer != null && !q.answer!.delivered && standing(e, q) == Standing.answered);

  /// Whether Claude has stopped there, and the author hasn't replied to that.
  bool yourTurn(Entry e) => e.project.stopped && !underWay(e) && !isAside(e);

  /// Whether the author leaves it at that, until Claude has done more.
  bool isAside(Entry e) => e.project.session?.turn != null && _aside[_place(e)] == e.project.session!.turn;

  Future<void> setAside(Entry e, bool on) async {
    _mustBeLoaded();
    final next = {..._aside};
    on ? next[_place(e)] = e.project.session!.turn! : next.remove(_place(e));
    final old = _aside;
    _aside = next;
    _changed();
    try {
      await Store.saveAside(next);
    } catch (_) {
      if (identical(_aside, next)) {
        _aside = old;
        _changed();
      }
      rethrow;
    }
  }

  /// Whether the helper there is new enough for messages.
  bool takesMessages(Entry e) => state(e.machine.id).overview?.takesMessages ?? false;

  /// The author's own name for a folder, if there is one.
  String? ownName(String machine, String folder) => _names[machine]?[folder];

  /// What a folder is called without a name of the author's own.
  String usualName(String machine, String folder) =>
      state(machine).overview?.projects.where((p) => p.folder == folder).firstOrNull?.name ?? folder.split('/').last;

  /// What a project is called: the author's own name for it, or else the one
  /// in its questions file, or its folder's.
  String nameOf(Entry e) => ownName(e.machine.id, e.project.folder) ?? e.project.name;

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
    // Once the overview shows the answer itself, that is what counts.
    final shown = p?.state == PendingState.sent && q.answer?.id == p?.id;
    if (p != null && p.state != PendingState.closed && !shown) {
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

  /// How long something may be on its way before that is said.
  static const _soon = Duration(seconds: 10);

  /// What is still only on this phone, apart from what was sent just now.
  List<Pending> unsent([Entry? e]) => (e == null ? outbox : pendingOf(e)).where((p) {
        final s = state(p.machine);
        return p.state == PendingState.waiting && (!s.busy || s.error != null || clock.now().difference(p.at) >= _soon);
      }).toList();

  /// Whether a question was closed, rather than missing from a file that is
  /// being edited. One that was explained, or asked again, is still open.
  bool closed(Entry e, String question) =>
      pending(e, question)?.state == PendingState.closed ||
      e.project.recent.any((c) => c.question == question && c.how != 'explained' && c.how != 'asked-again');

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
      at: clock.now(),
      question: q.id,
      title: q.title,
      wording: q.wording,
      reply: reply,
      note: note.trim(),
    );
    // It takes the place of an earlier one.
    await _put(p, (o) => o.machine == p.machine && o.project == p.project && o.question == p.question);
    setDraft(e, q.id, null, '');
  }

  /// Sends a standard prompt to the project's session.
  Future<void> ask(Entry e, String kind) => _put(
        Pending(id: Pending.newId(), machine: e.machine.id, project: e.project.key, at: clock.now(), kind: kind),
        (o) => o.machine == e.machine.id && o.project == e.project.key && o.kind == kind,
      );

  /// Sends a message in the author's own words. Returns once it is safe on
  /// the phone. Unlike an answer, it doesn't replace the one before.
  Future<void> write(Entry e, String text) async {
    await _put(
      Pending(
        id: Pending.newId(),
        machine: e.machine.id,
        project: e.project.key,
        at: clock.now(),
        kind: Pending.message,
        note: text.trim(),
      ),
      (_) => false,
    );
    // Words of another message may have come back before these meanwhile.
    final now = draft(e, Pending.message)?.note ?? '';
    if (now.endsWith(text)) setDraft(e, Pending.message, null, now.substring(0, now.length - text.length).trimRight());
  }

  Future<void> _put(Pending p, bool Function(Pending) replaced) async {
    _mustBeLoaded();
    final old = outbox.where(replaced).toList();
    outbox = [...outbox.where((o) => !replaced(o)), p];
    try {
      await _saveOutbox();
    } catch (_) {
      // Only this one: another may have been added meanwhile. The phone may
      // have it all the same, so what stands now is saved once more.
      if (outbox.contains(p)) {
        outbox = [...outbox.where((o) => o != p), ...old];
        await _saveOutbox().catchError((Object _) {});
      }
      rethrow;
    }
    _changed();
    _late?.cancel();
    if (!_disposed) _late = Timer(_soon, _changed);
    _failed.remove(p.machine);
    unawaited(_look(p.machine));
  }

  /// Takes something that hasn't arrived out of the outbox.
  Future<void> discard(Pending p) async {
    _mustBeLoaded();
    // It may have arrived all the same, and only the reply got lost.
    if (p.kind != null) await _remember(TakenBack(machine: p.machine, project: p.project, id: p.id));
    await _drop(p.id);
    _failed.remove(p.machine);
    if (p.kind != null) unawaited(Future.microtask(() => _look(p.machine)));
  }

  /// Takes a message out of the outbox, and its words back into the box. See
  /// [takeBack] for what it says.
  Future<bool?> dontSend(Pending p) async {
    _mustBeLoaded();
    if (!isTakenBack(p.id)) {
      // With its words, until they are safe elsewhere: the app may be closed
      // at any moment.
      final b = TakenBack(machine: p.machine, project: p.project, id: p.id, note: p.note);
      await _remember(b);
      await _restore(p.machine, p.project, p.note);
      await _wordsAreBack(b);
      await _drop(p.id);
    }
    _failed.remove(p.machine);
    await _look(p.machine);
    return isTakenBack(p.id) ? null : !_read.remove(p.id);
  }

  Future<void> _drop(String id) async {
    outbox = [...outbox.where((o) => o.id != id)];
    _changed();
    await _saveOutbox();
  }

  /// Whether this prompt or message is being taken back.
  bool isTakenBack(String id) => _back.any((b) => b.id == id);

  /// Takes back a message that the machine has, and Claude hasn't read. Its
  /// words are in the box again once that is sure. Says whether it is done:
  /// false when Claude had read it, null when the machine can't be asked now.
  Future<bool?> takeBack(Entry e, String id, String note) async {
    _mustBeLoaded();
    if (!isTakenBack(id)) {
      await _remember(TakenBack(machine: e.machine.id, project: e.project.key, id: id, note: note));
    }
    await sync(e.machine.id);
    return isTakenBack(id) ? null : !_read.remove(id);
  }

  Future<void> _remember(TakenBack b) async {
    _back = [..._back, b];
    _changed();
    try {
      await Store.saveTakenBack(_back);
    } catch (_) {
      _back = [..._back.where((o) => o != b)];
      _changed();
      rethrow;
    }
  }

  Future<void> _wordsAreBack(TakenBack b) async {
    final without = TakenBack(machine: b.machine, project: b.project, id: b.id);
    _back = [for (final o in _back) o.id == b.id ? without : o];
    await Store.saveTakenBack(_back);
  }

  /// Goes by what the machine said of those that were taken back, in
  /// [became]. An older helper doesn't say: then by the overview.
  Future<void> _settle(String machine, Map<String, String?> became) async {
    for (final MapEntry(key: id, value: how) in became.entries) {
      final b = _back.where((b) => b.id == id).firstOrNull;
      if (b == null) continue;
      final p = find(machine, b.project)?.project;
      if (how == null && p != null && p.asks.any((a) => a.id == id)) continue; // the next time
      final read = how == 'received' || how == null && p?.message?.id == id;
      if (!read && b.note.isNotEmpty) {
        await _restore(machine, b.project, b.note);
        await _wordsAreBack(b);
      }
      if (outbox.any((o) => o.id == id)) await _drop(id);
      // It may be there still, for when the project is chosen again.
      if (how == null && p == null) continue;
      if (read) _read.add(id);
      _back = [..._back.where((o) => o.id != id)];
      await Store.saveTakenBack(_back);
    }
  }

  /// Puts words into the box for a message, before those that are there.
  Future<void> _restore(String machine, String project, String note) async {
    final key = '$machine/$project/${Pending.message}', old = _drafts[key]?.note ?? '';
    // They may be there already, if the app was closed in between.
    if (old == note || old.startsWith('$note\n\n')) return;
    _drafts[key] = Draft(Reply.custom, old.isEmpty ? note : '$note\n\n$old');
    _changed();
    await saveDrafts();
  }

  String _draftKey(Entry e, String question) => '${e.machine.id}/${e.project.key}/$question';
  Draft? draft(Entry e, String question) => _drafts[_draftKey(e, question)];

  void setDraft(Entry e, String question, Reply? reply, String text) {
    final key = _draftKey(e, question), old = _drafts[key];
    if ((old?.note ?? '') == text && (text.isEmpty || old?.reply == reply)) return;
    text.isEmpty ? _drafts.remove(key) : _drafts[key] = Draft(reply, text);
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), saveDrafts);
  }

  Future<void> saveDrafts() async {
    _draftTimer?.cancel();
    if (!loaded) return;
    try {
      await Store.saveDrafts(_drafts);
    } catch (e) {
      // Nothing is lost yet: the words are still on the screen.
      debugPrint('Could not save the drafts: $e');
    }
  }

  /// Names a folder on this phone; without a [name] it has its usual one.
  Future<void> rename(String machine, String folder, String name) async {
    _mustBeLoaded();
    final next = {for (final e in _names.entries) e.key: {...e.value}}, own = next.putIfAbsent(machine, () => {});
    name.trim().isEmpty ? own.remove(folder) : own[folder] = name.trim();
    final old = _names;
    _names = next;
    _changed();
    try {
      await Store.saveNames(next);
    } catch (_) {
      if (identical(_names, next)) {
        _names = old;
        _changed();
      }
      rethrow;
    }
  }

  final Set<String> _renewing = {};

  /// Whether the helper of a machine is being replaced.
  bool renewing(String machine) => _renewing.contains(machine);

  /// Has a machine's helper fetch the one of this app, and take it instead.
  /// If Claude Code's settings have to change for it, nothing is done and that
  /// change returned; it is made once it comes back as [seen]. Null once done.
  Future<SettingsChange?> renew(Machine m, {SettingsChange? seen}) async {
    final outdated = state(m.id).overview?.outdated ?? false;
    if (!_renewing.add(m.id)) throw LinkError('The helper on ${m.title} is being renewed already.');
    _changed();
    final link = open(m);
    var replied = false;
    try {
      final reply = await link.request({'op': 'renew', 'release': appVersion, 'sha256': helperSha256, if (seen != null) 'seen': seen.change});
      replied = true;
      if (reply['result'] == 'asks') return SettingsChange('${reply['path']}', '${reply['change']}');
      if (reply['result'] != 'renewed') throw LinkError('Not renewed. ${m.title}: ${reply['error'] ?? 'no proper answer'}.');
      // Others may share the home folder, and with it the helper.
      for (final o in machines) {
        if (o.id != m.id) unawaited(_look(o.id));
      }
      await sync(m.id);
      return null;
    } on LinkError catch (e) {
      if (e is KeyRefused) rethrow; // one failed login is enough
      // It may have been renewed all the same, and only the reply got lost.
      await sync(m.id);
      final s = state(m.id);
      if (s.error != null && !replied && !e.before) throw LinkError('It is not known whether the helper was renewed: ${e.message}');
      if (outdated && s.error == null && !(s.overview?.outdated ?? true)) return null;
      rethrow;
    } finally {
      link.close();
      _renewing.remove(m.id);
      _changed();
    }
  }

  /// Adds a folder to the projects of a machine, or removes it.
  Future<void> choose(Machine m, String folder, bool on) async {
    final link = open(m);
    try {
      final reply = await link.request({'op': on ? 'add' : 'remove', 'path': folder});
      if (reply['error'] != null) throw LinkError('${reply['error']}');
    } finally {
      link.close();
    }
  }

  Future<void> saveMachine(Machine m) async {
    _mustBeLoaded();
    final before = machines.where((o) => o.id == m.id).firstOrNull;
    final known = before != null;
    final next = [for (final o in machines) o.id == m.id ? m : o, if (!known) m];
    await Store.saveMachines(next);
    machines = next;
    _links[m.id]?.link.close(); // to its old address
    _kept.remove(m.id)?.close();
    _failed.remove(m.id);
    await _forgive(m.id);
    // It may be another computer now, which doesn't have these.
    final sent = outbox.where((p) => p.machine == m.id && p.state == PendingState.sent).toList();
    for (final p in sent) {
      p.state = PendingState.waiting;
    }
    if (sent.isNotEmpty) await _saveOutbox();
    final s = state(m.id)..error = null;
    // How things stood on what may be another computer says nothing of now.
    // (Older versions didn't save from which address that was.)
    s.from ??= before?.address;
    if (s.from != null && s.from != m.address) s.at = null;
    _changed();
    unawaited(sync(m.id));
  }

  Future<void> removeMachine(Machine m) async {
    _mustBeLoaded();
    final next = [...machines.where((o) => o.id != m.id)];
    await Store.saveMachines(next);
    machines = next;
    _links[m.id]?.link.close();
    _kept.remove(m.id)?.close();
    _failed.remove(m.id);
    await _forgive(m.id);
    outbox = [...outbox.where((p) => p.machine != m.id)];
    _drafts.removeWhere((k, _) => k.startsWith('${m.id}/'));
    _names = {..._names}..remove(m.id);
    _aside = {..._aside}..removeWhere((k, _) => k.startsWith('${m.id}/'));
    _back = [..._back.where((b) => b.machine != m.id)];
    _states.remove(m.id);
    _changed();
    await _saveOutbox();
    await saveDrafts();
    await Store.saveNames(_names);
    await Store.saveAside(_aside);
    await Store.saveTakenBack(_back);
    await Store.saveOverview(m.id, null);
  }

  // -------------------------------------------------------------- syncing

  Future<void> syncAll() => Future.wait([for (final m in machines) sync(m.id)]);

  /// Syncs without having been asked to. Servers ban who fails to log in
  /// again and again: after a failure it waits, longer each time.
  Future<void> look() {
    _changed(); // how long ago things were, also where nothing is asked now
    return Future.wait([for (final m in machines) _look(m.id)]);
  }

  Future<void> _look(String id) => _mayLook(id) ? _run(id) : _running[id] ?? Future.value();

  /// Until when a machine that refused this phone's key is left alone, unless
  /// the author asks for it.
  DateTime? leftAloneUntil(String id) => _mayLook(id) ? null : _refused[id]?.until;

  static const _afterRefusal = [Duration(hours: 1), Duration(hours: 6), Duration(days: 1)];
  static const _afterFailure = [Duration(minutes: 1), Duration(minutes: 2), Duration(minutes: 5), Duration(minutes: 10), Duration(minutes: 15)];

  bool _mayLook(String id) {
    bool over(DateTime? until, Duration most) {
      if (until == null) return true;
      final left = until.difference(clock.now());
      return left <= Duration.zero || left > most; // the phone's clock was set back
    }

    return over(_refused[id]?.until, _afterRefusal.last) && over(_failed[id]?.until, _afterFailure.last);
  }

  Future<void> _forgive(String id) async {
    if (!_refused.containsKey(id)) return;
    _refused = {..._refused}..remove(id);
    await Store.saveRefused(_refused).catchError((Object e) => debugPrint('Could not save that it lets in: $e'));
  }

  /// Takes note of a failure of an attempt made at [began].
  Future<void> _failedAt(String id, DateTime began, LinkError e) async {
    Duration wait(List<Duration> all, int times) => all[times.clamp(1, all.length) - 1];
    if (!e.before) await _forgive(id); // it let the phone in, and failed after that
    if (e is KeyRefused || _refused.containsKey(id)) {
      // Not reached after a refusal: perhaps banned already.
      final times = (_refused[id]?.times ?? 0) + 1;
      _refused = {..._refused, id: (times: times, until: clock.now().add(wait(_afterRefusal, times)))};
      await Store.saveRefused(_refused);
    } else {
      final times = (_failed[id]?.times ?? 0) + 1;
      // Somewhat less, for a timer that comes around by then.
      _failed[id] = (times: times, until: began.add(wait(_afterFailure, times) - const Duration(seconds: 5)));
    }
  }

  /// Whether to keep the connections for the next time, rather than to log in
  /// again each time.
  void keepConnections(bool on) {
    _keeps = on;
    if (on) return;
    for (final l in _kept.values) {
      l.close();
    }
    _kept.clear();
  }

  /// Starts over what has been under way for longer than [age]: after the
  /// phone changed networks, its connection may hang until it times out.
  /// Not [asked] for, a machine that refused the key is left alone. With
  /// [only], one machine.
  Future<void> syncAfresh([Duration age = Duration.zero, bool asked = true, String? only]) {
    if (asked || age == Duration.zero) {
      for (final id in _kept.keys.where((id) => only == null || id == only).toList()) {
        _kept.remove(id)!.close();
      }
    }
    // It may be another network by now.
    only == null ? _failed.clear() : _failed.remove(only);
    for (final e in _links.entries.toList()) {
      if (only != null && e.key != only || !asked && !_mayLook(e.key)) continue;
      if (clock.now().difference(e.value.since) < age) continue;
      _again.add(e.key);
      e.value.link.close();
    }
    if (only != null) return sync(only);
    return asked ? syncAll() : look();
  }

  /// Sends what waits for a machine and fetches its questions. One at a
  /// time for each: asked for meanwhile, it runs once more.
  Future<void> sync(String id) {
    if (_running.containsKey(id)) _asked.add(id);
    return _run(id);
  }

  Future<void> _run(String id) {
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
      _asked.remove(id);
      await _sync(id);
      // Refused meanwhile, only if the author asked for it once more.
    } while (_again.contains(id) && !_disposed && (_asked.contains(id) || _mayLook(id)));
  }

  Future<void> _sync(String id) async {
    final m = machines.where((m) => m.id == id).firstOrNull;
    if (m == null || _disposed) return;
    final s = state(id)..busy = true;
    _changed();
    final began = clock.now(), kept = _kept.remove(id), link = kept ?? _link(m);
    _links[id] = (link: link, since: began);
    var fine = false;
    try {
      final became = <String, String?>{};
      for (final b in _back.where((b) => b.machine == id).toList()) {
        final reply = await link.request({'op': 'cancel', 'project': b.project, 'id': b.id});
        became[b.id] = switch (reply['result']) {
          final String how when how == 'cancelled' || how == 'received' => how,
          _ => null,
        };
        if (!machines.contains(m)) return; // removed or edited meanwhile
      }
      for (final p in outbox.where((p) => p.machine == id && p.state == PendingState.waiting).toList()) {
        if (!outbox.contains(p) || isTakenBack(p.id)) continue; // replaced or discarded meanwhile
        final reply = await link.request(p.request);
        if (!machines.contains(m)) return; // removed or edited meanwhile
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
        ..from = m.address
        ..fresh = true
        ..error = null;
      _failed.remove(id);
      await _forgive(id);
      // First this: without it, what was sent would seem to be gone, should
      // the app be closed now.
      await Store.saveOverview(id, {'at': s.at!.toUtc().toIso8601String(), 'from': s.from, 'overview': reply});
      if (!machines.contains(m)) return; // the new address doesn't have them
      if (sent.isNotEmpty) {
        // The overview shows these now.
        outbox = [...outbox.where((p) => !sent.contains(p))];
        await _saveOutbox();
        _lookAgain(id);
      }
      await _settle(id, became);
      fine = true;
    } on Stopped {
      // It starts over at once.
    } on LinkError catch (e) {
      // A kept connection that was gone says nothing about the machine.
      if (kept != null && !e.before && e is! NoHelper) {
        _again.add(id);
      } else {
        s.error = e;
        if (machines.contains(m)) await _failedAt(id, began, e).catchError((Object e) => debugPrint('Could not save the refusal: $e'));
      }
    } catch (e) {
      s.error = LinkError('Could not save on this phone: $e');
    } finally {
      if (fine && _keeps && !_disposed && machines.contains(m)) {
        _kept[id] = link;
      } else {
        link.close();
      }
      _links.remove(id);
      s.busy = false;
      _changed();
    }
  }

  /// Shortly after something was sent: has Claude read it?
  void _lookAgain(String id) {
    _looks.remove(id)?.forEach((t) => t.cancel());
    if (_disposed) return;
    _looks[id] = [for (final s in const [5, 20]) Timer(Duration(seconds: s), () => _look(id))];
  }

  /// A connection to ask a machine more: browsing its folders, its prompts.
  Link open(Machine m) => _Noting(_link(m), (e) async {
        // A page may have the machine as it was read earlier.
        if (_disposed || !machines.any((o) => o.id == m.id && o.address == m.address)) return;
        if (e != null) {
          state(m.id).error = e;
          _kept.remove(m.id)?.close();
          await _failedAt(m.id, clock.now(), e);
          _changed();
        } else if (_refused.containsKey(m.id)) {
          // It lets the phone in again: what waits can go.
          _failed.remove(m.id);
          await _forgive(m.id);
          unawaited(_look(m.id));
        }
      });
}

/// Has it noted whether the phone was let in, whatever the connection was for.
class _Noting implements Link {
  _Noting(this._link, this._note);
  final Link _link;
  final Future<void> Function(KeyRefused?) _note;

  /// Whether its login was noted. What comes after on the same connection
  /// says nothing of whether the phone would be let in now.
  bool _in = false;

  Future<void> _letIn() async {
    if (_in) return;
    _in = true;
    await _note(null);
  }

  @override
  Future<Map<String, dynamic>> request(Map<String, dynamic> request) async {
    try {
      final reply = await _link.request(request);
      await _letIn();
      return reply;
    } on LinkError catch (e) {
      if (e is KeyRefused) {
        _in = false; // what works after this is a new login
        await _note(e).catchError((Object e) => debugPrint('Could not save the refusal: $e'));
      } else if (!e.before && e is! Stopped) {
        await _letIn();
      }
      rethrow;
    }
  }

  @override
  void close() => _link.close();
}
