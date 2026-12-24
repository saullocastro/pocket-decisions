/// What a machine's helper tells of its projects. All of it is read
/// tolerantly: it is made from files that a program wrote.
library;

import '../version.dart';

String _text(Object? v) => v is String ? v : '';
String? _maybe(Object? v) => v is String && v.trim().isNotEmpty ? v : null;
Map<String, dynamic> _map(Object? v) => v is Map ? v.cast<String, dynamic>() : const {};
Map<String, dynamic>? _mapOrNull(Object? v) => v is Map ? v.cast<String, dynamic>() : null;
List<Map<String, dynamic>> _maps(Object? v) =>
    v is List ? [for (final e in v) if (e is Map) e.cast<String, dynamic>()] : const [];
List<String> _texts(Object? v) => v is List ? [for (final e in v) if (e is String) e] : const [];

/// How soon an answer is needed.
enum Needed {
  blocking('Blocking'),
  soon('Soon'),
  whenever('Whenever');

  const Needed(this.label);
  final String label;

  static Needed of(Object? v) => Needed.values.firstWhere((n) => n.name == v, orElse: () => Needed.soon);
}

/// The three replies there are.
enum Reply {
  agree('Agree'),
  explain('Explain more'),
  custom('My answer');

  const Reply(this.label);
  final String label;

  static Reply of(Object? v) => Reply.values.firstWhere((r) => r.name == v, orElse: () => Reply.custom);
}

/// An answer as the machine has it.
class StoredAnswer {
  StoredAnswer(Map<String, dynamic> j)
      : id = _text(j['id']),
        reply = Reply.of(j['reply']),
        note = _text(j['note']),
        stale = j['stands'] == 'changed',
        typed = j['typed'] == true,
        delivered = j['delivered'] == true;

  final String id;
  final Reply reply;
  final String note;

  /// The question was reworded after this answer.
  final bool stale;

  /// Claude was told that there is an answer.
  final bool typed;

  /// Claude has read it.
  final bool delivered;
}

class Question {
  Question(Map<String, dynamic> j)
      : id = _text(j['id']),
        title = _text(j['title']),
        text = _text(j['text']),
        options = {for (final e in _map(j['options']).entries) e.key: _text(e.value)},
        recommendation = _text(j['recommendation']),
        recommended = _texts(j['recommended']).toSet(),
        needed = Needed.of(j['needed']),
        meanwhile = _maybe(j['meanwhile']),
        follows = _maybe(j['follows']),
        wording = _text(j['wording']),
        stuck = _maybe(j['stuck']),
        answer = j['answer'] is Map ? StoredAnswer(_map(j['answer'])) : null;

  final String id, title, text, recommendation, wording;
  final Map<String, String> options;
  final Set<String> recommended;
  final Needed needed;
  final String? meanwhile, follows;

  /// Why it can't be answered yet: the file has a mistake there.
  final String? stuck;
  final StoredAnswer? answer;
}

class Closed {
  Closed(Map<String, dynamic> j)
      : question = _text(j['question']),
        title = _text(j['title']),
        reply = Reply.of(j['reply']),
        note = _text(j['note']),
        how = _text(j['how']),
        what = _text(j['what']);

  final String question, title, note, how, what;
  final Reply reply;
}

/// What a session is doing.
enum Doing {
  working('Claude is working'),

  /// Its turn is over, but a command or an agent goes on, and will wake it.
  background('Claude waits for a background job'),

  /// A dialog is open in the session, which only it can close.
  asking('Claude waits for you in its session'),

  /// It wakes up by itself at a set time.
  later('Claude goes on later by itself'),
  idle('Claude has stopped'),

  /// Nobody gave it anything to do yet.
  opened('Claude is open, with nothing to do yet');

  const Doing(this.label);
  final String label;

  static Doing of(Object? v) => values.firstWhere((d) => d.name == v, orElse: () => idle);
}

/// Where a project's Claude session runs, and how it is getting on.
class SessionPlace {
  SessionPlace(Map<String, dynamic> j)
      : host = _maybe(j['host']),
        dir = _maybe(j['dir']),
        zellij = _maybe(j['zellij']),
        tab = _maybe(j['tab']),
        running = j['running'] == true,
        doing = Doing.of(j['state']),
        since = DateTime.tryParse(_text(j['since'])),
        turn = _maybe(j['turn']),
        dialog = _maybe(j['asks']),
        last = _maybe(_map(j['last'])['text']),
        lastAt = DateTime.tryParse(_text(_map(j['last'])['at']));

  final String? host, dir, zellij, tab;
  final bool running;
  final Doing doing;
  final DateTime? since;

  /// Another one each time that Claude stops. An older helper gives none.
  final String? turn;

  /// What kind of dialog is open, in Claude Code's words.
  final String? dialog;

  /// The last thing Claude said, and when.
  final String? last;
  final DateTime? lastAt;

  bool get working => running && doing == Doing.working;
}

/// Whether a project's questions file can be read.
enum FileStatus {
  ok('Questions file is fine'),
  missing('No questions file yet'),
  older('Questions file in an older layout'),
  problems('Questions file has mistakes');

  const FileStatus(this.label);
  final String label;

  static FileStatus of(Object? v) => FileStatus.values.firstWhere((s) => s.name == v, orElse: () => FileStatus.problems);
}

/// A message of the author's own that Claude has read.
class ReadMessage {
  ReadMessage(Map<String, dynamic> j)
      : id = _text(j['id']),
        note = _text(j['note']),
        read = DateTime.tryParse(_text(j['read']));

  final String id, note;
  final DateTime? read;
}

class Project {
  Project(Map<String, dynamic> j)
      : key = _text(j['key']),
        folder = _text(j['folder']),
        file = _text(j['file']),
        name = _text(j['name']),
        topic = _maybe(j['topic']),
        now = _maybe(j['now']),
        work = _maybe(j['work']),
        changed = j['changed'] is num ? DateTime.fromMillisecondsSinceEpoch((j['changed'] as num).toInt() * 1000) : null,
        status = FileStatus.of(j['status']),
        prompt = _maybe(j['prompt']),
        trouble = _maybe(j['trouble']),
        silent = j['silent'] == true,
        problems = _texts(j['problems']),
        asks = [for (final a in _maps(j['asks'])) (id: _text(a['id']), kind: _text(a['kind']), note: _text(a['note']), typed: a['typed'] == true)],
        message = _mapOrNull(j['message']) == null ? null : ReadMessage(_map(j['message'])),
        session = _mapOrNull(j['session']) == null ? null : SessionPlace(_map(j['session'])),
        questions = [for (final q in _maps(j['questions'])) Question(q)],
        recent = [for (final q in _maps(j['recent'])) Closed(q)];

  final String key, folder, file, name;
  final String? topic, now;

  /// How Claude says the work stands: "going on", "paused" or "finished".
  final String? work;
  final DateTime? changed;
  final FileStatus status;

  /// The standard prompt that fits its status, if any.
  final String? prompt;

  /// Why an answer or a prompt still waits on the machine.
  final String? trouble;

  /// Claude runs here, but the helper hasn't heard from it: it was open
  /// before the helper was there.
  final bool silent;
  final List<String> problems;

  /// Prompts and messages Claude hasn't received yet.
  final List<({String id, String kind, String note, bool typed})> asks;

  /// The author's last message that Claude has read.
  final ReadMessage? message;
  final SessionPlace? session;
  final List<Question> questions;
  final List<Closed> recent;

  /// Whether nothing goes on until the author does something. What Claude
  /// left running may be a server that never ends, or a daily look: when it
  /// says that the work is finished or paused, that counts.
  bool get stopped {
    final s = session;
    if (s == null || !s.running || s.turn == null) return false;
    return switch (s.doing) {
      Doing.idle || Doing.asking => true,
      Doing.background || Doing.later => work == 'finished' || work == 'paused',
      Doing.working || Doing.opened => false,
    };
  }
}

/// How things stand where Claude has stopped, in a few words.
String stoppedAs(Project p) => p.session?.doing == Doing.asking
    ? 'Waits in its session'
    : switch (p.work) {
        'finished' => 'Finished',
        'paused' => 'Paused',
        _ => 'Has stopped',
      };

class Overview {
  Overview(this.json)
      : host = _text(json['host']),
        projects = [for (final p in _maps(json['projects'])) Project(p)],
        elsewhere = _texts(json['elsewhere']),
        takesMessages = _texts(json['can']).contains('message'),
        renews = _texts(json['can']).contains('renew'),
        release = _maybe(json['release']);

  final Map<String, dynamic> json;
  final String host;
  final List<Project> projects;

  /// Whether its helper is new enough for messages.
  final bool takesMessages;

  /// Whether its helper can fetch a newer one itself.
  final bool renews;

  /// The app's release in which its helper changed last, if it says so.
  final String? release;

  /// Whether the helper there is older than the one of this app.
  late final bool outdated = _older(release, helperRelease);

  static bool _older(String? one, String other) {
    List<int> numbers(String v) => [for (final n in v.split('.')) int.tryParse(n) ?? 0];
    final a = numbers(one ?? '0'), b = numbers(other);
    for (var i = 0; i < b.length; i++) {
      final n = i < a.length ? a[i] : 0;
      if (n != b[i]) return n < b[i];
    }
    return false;
  }

  /// Folders where Claude runs, but that are in none of the projects.
  final List<String> elsewhere;
}

/// A folder on a machine, while choosing projects.
class RemoteFolder {
  RemoteFolder(Map<String, dynamic> j)
      : name = _text(j['name']),
        path = _text(j['path']),
        chosen = j['chosen'] == true,
        session = j['session'] == true,
        questions = j['questions'] == true,
        project = j['project'] == true;

  final String name, path;
  final bool chosen, session, questions, project;
}

class FolderList {
  FolderList(Map<String, dynamic> j)
      : path = _text(j['path']),
        parent = _maybe(j['parent']),
        chosen = j['chosen'] == true,
        more = j['more'] is num ? (j['more'] as num).toInt() : 0,
        folders = [for (final f in _maps(j['folders'])) RemoteFolder(f)];

  final String path;
  final String? parent;
  final bool chosen;
  final int more;
  final List<RemoteFolder> folders;
}

/// A standard prompt the author can send to a session.
class StandardPrompt {
  StandardPrompt(Map<String, dynamic> j)
      : kind = _text(j['kind']),
        title = _text(j['title']),
        line = _text(j['line']),
        text = _text(j['text']);

  final String kind, title, line, text;
}
