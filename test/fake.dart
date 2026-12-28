import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_decisions/main.dart';
import 'package:pocket_decisions/models/machine.dart';
import 'package:pocket_decisions/services/decisions.dart';
import 'package:pocket_decisions/services/link.dart';
import 'package:pocket_decisions/services/notices.dart';
import 'package:pocket_decisions/services/store.dart';
import 'package:pocket_decisions/version.dart';
import 'package:pocket_decisions/widgets/lock_gate.dart';

/// Made-up projects, in the helper's own words.
Map<String, dynamic> project(String key, String name, {List<Map<String, dynamic>> questions = const [], Map<String, dynamic> more = const {}}) => {
      'key': key, 'folder': '/home/ada/$key', 'file': '/home/ada/$key/QUESTION_TO_AUTHOR.md', 'name': name, //
      'status': 'ok', 'prompt': null, 'questions': questions, 'recent': <Object>[], 'problems': <Object>[], 'asks': <Object>[],
      'trouble': null, 'now': null, 'topic': null, 'changed': null,
      'session': {'host': 'node12', 'dir': '/home/ada/$key', 'zellij': 'studies', 'tab': name, 'running': true, 'state': 'idle', 'since': '2026-12-22T09:00:00Z'},
      ...more,
    };

Map<String, dynamic> question(String id, String title, {String needed = 'soon', Map<String, dynamic> more = const {}}) => {
      'id': id, 'title': title, 'text': 'Why it matters.', 'options': <String, String>{}, 'recommended': <String>[], //
      'recommendation': 'Yes, as it is simpler.', 'needed': needed, 'wording': 'w-$id', 'answer': null, ...more,
    };

Map<String, dynamic> archive() => question('Q12', 'Which sampling rate do we keep for the archive?', needed: 'blocking', more: {
      'meanwhile': 'the import goes on; only the archive step waits.',
      'text': 'The sensors record at 200 Hz. Everything at that rate needs **4 TB**, and we have\n1.5 TB. No analysis so far used '
          'anything above 40 Hz, see `rates.csv`.',
      'options': {
        'A': 'Keep 200 Hz and buy storage. About 300 euros, a week\'s delay.',
        'B': 'Keep 50 Hz. Fits, and covers every analysis so far. Cannot be undone.',
        'C': 'Keep 200 Hz for the last year and 50 Hz before that. Fits, more code.',
      },
      'recommended': ['C'],
      'recommendation': 'C, because it fits and the recent raw data stays available.',
    });

/// A session that has stopped, as a helper tells of it that takes messages.
Map<String, dynamic> stopped({String state = 'idle', String turn = 't1', String? said = 'All **30 files** are imported.\n\n- Next: `plots`', String since = '2026-12-22T09:00:00Z', String? dialog}) => {
      'host': 'node12', 'dir': '/home/ada/bridge', 'zellij': 'studies', 'tab': 'Bridge', 'running': true, 'state': state, 'since': since, //
      'turn': turn, 'asks': dialog, 'last': said == null ? null : {'text': said, 'at': since},
    };

/// Stands in for a machine: what it is asked, and what it says.
class FakeMachine implements Link {
  List<Map<String, dynamic>> projects = [];
  List<String> elsewhere = [];
  bool takesMessages = true, renews = true;
  String? release = helperRelease;
  final List<Map<String, dynamic>> asked = [];
  LinkError? error;

  /// While this is there, it says nothing, until the app hangs up.
  Completer<void>? hold;
  int hungUp = 0;

  /// The connections closed.
  int closed = 0;
  Map<String, dynamic>? Function(Map<String, dynamic>)? reply;

  @override
  Future<Map<String, dynamic>> request(Map<String, dynamic> request) async {
    asked.add(request);
    await hold?.future;
    if (error != null) throw error!;
    if (reply?.call(request) case final r?) return r;
    return switch (request['op']) {
      'list' => {'version': 1, 'host': 'node12', 'projects': projects, 'elsewhere': elsewhere, 'can': [if (takesMessages) 'message', if (renews) 'renew'], 'release': ?release},
      'answer' || 'ask' => {'version': 1, 'result': 'stored'},
      'cancel' => {'version': 1, 'result': 'cancelled'},
      'add' || 'remove' => {'version': 1, 'result': 'chosen'},
      'prompts' => {
          'version': 1,
          'layout': 'The layout of the file.',
          'prompts': [
            {'kind': 'start', 'title': 'Set up the questions file', 'line': 'Set up the questions file for Pocket Decisions.', 'text': 'Go through what you know of this project.'},
            {'kind': 'convert', 'title': 'Convert the questions file', 'line': 'Convert the questions file to the Pocket Decisions layout, and keep every open question.', 'text': 'Convert the file. Keep the meaning of every open question.'},
          ],
        },
      'browse' => {
          'version': 1, 'path': request['path'] ?? '/home/ada', 'parent': '/home', 'chosen': false, 'more': 0, //
          'folders': [
            {'name': 'bridge', 'path': '/home/ada/bridge', 'chosen': true, 'session': true, 'questions': true, 'project': true},
            {'name': 'data', 'path': '/home/ada/data', 'chosen': false, 'session': false, 'questions': false, 'project': false},
            {'name': 'paper', 'path': '/home/ada/paper', 'chosen': false, 'session': true, 'questions': false, 'project': true},
          ],
        },
      _ => {'version': 1, 'error': 'not a valid request'},
    };
  }

  @override
  void close() {
    closed++;
    if (hold == null || hold!.isCompleted) return;
    hungUp++;
    hold!.completeError(Stopped());
    hold = null;
  }
}

/// Stands in for the phone's notifications.
class FakeNotices implements Notices {
  final List<String> said = [];
  final List<bool> quiet = [];
  int cleared = 0;
  bool allows = true, there = false;

  /// Fails once.
  bool broken = false;

  /// Has it take as long as this.
  Completer<void>? hold;

  @override
  Future<bool> allowed() async => allows;
  @override
  Future<bool> permitted() async => allows;
  @override
  Future<bool> showing() async => there;
  @override
  Future<void> show(String title, String text, {required bool quiet}) async {
    if (broken) {
      broken = false;
      throw StateError('no');
    }
    there = true;
    said.add('$title|$text');
    this.quiet.add(quiet);
    await hold?.future;
  }

  @override
  Future<void> clear() async {
    there = false;
    cleared++;
  }
}

final lab = Machine(id: 'm1', label: 'Lab server', hostname: 'lab.example.org', username: 'ada');

/// Starts the app with [fake] as its machine.
Future<Decisions> start(WidgetTester tester, FakeMachine fake, {List<Machine>? machines, Map<String, String> saved = const {}, Size size = const Size(400, 850)}) async {
  tester.view.physicalSize = size * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  FlutterSecureStorage.setMockInitialValues({});
  await Store.eraseUnreadable(); // forgets the key of the test before
  FlutterSecureStorage.setMockInitialValues({...saved});
  await Store.saveMachines(machines ?? [lab]);
  LockGate.debugAsk ??= () async => true;
  await loadAppearance();
  addTearDown(() => LockGate.debugAsk = null);
  final decisions = Decisions(link: (_) => fake);
  addTearDown(decisions.dispose);
  await tester.pumpWidget(PocketDecisionsApp(key: UniqueKey(), decisions: decisions));
  await tester.pumpAndSettle();
  return decisions;
}

/// Ends the app before the test does, with its timers.
Future<void> end(WidgetTester tester, Decisions d) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(minutes: 1));
}
