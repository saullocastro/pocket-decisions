/// Two machines on a bad network, the app killed at any moment, questions
/// reworded and closed meanwhile, all at random: no answer may be lost, and
/// none shown as given that isn't.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_decisions/models/machine.dart';
import 'package:pocket_decisions/models/overview.dart';
import 'package:pocket_decisions/models/pending.dart';
import 'package:pocket_decisions/services/decisions.dart';
import 'package:pocket_decisions/services/link.dart';

import 'fake.dart' show project, question;

late Random random;
Future<void> lag([int most = 6]) => Future<void>.delayed(Duration(milliseconds: random.nextInt(most)));

class Disk {
  final Map<String, String> data = {};
  Future<void> last = Future.value();
}

/// The phone's storage as one run of the app has it: one step at a time, in
/// order. After the app was killed, nothing more happens.
class Memory extends FlutterSecureStoragePlatform {
  Memory(this.disk);
  final Disk disk;
  bool dead = false;

  Future<T> _do<T>(T Function() step) {
    final done = Completer<T>();
    disk.last = disk.last.then((_) async {
      await lag(4);
      if (!dead) done.complete(step());
    });
    return done.future;
  }

  @override
  Future<void> write({required String key, required String value, required Map<String, String> options}) =>
      _do(() => disk.data[key] = value);
  @override
  Future<String?> read({required String key, required Map<String, String> options}) => _do(() => disk.data[key]);
  @override
  Future<void> delete({required String key, required Map<String, String> options}) => _do(() => disk.data.remove(key));
  @override
  Future<bool> containsKey({required String key, required Map<String, String> options}) async => disk.data.containsKey(key);
  @override
  Future<void> deleteAll({required Map<String, String> options}) async => disk.data.clear();
  @override
  Future<Map<String, String>> readAll({required Map<String, String> options}) async => disk.data;
}

/// Does what the helper does.
class Helper {
  final Map<String, int> wording = {for (var i = 0; i < 4; i++) 'Q$i': 0};
  final Set<String> closed = {};
  final Set<String> ids = {};
  final Map<String, Map<String, dynamic>> newest = {};
  double loss = 0.25;

  Map<String, dynamic> handle(Map<String, dynamic> r) {
    if (r['op'] == 'list') {
      return {
        'version': 1, 'host': 'h', //
        'projects': [
          project('p', 'P', questions: [
            for (final e in wording.entries)
              if (!closed.contains(e.key))
                question(e.key, 'T', more: {
                  'wording': 'w${e.value}',
                  'answer': newest[e.key] == null
                      ? null
                      : {...newest[e.key]!, 'stands': newest[e.key]!['wording'] == 'w${e.value}' ? 'current' : 'changed'},
                }),
          ]),
        ],
      };
    }
    final q = r['question'] as String;
    String result() {
      if (ids.contains(r['id'])) return 'stored';
      if (closed.contains(q)) return 'closed';
      if (r['wording'] != 'w${wording[q]}') return 'changed';
      ids.add(r['id'] as String);
      newest[q] = r;
      return 'stored';
    }

    return {'version': 1, 'result': result()};
  }
}

class BadLink implements Link {
  BadLink(this.helper, this.memory);
  final Helper helper;
  final Memory memory;
  final _stop = Completer<Never>()..future.ignore();

  @override
  Future<Map<String, dynamic>> request(Map<String, dynamic> r) => Future.any([_request(r), _stop.future]);

  Future<Map<String, dynamic>> _request(Map<String, dynamic> r) async {
    await lag();
    if (memory.dead || _stop.isCompleted) return Completer<Map<String, dynamic>>().future;
    if (random.nextDouble() < helper.loss) throw LinkError('lost on the way there');
    if (random.nextDouble() < helper.loss / 5) return Completer<Map<String, dynamic>>().future; // until it is closed
    final reply = jsonDecode(jsonEncode(helper.handle(r))) as Map<String, dynamic>;
    await lag();
    if (random.nextDouble() < helper.loss) throw LinkError('lost on the way back');
    return reply;
  }

  @override
  void close() {
    if (!_stop.isCompleted) _stop.completeError(Stopped());
  }
}

/// What the author last answered to a question. While it is being saved, a
/// kill may leave the one before: null for none.
class Given {
  Given(Pending p, Given? before)
      : fine = [p.id],
        before = before == null ? [null] : [...before.fine, if (!before.saved) ...before.before];
  List<String?> fine;
  final List<String?> before;
  bool saved = false;
}

void main() {
  const seeds = int.fromEnvironment('STORMS', defaultValue: 25);
  test('nothing is lost in a storm', () async {
    for (var seed = 0; seed < seeds; seed++) {
      random = Random(seed);
      final disk = Disk(), helpers = {'m0': Helper(), 'm1': Helper()}, given = <String, Given>{}, log = <String>['seed $seed'];
      late Memory memory;
      late Decisions d;
      Future<void> boot() async {
        final mine = memory = Memory(disk);
        FlutterSecureStoragePlatform.instance = mine;
        d = Decisions(link: (m) => BadLink(helpers[m.id]!, mine));
        await d.load();
      }

      void check() {
        for (final e in d.projects) {
          for (final q in e.project.questions) {
            if (d.standing(e, q) == Standing.answered) {
              final key = '${e.machine.id}/${q.id}', p = d.pending(e, q.id);
              // Closed before it arrived: said so, until the next overview.
              if (p?.state == PendingState.closed) continue;
              final id = p?.id ?? q.answer!.id;
              expect(helpers[e.machine.id]!.ids, contains(id), reason: '$key is shown as answered: $log');
              expect(given[key]!.fine, contains(id), reason: '$key is shown with an older answer: $log');
            }
          }
        }
      }

      await boot();
      for (final id in helpers.keys) {
        await d.saveMachine(Machine(id: id, hostname: id, username: 'u'));
      }
      for (var step = 0; step < 40; step++) {
        final e = d.projects.isEmpty ? null : d.projects[random.nextInt(d.projects.length)];
        final helper = helpers.values.elementAt(random.nextInt(2)), some = 'Q${random.nextInt(4)}';
        switch (random.nextInt(12)) {
          case < 5 when e != null && e.project.questions.isNotEmpty:
            final q = e.project.questions[random.nextInt(e.project.questions.length)], key = '${e.machine.id}/${q.id}';
            final done = d.answer(e, q, Reply.custom, 'n$step');
            final g = given[key] = Given(d.outbox.last, given[key]);
            log.add('answer $key n$step');
            final saved = done.then((_) => g.saved = true);
            if (random.nextInt(3) > 0) await saved;
          case 5:
            helper.wording[some] = helper.wording[some]! + 1;
            log.add('reword $some');
          case 6 when random.nextInt(4) == 0:
            helper.closed.add(some);
            log.add('close $some');
          case 7:
            log.add('kill');
            memory.dead = true;
            d.dispose();
            for (final g in given.values.where((g) => !g.saved)) {
              g
                ..fine = [...g.fine, ...g.before]
                ..saved = true;
            }
            disk.last = Future.value();
            await boot();
          case 8:
            unawaited(d.syncAfresh());
            await lag(20);
          default:
            unawaited(d.syncAll());
            await lag(20);
        }
        check();
      }
      for (final h in helpers.values) {
        h.loss = 0;
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));
      await d.syncAfresh();
      await d.syncAll();
      check();
      for (final g in given.entries) {
        final [machine, question] = g.key.split('/');
        final kept = d.outbox.where((o) => o.machine == machine && o.question == question).firstOrNull;
        if (kept != null) {
          expect(kept.state, isIn([PendingState.changed, PendingState.closed]), reason: '${g.key}: $log');
        }
        expect(g.value.fine, anyOf(contains(null), contains(kept?.id), contains(helpers[machine]!.newest[question]?['id'])),
            reason: '${g.key} is lost: $log');
        // What the machine has is shown as answered.
        final e = d.projects.firstWhere((e) => e.machine.id == machine), helper = helpers[machine]!;
        final q = e.project.questions.where((q) => q.id == question).firstOrNull;
        if (kept == null && q != null && helper.newest[question]?['wording'] == 'w${helper.wording[question]}') {
          expect(d.standing(e, q), Standing.answered, reason: '${g.key}: $log');
        }
      }
      d.dispose();
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
