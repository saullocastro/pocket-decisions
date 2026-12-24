import 'dart:math';

import 'overview.dart';

/// A reply being written: the words, and which reply they belong to.
class Draft {
  const Draft(this.reply, this.note);

  final Reply? reply;
  final String note;

  Map<String, dynamic> toJson() => {'reply': reply?.name, 'note': note};
  factory Draft.fromJson(Map<String, dynamic> j) =>
      Draft(j['reply'] == null ? null : Reply.of(j['reply']), (j['note'] as String?) ?? '');
}

/// A prompt or message that the author takes back, until the machine is known
/// to have heard of it.
class TakenBack {
  const TakenBack({required this.machine, required this.project, required this.id, this.note = ''});

  final String machine, project, id;

  /// The words that go back into the box, unless Claude has read them.
  final String note;

  Map<String, dynamic> toJson() => {'machine': machine, 'project': project, 'id': id, 'note': note};
  factory TakenBack.fromJson(Map<String, dynamic> j) =>
      TakenBack(machine: '${j['machine']}', project: '${j['project']}', id: '${j['id']}', note: '${j['note'] ?? ''}');
}

/// Where something the author sent stands on its way to the machine.
enum PendingState {
  /// Saved on the phone, to be sent (again).
  waiting,

  /// The machine has it; kept until its next overview shows that.
  sent,

  /// The question was reworded first: to be looked at again.
  changed,

  /// The question was closed first.
  closed,
}

/// An answer, a standard prompt or a message, on its way to a machine. It is saved
/// before it is sent, and sending it twice does no harm: its id is the same.
class Pending {
  Pending({
    required this.id,
    required this.machine,
    required this.project,
    required this.at,
    this.question,
    this.title = '',
    this.wording = '',
    this.reply = Reply.custom,
    this.note = '',
    this.kind,
    this.state = PendingState.waiting,
    this.reason,
  });

  final String id, machine, project;
  final DateTime at;

  final String? question;
  final String title, wording, note;
  final Reply reply;

  /// For a standard prompt: which one. For a message: [message].
  final String? kind;

  /// The [kind] of a message in the author's own words, which are its [note].
  static const message = 'message';
  bool get isMessage => kind == message;

  PendingState state;

  /// Why the machine refused it for now.
  String? reason;

  static final _random = Random.secure();
  static String newId() =>
      [for (var i = 0; i < 16; i++) 'abcdefghijklmnopqrstuvwxyz0123456789'[_random.nextInt(36)]].join();

  Map<String, dynamic> get request {
    final at = '${this.at.toUtc().toIso8601String().substring(0, 19)}Z';
    return kind != null
        ? {'op': 'ask', 'project': project, 'id': id, 'kind': kind, 'at': at, if (isMessage) 'note': note}
        : {
            'op': 'answer', 'project': project, 'id': id, 'question': question, //
            'wording': wording, 'reply': reply.name, 'note': note, 'at': at,
          };
  }

  Map<String, dynamic> toJson() => {
        'id': id, 'machine': machine, 'project': project, 'at': at.toUtc().toIso8601String(), //
        'question': question, 'title': title, 'wording': wording, 'reply': reply.name, 'note': note,
        'kind': kind, 'state': state.name, 'reason': reason,
      };

  factory Pending.fromJson(Map<String, dynamic> j) => Pending(
        id: j['id'] as String,
        machine: j['machine'] as String,
        project: j['project'] as String,
        at: DateTime.parse(j['at'] as String),
        question: j['question'] as String?,
        title: (j['title'] as String?) ?? '',
        wording: (j['wording'] as String?) ?? '',
        reply: Reply.of(j['reply']),
        note: (j['note'] as String?) ?? '',
        kind: j['kind'] as String?,
        state: PendingState.values.firstWhere((s) => s.name == j['state'], orElse: () => PendingState.waiting),
        reason: j['reason'] as String?,
      );
}
