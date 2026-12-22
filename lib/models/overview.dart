/// What a machine's helper tells of its projects. All of it is read
/// tolerantly: it is made from files that a program wrote.
library;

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

/// Where a project's Claude session runs.
class SessionPlace {
  SessionPlace(Map<String, dynamic> j)
      : host = _maybe(j['host']),
        dir = _maybe(j['dir']),
        zellij = _maybe(j['zellij']),
        tab = _maybe(j['tab']),
        running = j['running'] == true,
        state = _maybe(j['state']),
        since = DateTime.tryParse(_text(j['since']));

  final String? host, dir, zellij, tab, state;
  final bool running;
  final DateTime? since;

  bool get working => running && state == 'working';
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

class Project {
  Project(Map<String, dynamic> j)
      : key = _text(j['key']),
        folder = _text(j['folder']),
        file = _text(j['file']),
        name = _text(j['name']),
        topic = _maybe(j['topic']),
        now = _maybe(j['now']),
        changed = j['changed'] is num ? DateTime.fromMillisecondsSinceEpoch((j['changed'] as num).toInt() * 1000) : null,
        status = FileStatus.of(j['status']),
        prompt = _maybe(j['prompt']),
        trouble = _maybe(j['trouble']),
        silent = j['silent'] == true,
        problems = _texts(j['problems']),
        asks = [for (final a in _maps(j['asks'])) (id: _text(a['id']), kind: _text(a['kind']), typed: a['typed'] == true)],
        session = _mapOrNull(j['session']) == null ? null : SessionPlace(_map(j['session'])),
        questions = [for (final q in _maps(j['questions'])) Question(q)],
        recent = [for (final q in _maps(j['recent'])) Closed(q)];

  final String key, folder, file, name;
  final String? topic, now;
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

  /// Prompts Claude hasn't received yet.
  final List<({String id, String kind, bool typed})> asks;
  final SessionPlace? session;
  final List<Question> questions;
  final List<Closed> recent;
}

class Overview {
  Overview(this.json)
      : host = _text(json['host']),
        projects = [for (final p in _maps(json['projects'])) Project(p)],
        elsewhere = _texts(json['elsewhere']);

  final Map<String, dynamic> json;
  final String host;
  final List<Project> projects;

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
