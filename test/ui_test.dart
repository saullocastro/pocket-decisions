import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_decisions/main.dart';
import 'package:pocket_decisions/models/machine.dart';
import 'package:pocket_decisions/models/overview.dart';
import 'package:pocket_decisions/models/pending.dart';
import 'package:pocket_decisions/screens/home_screen.dart';
import 'package:pocket_decisions/screens/machine_setup_screen.dart';
import 'package:pocket_decisions/screens/machines_screen.dart';
import 'package:pocket_decisions/screens/project_screen.dart';
import 'package:pocket_decisions/services/background.dart';
import 'package:pocket_decisions/services/decisions.dart';
import 'package:pocket_decisions/services/keys.dart';
import 'package:pocket_decisions/services/link.dart';
import 'package:pocket_decisions/services/notices.dart';
import 'package:pocket_decisions/services/store.dart';
import 'package:pocket_decisions/services/unreachable.dart';
import 'package:pocket_decisions/version.dart';
import 'package:pocket_decisions/widgets/lock_gate.dart';
import 'package:pocket_decisions/widgets/prose.dart';

import 'fake.dart';

void main() {
  late FakeMachine fake;

  setUp(() {
    fake = FakeMachine();
    fake.projects = [
      project('bridge', 'Bridge monitoring', questions: [
        archive(),
        question('Q13', 'What should it be called?', needed: 'whenever'),
      ]),
    ];
  });

  Iterable<Map<String, dynamic>> sent(String op) => fake.asked.where((r) => r['op'] == op);
  FilledButton send(WidgetTester t) => t.widget(find.ancestor(of: find.text('Send'), matching: find.bySubtype<FilledButton>()));
  String note(WidgetTester t) => t.widget<TextField>(find.byType(TextField)).controller!.text;

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> openQuestion(WidgetTester t, String title) async {
    await tap(t, find.text('Bridge monitoring'));
    await tap(t, find.text(title));
  }

  const title = 'Which sampling rate do we keep for the archive?';

  testWidgets('agreeing sends it, and goes on with the next question', (t) async {
    final d = await start(t, fake);
    expect(find.text('2 questions wait for you, 1 blocking.'), findsOneWidget);
    await openQuestion(t, title);
    await tap(t, find.text('Agree'));
    await tap(t, find.text('Send'));
    expect(sent('answer').single, allOf(containsPair('reply', 'agree'), containsPair('wording', 'w-Q12'), containsPair('question', 'Q12')));
    expect(find.text('What should it be called?'), findsOneWidget);
    await end(t, d);
  });

  testWidgets('an answer of one\'s own needs words', (t) async {
    final d = await start(t, fake);
    await openQuestion(t, title);
    await tap(t, find.text('My answer'));
    expect(send(t).onPressed, isNull);
    await t.enterText(find.byType(TextField), '  \n ');
    await t.pump();
    expect(send(t).onPressed, isNull);
    await t.enterText(find.byType(TextField), 'Ask the lab');
    await t.pump();
    await tap(t, find.text('Send'));
    expect(sent('answer').single, allOf(containsPair('reply', 'custom'), containsPair('note', 'Ask the lab')));
    await end(t, d);
  });

  testWidgets('tapping an option writes it down, and keeps what was added', (t) async {
    final d = await start(t, fake);
    await openQuestion(t, title);
    await tap(t, find.text('A'));
    expect(note(t), startsWith('Option A: Keep 200 Hz and buy'));
    // On a line of its own, or right behind it.
    for (final own in ['but only for 2025', 'Option Z: none']) {
      await t.enterText(find.byType(TextField), '${note(t).trim()}${own.startsWith('O') ? '\n' : ' '}$own');
      await tap(t, find.text('B'));
      expect(note(t), 'Option B: Keep 50 Hz. Fits, and covers every analysis so far. Cannot be undone.\n$own');
      await tap(t, find.text('B'));
      expect(note(t), endsWith('undone.\n$own'));
      await t.enterText(find.byType(TextField), '');
      await tap(t, find.text('A'));
    }
    await t.enterText(find.byType(TextField), 'x' * 5990);
    await tap(t, find.text('B'));
    expect(send(t).onPressed, isNull, reason: 'too long for the helper');
    await end(t, d);
  });

  testWidgets('a rewording is shown before it can be answered', (t) async {
    final d = await start(t, fake);
    await openQuestion(t, title);
    await tap(t, find.text('Explain more'));
    await t.enterText(find.byType(TextField), 'Which analysis?');
    fake.projects = [
      project('bridge', 'Bridge monitoring', questions: [archive()..addAll({'text': 'Now 3 TB.', 'wording': 'new'})]),
    ];
    await d.syncAll();
    await t.pumpAndSettle();
    expect(find.text('Now 3 TB.', findRichText: true), findsNothing, reason: 'the text does not change under the reader');
    await tap(t, find.text('Look at the new wording first'));
    expect(sent('answer'), isEmpty);
    await tap(t, find.text('Show the new wording'));
    expect(find.text('Now 3 TB.', findRichText: true), findsOneWidget);
    expect(note(t), 'Which analysis?');
    await tap(t, find.text('Send'));
    expect(sent('answer').single, containsPair('wording', 'new'));
    await end(t, d);
  });

  testWidgets('what was being written is kept when the question goes', (t) async {
    final d = await start(t, fake);
    await openQuestion(t, title);
    await tap(t, find.text('My answer'));
    await t.enterText(find.byType(TextField), 'A long thought');
    fake.projects = [project('bridge', 'Bridge monitoring')];
    await d.syncAll();
    await t.pumpAndSettle();
    expect(find.textContaining('A long thought'), findsOneWidget);
    await end(t, d);
  });

  testWidgets('what is said about an answer goes soon', (t) async {
    final d = await start(t, fake);
    await openQuestion(t, title);
    await tap(t, find.text('Agree'));
    await t.tap(find.text('Send'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('Saved Q12'), findsOneWidget);
    await t.pump(const Duration(seconds: 2));
    await t.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('Saved Q12'), findsNothing);
    await end(t, d);
  });

  testWidgets('a draft is there after a restart', (t) async {
    var d = await start(t, fake);
    await openQuestion(t, title);
    await tap(t, find.text('My answer'));
    await t.enterText(find.byType(TextField), 'Half a thought');
    await t.pump(const Duration(seconds: 1));
    final drafts = jsonEncode(await Store.drafts());
    await end(t, d);
    d = await start(t, fake, saved: {'drafts_v1': drafts});
    await openQuestion(t, title);
    expect(note(t), 'Half a thought');
    await end(t, d);
  });

  testWidgets('a draft stays with its reply', (t) async {
    for (final (label, name) in [('Explain more', 'explain'), ('Agree', 'agree')]) {
      fake.asked.clear();
      final d = await start(t, fake);
      await openQuestion(t, title);
      // Also when the reply is chosen after the words.
      await tap(t, find.text('My answer'));
      await t.enterText(find.byType(TextField), 'Which analysis?');
      await tap(t, find.text(label));
      await t.pageBack();
      await t.pumpAndSettle();
      await tap(t, find.text(title));
      expect(note(t), 'Which analysis?');
      await tap(t, find.text('Send'));
      expect(sent('answer').single, allOf(containsPair('reply', name), containsPair('note', 'Which analysis?')));
      await end(t, d);
    }
  });

  testWidgets('a changed answer is not lost by looking away', (t) async {
    fake.projects = [
      project('bridge', 'Bridge monitoring', questions: [
        archive()..['answer'] = {'id': 'a', 'reply': 'custom', 'note': 'OLD', 'at': '', 'stands': 'current', 'typed': true, 'delivered': false},
      ]),
    ];
    final d = await start(t, fake);
    Future<void> again() async {
      await t.pageBack();
      await t.pumpAndSettle();
      await tap(t, find.text(title));
    }

    await openQuestion(t, title);
    await tap(t, find.text('Change'));
    expect(note(t), 'OLD');
    await again();
    expect(find.text('Change'), findsOneWidget, reason: 'nothing was written');
    await tap(t, find.text('Change'));
    await t.enterText(find.byType(TextField), 'A long new answer');
    await again();
    expect(note(t), 'A long new answer');
    await t.enterText(find.byType(TextField), '');
    await d.syncAll();
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget, reason: 'to write something else');
    await tap(t, find.text('Keep it as it was'));
    expect(find.text('OLD'), findsOneWidget);
    await again();
    expect(find.text('OLD'), findsOneWidget);
    await end(t, d);
  });

  test('says why a machine cannot be reached, and no more than is known', () {
    String said(String message, [String? os, int code = 0]) =>
        unreachable(SocketException(message, osError: os == null ? null : OSError(os, code)), 'Lab server', 'lab.example.org', 2222);
    // As Dart and the system put them, on Linux, Android and iPhone.
    for (final text in [
      said('Connection timed out, host: lab.example.org, port: 2222'),
      said('Connection timed out', 'Connection timed out', 110),
      said('Connection failed', 'Operation timed out', 60),
    ]) {
      expect(text, startsWith('Lab server does not answer. It may be off, or out of reach from this network'));
      expect(text, isNot(contains('host:')));
    }
    expect(said("Failed host lookup: 'lab.example.org'", 'No address associated with hostname', 7), startsWith('The address lab.example.org was not found. Check its spelling'));
    expect(said('Connection refused', 'Connection refused', 111), allOf(startsWith('Lab server refused the connection.'), contains('port 2222')));
    for (final os in ['Network is unreachable', 'Network is down']) {
      expect(said('Connection failed', os, 101), startsWith('There is no way to Lab server from this phone now.'));
    }
    for (final os in ['No route to host', 'Host is down', 'Host is unreachable']) {
      expect(said('Connection failed', os, 113), startsWith('Lab server does not respond. It may be off or asleep'));
    }
    expect(said('Connection failed', 'Permission denied', 13), 'Could not reach Lab server (Permission denied).');
    expect(said('Something else'), 'Could not reach Lab server (Something else).');
  });

  testWidgets('what was fetched before is shown as old while the machine is away', (t) async {
    final d = await start(t, fake);
    final m = d.machines.first;
    expect(find.textContaining('as it was'), findsNothing);
    expect(find.textContaining('What is shown'), findsNothing);
    fake.error = LinkError('Lab server does not answer.');
    d.state(m.id).at = DateTime.now().subtract(const Duration(hours: 13));
    await d.syncAll();
    await t.pumpAndSettle();
    expect(find.text('Lab server does not answer. What is shown was fetched 13 h ago.'), findsOneWidget);
    expect(find.textContaining('Lab server · as it was 13 h ago: '), findsWidgets);
    await tap(t, find.text('Bridge monitoring'));
    expect(find.textContaining('Lab server · as it was 13 h ago: '), findsOneWidget);
    await tap(t, find.text('Write to Claude'));
    expect(find.textContaining('Lab server · as it was 13 h ago: '), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('Where it runs'));
    expect(find.textContaining('Lab server · as it was 13 h ago: '), findsNWidgets(2));
    Navigator.pop(t.element(find.text('Machine')));
    await t.pumpAndSettle();
    // Nothing fetched is shown on the setup page.
    unawaited(Navigator.push(t.element(find.byType(ProjectScreen)), MaterialPageRoute<void>(builder: (_) => MachineSetupScreen(machine: m))));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('Check the connection'), 200, scrollable: find.byType(Scrollable).last);
    expect(find.text('Lab server does not answer.'), findsOneWidget);
    expect(find.textContaining('What is shown'), findsNothing);
    await end(t, d);
  });

  testWidgets('that nothing waits is only known of machines that answer', (t) async {
    fake.projects = [project('bridge', 'Bridge monitoring')];
    final d = await start(t, fake);
    expect(find.text('Nothing waits for you.'), findsOneWidget);
    fake.error = LinkError('Lab server does not answer.');
    await d.syncAll();
    await t.pumpAndSettle();
    expect(find.text('Nothing waits for you, as far as is known.'), findsOneWidget);
    await end(t, d);
  });

  testWidgets('a machine that worked before is not simply sent to the setup', (t) async {
    final d = await start(t, fake);
    final m = d.machines.first;
    final hint = find.textContaining('its home folder may be away for the moment');
    for (final (error, says) in [(KeyRefused(m), "doesn't accept this phone's key"), (NoHelper(m), 'helper is not installed')]) {
      fake.error = error;
      await d.syncAll();
      await t.pumpAndSettle();
      expect(find.textContaining(says), findsOneWidget);
      expect(hint, findsOneWidget);
    }
    // Another account, which never worked.
    expect(find.textContaining('What is shown was fetched'), findsOneWidget);
    await d.saveMachine(Machine(id: m.id, label: m.label, hostname: m.hostname, port: m.port, username: 'other'));
    expect(d.state(m.id).old, isTrue);
    await t.pumpAndSettle();
    expect(find.textContaining('Lab server · as last known: '), findsWidgets);
    expect(find.textContaining('helper is not installed'), findsOneWidget);
    expect(hint, findsNothing);
    expect(find.textContaining('What is shown was fetched'), findsNothing);
    await end(t, d);
  });

  testWidgets('what another address said is not dated after a restart either', (t) async {
    final d = await start(t, fake);
    final m = d.machines.first;
    fake.error = LinkError('Lab server does not answer.');
    await d.saveMachine(Machine(id: m.id, label: m.label, hostname: 'elsewhere', port: m.port, username: m.username));
    await t.pumpAndSettle();
    final again = Decisions(link: (_) => fake);
    await again.load();
    expect(again.state(m.id).overview, isNotNull);
    expect(again.state(m.id).at, isNull);
    // At its own address it is.
    await d.saveMachine(m);
    await t.pumpAndSettle();
    final back = Decisions(link: (_) => fake);
    await back.load();
    expect(back.state(m.id).at, isNotNull);
    again.dispose();
    back.dispose();
    await end(t, d);
  });

  testWidgets('nor is what an older version saved, which kept no address', (t) async {
    final d = await start(t, fake);
    final m = d.machines.first;
    fake.error = LinkError('Lab server does not answer.');
    d.state(m.id).from = null;
    await d.saveMachine(Machine(id: m.id, label: 'Lab', hostname: m.hostname, port: m.port, username: m.username));
    expect(d.state(m.id).at, isNotNull, reason: 'only its name changed');
    d.state(m.id).from = null;
    await d.saveMachine(Machine(id: m.id, label: m.label, hostname: 'elsewhere', port: m.port, username: m.username));
    expect(d.state(m.id).at, isNull);
    await end(t, d);
  });

  testWidgets('that Claude stopped is only as far as is known of a machine that is away', (t) async {
    fake.projects = [project('bridge', 'Bridge monitoring', more: {'session': stopped()})];
    final d = await start(t, fake);
    expect(find.text('Claude has stopped in 1 project.'), findsOneWidget);
    fake.error = LinkError('Lab server does not answer.');
    await d.syncAll();
    await t.pumpAndSettle();
    expect(find.text('Claude has stopped in 1 project, as far as is known.'), findsOneWidget);
    await end(t, d);

    fake.error = null;
    fake.projects = [project('bridge', 'Bridge monitoring', questions: [question('Q1', 'Which?')], more: {'session': stopped()})];
    final both = await start(t, fake);
    fake.error = LinkError('Lab server does not answer.');
    await both.syncAll();
    await t.pumpAndSettle();
    expect(find.textContaining('1 question waits for you'), findsOneWidget);
    expect(find.textContaining('Claude has stopped in 1 project, as far as is known.'), findsOneWidget);
    await end(t, both);
  });

  testWidgets('the lock fits a small phone with the largest letters', (t) async {
    t.platformDispatcher.textScaleFactorTestValue = 3;
    addTearDown(t.platformDispatcher.clearAllTestValues);
    LockGate.debugAsk = () async => throw 'an error with a rather long explanation';
    final d = await start(t, fake, size: const Size(320, 480));
    expect(t.takeException(), isNull);
    expect(find.textContaining('rather long explanation'), findsOneWidget);
    // In sight, with nothing to scroll first.
    expect(t.getRect(find.byType(FilledButton)).bottom, lessThanOrEqualTo(480));
    LockGate.debugAsk = () async => true;
    await tap(t, find.text('Unlock'));
    expect(find.text('Unlock'), findsNothing);
    await end(t, d);
  });

  testWidgets('what was fetched long ago is old also before the machine was tried again', (t) async {
    fake.projects = [project('bridge', 'Bridge monitoring')];
    final d = await start(t, fake);
    final s = d.state(d.machines.first.id);
    s.at = DateTime.now().subtract(const Duration(minutes: 4));
    d.notifyListeners();
    await t.pumpAndSettle();
    expect(find.text('Nothing waits for you.'), findsOneWidget);
    expect(find.textContaining('as it was'), findsNothing);
    s.at = DateTime.now().subtract(const Duration(hours: 13));
    d.notifyListeners();
    await t.pumpAndSettle();
    expect(find.text('Nothing waits for you, as far as is known.'), findsOneWidget);
    expect(find.textContaining('as it was 13 h ago: '), findsOneWidget);
    s.at = DateTime.now().add(const Duration(hours: 5)); // the clock was set back
    expect(s.old, isTrue);
    // The same wherever the phone is now.
    expect((await Store.overview('m1'))!['at'], endsWith('Z'));
    await end(t, d);
  });

  testWidgets('says what it takes for an answer to be sent', (t) async {
    final d = await start(t, fake);
    final m = d.machines.first;
    fake.error = LinkError('Lab server does not answer.');
    await openQuestion(t, title);
    await tap(t, find.text('Agree'));
    await tap(t, find.text('Send'));
    await t.pageBack();
    await t.pumpAndSettle();
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.textContaining('It is sent when the app is open and reaches the machine.'), findsOneWidget);
    fake.error = NoHelper(m);
    await d.syncAll();
    await t.pumpAndSettle();
    expect(find.textContaining('It is sent once what is said above is settled.'), findsOneWidget);
    fake.error = KeyRefused(m)..before = true;
    await d.syncAll();
    await t.pumpAndSettle();
    expect(find.textContaining('It is sent once the key is let in: then tap "Try again".'), findsOneWidget);
    d.state(m.id).error = null; // under way
    d.notifyListeners();
    await t.pumpAndSettle();
    expect(find.textContaining('Keep the app open until it is sent.'), findsOneWidget);
    await end(t, d);
  });

  testWidgets('the list of machines says when each was reached, not what is shown', (t) async {
    final d = await start(t, fake);
    unawaited(Navigator.push(t.element(find.byType(HomeScreen)), MaterialPageRoute<void>(builder: (_) => const MachinesScreen())));
    await t.pumpAndSettle();
    expect(find.textContaining('checked just now'), findsOneWidget);
    fake.error = LinkError('Lab server does not answer.');
    d.state('m1').at = DateTime.now().subtract(const Duration(hours: 13));
    await d.syncAll();
    await t.pumpAndSettle();
    expect(find.textContaining('last reached 13 h ago'), findsOneWidget);
    expect(find.text('Lab server does not answer.'), findsOneWidget);
    await end(t, d);
  });

  testWidgets('without a connection the last questions stay, and an answer waits', (t) async {
    final d = await start(t, fake);
    fake.error = LinkError('Could not reach Lab server.')..before = true;
    await openQuestion(t, title);
    await tap(t, find.text('Agree'));
    await tap(t, find.text('Send'));
    await t.pageBack();
    await t.pumpAndSettle();
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.textContaining('1 thing you sent is still only on this phone. It is sent when the app is open and reaches the machine.'), findsOneWidget);
    expect(find.text('Not sent yet'), findsOneWidget);
    await tap(t, find.text('Bridge monitoring'));
    expect(find.textContaining('Saved on the phone, to be sent'), findsOneWidget);
    expect(find.textContaining('Could not reach Lab server.'), findsOneWidget);
    fake.error = null;
    await tap(t, find.text('Try again'));
    expect(sent('answer').toList(), hasLength(2));
    expect(sent('answer').map((a) => a['id']).toSet(), hasLength(1));
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.textContaining('only on this phone'), findsNothing);
    await end(t, d);
  });

  testWidgets('an answer that could not be saved is not taken for given', (t) async {
    final d = await start(t, fake);
    await openQuestion(t, title);
    await tap(t, find.text('Explain more'));
    await t.enterText(find.byType(TextField), 'Why?');
    _Odd.use().onWrite = _Odd.full;
    await tap(t, find.text('Send'));
    expect(find.textContaining('Could not save'), findsOneWidget);
    expect(note(t), 'Why?');
    expect(sent('answer'), isEmpty);
    expect(d.outbox, isEmpty);
    await end(t, d);
  });

  testWidgets('an answer that arrived counts, also before the next overview', (t) async {
    final d = await start(t, fake);
    fake.reply = (r) => r['op'] == 'list' ? throw LinkError('lost') : null;
    await openQuestion(t, title);
    await tap(t, find.text('Agree'));
    await tap(t, find.text('Send'));
    expect(sent('answer'), hasLength(1));
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.textContaining('Claude hasn\'t read it yet'), findsOneWidget);
    // Another computer now: it doesn't have it.
    fake.error = LinkError('away');
    await d.saveMachine(Machine(id: 'm1', hostname: 'other', username: 'ada'));
    expect((await Store.outbox()).single.state, PendingState.waiting);
    fake
      ..reply = null
      ..error = null
      ..asked.clear();
    await d.syncAll();
    await t.pumpAndSettle();
    expect(sent('answer'), hasLength(1));
    await end(t, d);
  });

  testWidgets('erases each thing that can\'t be read, and only that', (t) async {
    final all = ['machines_v1', 'outbox_v1', 'drafts_v1', 'names_v1', 'known_hosts_v1', 'key_v1', 'aside_v1', 'taken_back_v1', 'notify', 'notify_stops', 'told_v1'];
    for (final bad in all) {
      final erased = <String>[];
      _Odd.use()
        ..onRead = (key, options) async {
          if (key == bad && !erased.contains(key)) throw PlatformException(code: 'bad');
        }
        ..onDelete = (key) async => erased.add(key);
      await Store.eraseUnreadable();
      expect(erased, [bad]);
    }
  });

  testWidgets('erases a key that can\'t be read, or everything if need be', (t) async {
    for (final deletes in [true, false]) {
      fake.error = KeyUnreadable('bad');
      final d = await start(t, fake);
      final inner = FlutterSecureStoragePlatform.instance, odd = _Odd.use();
      var bad = true;
      odd
        ..onRead = (key, options) async {
          if (bad && options['resetOnError'] == 'true') {
            bad = false;
            await inner.deleteAll(options: options);
          }
          if (bad && (key == 'key_v1' || !deletes)) throw PlatformException(code: 'bad');
        }
        ..onDelete = (key) async {
          if (!deletes) throw PlatformException(code: 'bad');
          if (key == 'key_v1') bad = false;
        };
      fake.error = KeyRefused(lab);
      await tap(t, find.text('Erase it'));
      await tap(t, find.text('Erase'));
      expect(find.textContaining('Could not erase'), findsNothing);
      expect(await Store.key(), contains('PRIVATE KEY'));
      expect(await Store.machines(), deletes ? hasLength(1) : isEmpty);
      if (deletes) expect(find.text('Set up'), findsOneWidget);
      await end(t, d);
    }
  });

  testWidgets('the setup shows the new key once the old one is erased', (t) async {
    fake.error = KeyRefused(lab);
    final d = await start(t, fake);
    final odd = _Odd.use();
    var bad = true;
    odd
      ..onRead = (key, options) async {
        if (bad && key == 'key_v1') throw PlatformException(code: 'bad');
      }
      ..onDelete = (key) async {
        if (key == 'key_v1') bad = false;
      };
    await tap(t, find.text('Set up'));
    expect(find.text('…'), findsOneWidget);
    // It says so once, not at every change.
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('Could not make a key'), findsOneWidget);
    ScaffoldMessenger.of(t.element(find.text('…'))).removeCurrentSnackBar();
    await t.pumpAndSettle();
    fake.error = KeyUnreadable('bad');
    await d.sync(lab.id);
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('Could not make a key'), findsNothing);
    await t.pumpAndSettle();
    fake.error = KeyRefused(lab);
    final list = find.byType(Scrollable).last;
    await t.scrollUntilVisible(find.text('Erase it'), 200, scrollable: list);
    await tap(t, find.text('Erase it'));
    await tap(t, find.text('Erase'));
    final line = find.text(setupLine(publicLineFromPem(await Store.key())), skipOffstage: false);
    await t.scrollUntilVisible(line, -200, scrollable: list);
    expect(find.text('…'), findsNothing);
    expect(line, findsOneWidget);
    await end(t, d);
  });

  testWidgets('an answer sent while its machine is edited reaches the new one', (t) async {
    final d = await start(t, fake), e = d.projects.single;
    Future<void>? edited;
    _Odd.use().onWrite = (key) async {
      if (key != 'overview_m1' || edited != null) return;
      edited = d.saveMachine(Machine(id: 'm1', hostname: 'other', username: 'ada'));
      await Future<void>.delayed(const Duration(milliseconds: 5));
    };
    await d.answer(e, e.project.questions.first, Reply.agree, '');
    await t.pumpAndSettle(const Duration(milliseconds: 10));
    await edited;
    await t.pumpAndSettle();
    expect(sent('answer'), hasLength(2));
    expect(d.outbox, isEmpty);
    await end(t, d);
  });

  testWidgets('an answer to an earlier wording is no answer, whatever can be saved', (t) async {
    final d = await start(t, fake), e = d.projects.single;
    _Odd.use().onWrite = (key) async => key == 'overview_m1' ? await _Odd.full() : null;
    fake.reply = (r) {
      if (r['op'] != 'answer') return null;
      fake.projects = [
        project('bridge', 'Bridge monitoring', questions: [
          archive()..['answer'] = {'id': r['id'], 'reply': 'agree', 'note': '', 'at': '', 'stands': 'changed', 'typed': false, 'delivered': false},
        ]),
      ];
      return null;
    };
    await d.answer(e, e.project.questions.first, Reply.agree, '');
    await t.pumpAndSettle();
    expect(d.outbox.single.state, PendingState.sent);
    expect(d.waiting(d.projects.single), hasLength(1));
    await end(t, d);
  });

  testWidgets('says who made it', (t) async {
    final d = await start(t, fake);
    await tap(t, find.byTooltip('Settings'));
    await tap(t, find.text('About'));
    expect(find.text('Implementation by Claude (Anthropic). Conceptualisation and requirements definition by Saullo G. P. Castro.'), findsOneWidget);
    expect(find.textContaining('BSD 3-Clause'), findsOneWidget);
    expect(File('LICENSE').readAsStringSync(), startsWith('BSD 3-Clause'));
    expect(File('CITATION.cff').readAsStringSync(), contains('\nlicense: BSD-3-Clause\n'));
    double left(String text) => t.getTopLeft(find.textContaining(text)).dx;
    expect(left('Implementation by Claude'), left('BSD 3-Clause'));
    await end(t, d);
  });

  testWidgets('says so when sending takes long, and why it was refused', (t) async {
    final d = await start(t, fake);
    fake.hold = Completer();
    final e = d.projects.single;
    await d.answer(e, e.project.questions.first, Reply.agree, '');
    await t.pump(const Duration(seconds: 9));
    expect(find.textContaining('only on this phone'), findsNothing);
    await t.pump(const Duration(seconds: 2));
    expect(d.state('m1').busy, isTrue);
    expect(find.textContaining('1 thing you sent is still only on this phone'), findsOneWidget);
    fake.reply = (r) => r['op'] == 'answer' ? {'version': 1, 'error': 'No space left on the disk.'} : null;
    fake.hold!.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('only on this phone. No space left on the disk.'), findsOneWidget);
    await end(t, d);
  });

  testWidgets('what is taken back during a sync is not sent', (t) async {
    final d = await start(t, fake), e = d.projects.single;
    fake.error = LinkError('away');
    for (final q in e.project.questions) {
      await d.answer(e, q, Reply.agree, '');
    }
    await t.pump();
    fake
      ..error = null
      ..asked.clear()
      ..hold = Completer();
    final sync = d.syncAll();
    await t.pump();
    await d.discard(d.outbox.last);
    fake.hold!.complete();
    await sync;
    expect(sent('answer').map((a) => a['question']), ['Q12']);
    await end(t, d);
  });

  testWidgets('a machine that is edited is asked at its new address at once', (t) async {
    final d = await start(t, fake);
    fake.hold = Completer();
    unawaited(d.syncAll());
    await t.pump();
    fake.asked.clear();
    await d.saveMachine(Machine(id: 'm1', hostname: 'other', username: 'ada'));
    await t.pumpAndSettle();
    expect((d.state('m1').busy, fake.asked.length), (false, 1));
    fake.hold = Completer();
    unawaited(d.syncAll());
    await t.pump();
    await d.removeMachine(d.machines.single);
    expect(fake.hungUp, 2);
    await end(t, d);
  });

  testWidgets('a machine that refuses the key is left alone, but not for good', (t) async {
    final d = await start(t, fake);
    int tries() => sent('list').length;
    fake
      ..error = (KeyRefused(d.machines.single)..before = true)
      ..asked.clear();
    await t.pump(const Duration(minutes: 1));
    await t.pumpAndSettle();
    expect(tries(), 1);
    expect(find.textContaining('too often, so the app tries again only in about 1 h.'), findsOneWidget);
    // Neither with time, nor coming back, nor with something to send.
    for (var i = 0; i < 30; i++) {
      await t.pump(const Duration(minutes: 1));
    }
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused, AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await d.write(d.projects.single, 'Go on.');
    await t.pumpAndSettle();
    expect((tries(), sent('ask').length), (1, 0));
    for (var i = 0; i < 30; i++) {
      await t.pump(const Duration(minutes: 1));
    }
    expect(sent('ask'), hasLength(1), reason: 'after an hour');
    for (var i = 0; i < 5 * 60; i++) {
      await t.pump(const Duration(minutes: 1));
    }
    expect(sent('ask'), hasLength(1), reason: 'then after six');
    // Asked to, at once; and once it is let in, all is as before.
    fake.error = null;
    await tap(t, find.text('Try again'));
    expect((d.state('m1').error, d.outbox.length), (null, 0));
    final before = tries();
    await t.pump(const Duration(minutes: 1));
    expect(tries(), greaterThan(before));
    expect(await Store.refused(), isEmpty);
    await end(t, d);
  });

  testWidgets('a refusal counts once, however the app is used meanwhile', (t) async {
    final d = await start(t, fake);
    fake
      ..error = (KeyRefused(d.machines.single)..before = true)
      ..asked.clear()
      ..hold = Completer();
    // Something is written while the login is under way.
    unawaited(d.look());
    await t.pump();
    await d.write(d.projects.single, 'Go on.');
    fake.hold!.complete();
    await t.pumpAndSettle();
    expect((fake.asked.length, (await Store.refused())['m1']!.times), (1, 1));
    // The app is left and opened again during one that was asked for.
    fake.hold = Completer();
    unawaited(d.sync('m1'));
    await t.pump();
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused, AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pump();
    expect((fake.asked.length, fake.hungUp), (2, 0));
    fake.hold!.complete();
    await t.pumpAndSettle();
    expect((fake.asked.length, (await Store.refused())['m1']!.times), (2, 2));
    expect(find.textContaining('only in about 6 h.'), findsOneWidget);
    // Asked for during a login, it is made once more.
    fake.hold = Completer();
    final both = [d.sync('m1'), d.sync('m1')];
    fake.hold!.complete();
    await Future.wait(both);
    expect(fake.asked, hasLength(4));
    await t.pumpAndSettle();
    expect(find.textContaining('only in about 24 h.'), findsOneWidget);
    // Taking something back is no reason to log in.
    await d.dontSend(d.outbox.single);
    await d.write(d.projects.single, 'More.');
    await d.discard(d.outbox.single);
    await t.pumpAndSettle();
    expect(fake.asked, hasLength(4));
    // Not reached after that: it is still left alone, and says so.
    await d.write(d.projects.single, 'And more.');
    fake.error = LinkError('Lab server does not answer.')..before = true;
    await d.sync('m1');
    await t.pumpAndSettle();
    expect(find.textContaining('It refused this phone\'s key before'), findsOneWidget);
    expect(find.textContaining('only in about 24 h.'), findsOneWidget);
    expect(find.textContaining('then tap "Try again"'), findsOneWidget);
    await end(t, d);
  });

  testWidgets('what is said of a machine left alone keeps up with the time', (t) async {
    final d = await start(t, fake);
    fake.error = KeyRefused(d.machines.single)..before = true;
    await d.sync('m1');
    await t.pumpAndSettle();
    expect(find.textContaining('It worked just now'), findsOneWidget);
    expect(find.textContaining('only in about 1 h.'), findsOneWidget);
    d.state('m1').at = DateTime.now().subtract(const Duration(hours: 6));
    for (var i = 0; i < 30; i++) {
      await t.pump(const Duration(minutes: 1));
    }
    expect(find.textContaining('It worked 6 h ago'), findsOneWidget);
    expect(find.textContaining('only in about 30 min.'), findsOneWidget);
    await end(t, d);
  });

  testWidgets('let in for something else, what waits goes too', (t) async {
    final d = await start(t, fake);
    fake.error = KeyRefused(d.machines.single)..before = true;
    await d.write(d.projects.single, 'Go on.');
    await t.pumpAndSettle();
    fake
      ..error = null
      ..asked.clear();
    await d.open(d.machines.single).request({'op': 'browse'});
    await t.pumpAndSettle();
    expect(sent('ask'), hasLength(1));
    expect((d.state('m1').error, d.outbox.length, (await Store.refused()).length), (null, 0, 0));
    // Also if it wasn't reached often before.
    fake.error = LinkError('Lab server does not answer.')..before = true;
    for (var i = 0; i < 5; i++) {
      await d.sync('m1');
    }
    fake.error = KeyRefused(d.machines.single)..before = true;
    await d.sync('m1');
    fake
      ..error = null
      ..asked.clear();
    await d.open(d.machines.single).request({'op': 'browse'});
    await t.pumpAndSettle();
    expect(sent('list'), hasLength(1));
    // The same if only what was asked for failed.
    fake.error = KeyRefused(d.machines.single)..before = true;
    await d.sync('m1');
    fake.error = NoHelper(d.machines.single);
    await expectLater(d.open(d.machines.single).request({'op': 'browse'}), throwsA(isA<NoHelper>()));
    expect(await Store.refused(), isEmpty);
    // Refused there, the connection kept is no longer of use.
    fake.error = null;
    await d.sync('m1');
    final before = fake.closed;
    fake.error = KeyRefused(d.machines.single)..before = true;
    await expectLater(d.open(d.machines.single).request({'op': 'browse'}), throwsA(isA<KeyRefused>()));
    expect(fake.closed, before + 1);
    await end(t, d);
  });

  testWidgets('a connection older than the refusal does not end the waiting', (t) async {
    final d = await start(t, fake);
    for (final fails in [false, true]) {
      fake.error = null;
      final page = d.open(d.machines.single);
      await page.request({'op': 'browse'});
      fake.error = KeyRefused(d.machines.single)..before = true;
      await d.sync('m1');
      fake.asked.clear();
      for (var i = 0; i < 10; i++) {
        fake.error = fails ? NoHelper(d.machines.single) : null;
        await page.request({'op': 'browse'}).then((_) {}, onError: (_) {});
        fake.error = KeyRefused(d.machines.single)..before = true;
        await d.look();
      }
      expect(sent('list'), isEmpty);
      expect(await Store.refused(), hasLength(1));
      fake.error = null;
      await d.sync('m1');
    }
    await end(t, d);
  });

  testWidgets('a page that was refused itself does end the waiting once let in', (t) async {
    final d = await start(t, fake);
    final page = d.open(d.machines.single);
    await page.request({'op': 'browse'});
    fake.error = KeyRefused(d.machines.single)..before = true;
    await page.request({'op': 'browse'}).then((_) {}, onError: (_) {});
    expect(await Store.refused(), hasLength(1));
    fake
      ..error = null
      ..asked.clear();
    await page.request({'op': 'browse'});
    await t.pumpAndSettle();
    expect(await Store.refused(), isEmpty);
    expect(sent('list'), hasLength(1));
    await end(t, d);
  });

  testWidgets('what waits for two machines is not said to wait for one', (t) async {
    final a = Machine(id: 'm1', label: 'Lab server', hostname: 'lab', username: 'ada'), b = Machine(id: 'm2', label: 'Office', hostname: 'office', username: 'ada');
    final d = await start(t, fake, machines: [a, b]);
    fake.error = KeyRefused(a)..before = true;
    await d.sync('m1');
    fake.error = LinkError('Office does not answer.')..before = true;
    await d.sync('m2');
    for (final e in d.projects) {
      await d.write(e, 'Go on.');
    }
    await t.pump(const Duration(seconds: 11));
    await t.pumpAndSettle();
    expect(find.textContaining('once the key is let in'), findsNothing);
    expect(find.textContaining('They are sent once what is said above is settled.'), findsOneWidget);
    // Nor when both can't be reached now, and one refused before.
    await d.sync('m1');
    await t.pumpAndSettle();
    expect(find.textContaining('They are sent once what is said above is settled.'), findsOneWidget);
    await end(t, d);
  });

  testWidgets('pulling down on a project asks its own machine only', (t) async {
    final other = Machine(id: 'm2', label: 'Office', hostname: 'office.example.org', username: 'ada');
    final d = await start(t, fake, machines: [Machine(id: 'm1', hostname: 'lab', username: 'ada'), other]);
    await tap(t, find.text('Bridge monitoring').first);
    fake.asked.clear();
    await t.fling(find.byType(ListView).last, const Offset(0, 400), 1000);
    await t.pumpAndSettle();
    expect(fake.asked, hasLength(1));
    await end(t, d);
  });

  testWidgets('pulling down asks over a new connection', (t) async {
    final d = await start(t, fake);
    final before = fake.closed;
    await d.syncAfresh(const Duration(seconds: 5));
    expect(fake.closed, before + 1);
    // A glance at the notifications is no reason for one.
    await d.syncAfresh(const Duration(seconds: 5), false);
    expect(fake.closed, before + 1);
    await end(t, d);
  });

  testWidgets('the connection is kept while the app is on screen, and no longer', (t) async {
    final d = await start(t, fake);
    final before = fake.closed;
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(minutes: 1));
    }
    expect(fake.closed, before);
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    expect(fake.closed, before + 1);
    await d.look();
    expect(fake.closed, before + 2);
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pumpAndSettle();
    await end(t, d);
  });

  testWidgets('a machine that does not answer is tried less and less often', (t) async {
    final d = await start(t, fake);
    fake
      ..error = (LinkError('Lab server does not answer.')..before = true)
      ..asked.clear();
    final at = <int>[];
    for (var i = 1; i <= 50; i++) {
      final n = fake.asked.length;
      await t.pump(const Duration(minutes: 1));
      if (fake.asked.length > n) at.add(i);
    }
    expect(at, [1, 2, 4, 9, 19, 34, 49]);
    // Back in the app, perhaps on another network: at once.
    final n = fake.asked.length;
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused, AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pumpAndSettle();
    expect(fake.asked, hasLength(n + 1));
    // And with something to send.
    await d.write(d.projects.single, 'Go on.');
    await t.pumpAndSettle();
    expect(sent('ask'), hasLength(1));
    await end(t, d);
  });

  testWidgets('only a real absence starts a sync over', (t) async {
    final d = await start(t, fake);
    void go(List<AppLifecycleState> states) => states.forEach(t.binding.handleAppLifecycleStateChanged);
    fake.hold = Completer();
    unawaited(d.syncAll());
    await t.pump(const Duration(seconds: 1));
    go([AppLifecycleState.inactive, AppLifecycleState.resumed]);
    expect(fake.hungUp, 0);
    go([AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
    go([AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
    expect(fake.hungUp, 1);
    await t.pumpAndSettle();
    await end(t, d);
  });

  testWidgets('what is being written stays when an answer turns up', (t) async {
    final d = await start(t, fake);
    await openQuestion(t, title);
    await tap(t, find.text('My answer'));
    await t.enterText(find.byType(TextField), 'A long new answer');
    fake.projects = [
      project('bridge', 'Bridge monitoring', questions: [
        archive()..['answer'] = {'id': 'a', 'reply': 'custom', 'note': 'OLD', 'at': '', 'stands': 'current', 'typed': true, 'delivered': false},
      ]),
    ];
    await d.syncAll();
    await t.pumpAndSettle();
    expect(find.text('Changing your answer'), findsOneWidget);
    expect(note(t), 'A long new answer');
    await tap(t, find.text('Keep it as it was'));
    expect(find.text('OLD'), findsOneWidget);
    await end(t, d);
  });

  testWidgets('of two answers at once, only the one that failed is taken back', (t) async {
    final d = await start(t, fake), e = d.projects.single;
    fake.error = LinkError('away');
    var refused = false;
    _Odd.use().onWrite = (_) async {
      if (refused) return;
      refused = true;
      await _Odd.full();
    };
    final first = d.answer(e, e.project.questions[0], Reply.agree, ''), second = d.answer(e, e.project.questions[1], Reply.agree, '');
    await expectLater(first, throwsA(anything));
    await second;
    await t.pump();
    expect(d.outbox.map((p) => p.question), ['Q13']);
    expect((await Store.outbox()).map((p) => p.question), ['Q13']);
    await end(t, d);
  });

  testWidgets('what could not be read is not overwritten', (t) async {
    final machines = jsonEncode([lab.toJson()]);
    final d = await start(t, fake, saved: {'outbox_v1': 'broken', 'drafts_v1': '{"m1/bridge/Q12":{"reply":"agree","note":"n"}}'});
    expect(find.text('Could not read what is saved on this phone'), findsOneWidget);
    expect(find.byTooltip('Machines'), findsNothing);
    await expectLater(d.saveMachine(Machine(id: 'm2', hostname: 'b', username: 'u')), throwsStateError);
    await expectLater(d.removeMachine(lab), throwsStateError);
    await d.saveDrafts();
    expect(jsonEncode([for (final m in await Store.machines()) m.toJson()]), machines);
    await expectLater(Store.outbox(), throwsFormatException);
    expect((await Store.drafts()).values.single.note, 'n');
    await tap(t, find.text('Erase what can\'t be read'));
    await tap(t, find.text('Cancel'));
    expect(d.loaded, isFalse);
    await tap(t, find.text('Erase what can\'t be read'));
    await tap(t, find.text('Erase'));
    expect(find.text('Bridge monitoring'), findsOneWidget);
    expect(d.outbox, isEmpty);
    expect((await Store.drafts()).values.single.note, 'n');
    await end(t, d);
  });

  testWidgets('a file with a mistake does not make questions look closed', (t) async {
    final d = await start(t, fake);
    fake.reply = (r) => r['op'] == 'answer' ? {'version': 1, 'error': 'Mend the file first.'} : null;
    await openQuestion(t, title);
    await tap(t, find.text('My answer'));
    await t.enterText(find.byType(TextField), 'Ask the lab');
    await t.pump();
    await tap(t, find.text('Send'));
    await tap(t, find.text('My answer'));
    fake.projects = [project('bridge', 'Bridge monitoring', more: {
      'status': 'problems', 'prompt': 'mend', 'problems': ['a code block is not closed'], //
      'recent': [
        for (final (q, how) in [('Q12', 'explained'), ('Q13', 'asked-again')])
          {'question': q, 'title': 'T', 'reply': 'explain', 'note': '', 'how': how, 'what': ''},
      ],
    })];
    await d.syncAll();
    await t.pumpAndSettle();
    expect(find.text('Q13 can\'t be read at the moment'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.textContaining('was closed before'), findsNothing);
    expect(find.textContaining('Your answer to Q12'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('Nothing waits for you in the files that can be read.'), findsOneWidget);
    await end(t, d);
  });

  testWidgets('Send stays in sight above the keyboard', (t) async {
    for (final (size, keyboard) in [(const Size(375, 667), 260.0), (const Size(667, 375), 200.0), (const Size(667, 375), 260.0)]) {
      final d = await start(t, fake, size: size);
      await openQuestion(t, title);
      await tap(t, find.text('My answer'));
      t.view.viewInsets = FakeViewPadding(bottom: keyboard * 2);
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'One\ntwo\nthree\nfour\nfive\nsix');
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('Send').hitTestable(), findsOneWidget, reason: '$size');
      expect(t.getBottomLeft(find.text('Send')).dy, lessThan(size.height - keyboard));
      t.view.resetViewInsets();
      await end(t, d);
    }
  });

  testWidgets('prompts that make no sense', (t) async {
    fake.reply = (r) => r['op'] == 'prompts' ? {'version': 1, 'prompts': [1, 2]} : null;
    fake.projects = [project('paper', 'Paper', more: {'status': 'older', 'prompt': 'convert'})];
    final d = await start(t, fake);
    await tap(t, find.text('Paper'));
    await tap(t, find.text('Ask Claude to convert it'));
    expect(find.textContaining('gave no proper answer'), findsOneWidget);
    await end(t, d);
  });

  testWidgets('the prompt that fits is offered, shown and sent', (t) async {
    fake.projects = [project('paper', 'Paper', more: {'status': 'older', 'prompt': 'convert'})];
    final d = await start(t, fake);
    expect(find.text('Questions file in an older layout'), findsOneWidget);
    await tap(t, find.text('Paper'));
    await tap(t, find.text('Ask Claude to convert it'));
    expect(find.text('Convert the file. Keep the meaning of every open question.'), findsOneWidget);
    await tap(t, find.text('Send'));
    expect(sent('ask').single, containsPair('kind', 'convert'));
    await end(t, d);
  });

  testWidgets('a project has the name the author gives it', (t) async {
    final d = await start(t, fake);
    Future<void> rename(String name) async {
      await t.enterText(find.byType(TextField), name);
      await tap(t, find.text('Save'));
    }

    await tap(t, find.text('Bridge monitoring'));
    await tap(t, find.byType(PopupMenuButton<VoidCallback>));
    await tap(t, find.text('Rename'));
    await rename(' My bridge ');
    expect(find.widgetWithText(AppBar, 'My bridge'), findsOneWidget);
    await tap(t, find.text(title));
    expect(find.text('Q12 · My bridge'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('Where it runs'));
    expect(find.text('My bridge'), findsNWidgets(2));
    await end(t, d);
    // It is kept, and the machine isn't asked for anything.
    expect(fake.asked.map((r) => r['op']).toSet(), {'list'});
    final again = Decisions(link: (_) => fake);
    await again.load();
    expect(again.nameOf(again.projects.single), 'My bridge');
    await again.rename('m1', '/home/ada/bridge', ' ');
    expect(again.nameOf(again.projects.single), 'Bridge monitoring');
    // One that can't be kept isn't shown as if it were.
    final odd = _Odd.use()..onWrite = _Odd.full;
    await expectLater(again.rename('m1', '/home/ada/bridge', 'Lost'), throwsA(isA<PlatformException>()));
    expect(again.nameOf(again.projects.single), 'Bridge monitoring');
    odd.onWrite = null;
    await again.rename('m1', '/home/ada/bridge', 'Other');
    await again.removeMachine(lab);
    expect(await Store.names(), isEmpty);
    again.dispose();
  });

  testWidgets('a chosen folder can be named while choosing', (t) async {
    final d = await start(t, fake);
    await tap(t, find.byTooltip('Add a project'));
    expect(find.byTooltip('Rename'), findsOneWidget);
    await tap(t, find.byTooltip('Rename'));
    expect(t.widget<TextField>(find.byType(TextField)).decoration!.hintText, 'Bridge monitoring');
    await t.enterText(find.byType(TextField), 'My bridge');
    await tap(t, find.text('Save'));
    expect(find.textContaining('My bridge · Claude runs here'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('My bridge: data'), findsNothing);
    expect(find.text('My bridge'), findsOneWidget);
    await end(t, d);
  });

  testWidgets('a long name leaves room for the folders', (t) async {
    fake.reply = (r) => r['op'] == 'browse'
        ? {
            'version': 1, 'path': '/home/ada/bridge', 'parent': '/home/ada', 'chosen': true, 'more': 0, //
            'folders': [
              {'name': 'data', 'path': '/home/ada/bridge/data', 'chosen': false, 'session': false, 'questions': false, 'project': false},
            ],
          }
        : null;
    t.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final d = await start(t, fake, size: const Size(360, 640));
    await d.rename('m1', '/home/ada/bridge', 'The monitoring of the bridge over the river near the village');
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('Add a project'));
    expect(find.text('data').hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
    await end(t, d);
  });

  group('new questions', () {
    late FakeNotices phone;
    late List<bool> scheduled;

    setUp(() {
      Notices.phone = phone = FakeNotices();
      scheduled = [];
      Background.debugPossible = true;
      Background.debugSchedule = (on) async => scheduled.add(on);
      addTearDown(() {
        Turns.appEnds();
        Background.debugPossible = null;
        Background.debugSchedule = null;
      });
    });

    /// The app answers in the time of the test, the one who asks in ours.
    Future<void> androidLooks(WidgetTester t) async {
      var over = false;
      await t.runAsync(() async {
        unawaited(BackgroundCheck(() => throw StateError('the app is there')).run().then((_) => over = true));
      });
      for (var i = 0; i < 100 && !over; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await t.pump();
      }
      expect(over, isTrue);
    }

    testWidgets('are told of if the author wants it', (t) async {
      final d = await start(t, fake);
      expect(scheduled, isEmpty);
      await tap(t, find.byTooltip('Settings'));
      phone.allows = false;
      await tap(t, find.text('All'));
      expect(find.textContaining('First allow notifications'), findsOneWidget);
      expect((scheduled.length, await Store.notifyAbout()), (0, NotifyAbout.nothing));
      phone.allows = true;
      await tap(t, find.text('All'));
      expect((scheduled.last, await Store.notifyAbout()), (true, NotifyAbout.all));
      expect((await Store.told()).seen, hasLength(2)); // those of now
      await tap(t, find.text('Blocking'));
      expect(await Store.notifyAbout(), NotifyAbout.blocking);
      phone.allows = false; // no matter for turning it off
      await tap(t, find.text('Off'));
      expect((scheduled.last, await Store.notifyAbout(), phone.cleared), (false, NotifyAbout.nothing, 1));
      expect((await Store.told()).seen, isEmpty);
      await end(t, d);
    });

    testWidgets('are looked for again after each start, also if only stops are wanted', (t) async {
      for (final (saved, wanted) in [(<String, String>{}, <bool>[]), ({'notify_stops': 'on'}, [true]), ({'notify': 'all'}, [true])]) {
        scheduled.clear();
        final d = await start(t, fake, saved: saved);
        expect(scheduled, wanted, reason: '$saved');
        await end(t, d);
        Turns.appEnds();
      }
    });

    testWidgets('and sessions that stop, are told of if the author wants it', (t) async {
      fake.projects.single['session'] = stopped();
      final d = await start(t, fake);
      await tap(t, find.byTooltip('Settings'));
      phone.allows = false;
      await tap(t, find.text('Also when Claude stops'));
      expect(find.textContaining('First allow notifications'), findsOneWidget);
      expect(await Store.notifyStops(), isFalse);
      phone.allows = true;
      await tap(t, find.text('Also when Claude stops'));
      expect((scheduled.last, await Store.notifyStops(), await Store.notifyAbout()), (true, true, NotifyAbout.nothing));
      expect((await Store.told()).seen, contains('m1/bridge/turn/t1'));
      await tap(t, find.text('Blocking'));
      await tap(t, find.text('Off'));
      expect((scheduled.last, phone.cleared), (true, 0)); // still for the other
      await tap(t, find.text('Also when Claude stops'));
      expect((scheduled.last, await Store.notifyStops(), phone.cleared), (false, false, 1));
      await end(t, d);
    });

    testWidgets('say when the phone does not let them be shown', (t) async {
      final d = await start(t, fake, saved: {'notify': 'all'});
      final kept = find.textContaining('let this app show');
      await tap(t, find.byTooltip('Settings'));
      expect(kept, findsNothing);
      phone.allows = false; // in the phone's settings
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      await t.pumpAndSettle();
      expect(kept, findsOneWidget);
      await tap(t, find.text('Allow'));
      expect(find.textContaining('First allow notifications'), findsOneWidget);
      phone.allows = true;
      await tap(t, find.text('Allow'));
      expect(kept, findsNothing);
      await end(t, d);
    });

    testWidgets('are not told of when the app shows them', (t) async {
      final d = await start(t, fake, saved: {'notify': 'all'});
      expect(scheduled, [true]);
      expect((await Store.told()).seen, hasLength(2));
      final p = fake.projects.single;
      p['questions'] = [...p['questions'] as List, question('Q14', 'And this?')];
      await d.syncAll();
      await t.pumpAndSettle();
      expect((await Store.told()).seen, hasLength(3));
      expect(phone.said, isEmpty);
      await end(t, d);
    });

    testWidgets('are told of while the app is out of sight', (t) async {
      final d = await start(t, fake, saved: {'notify': 'all'});
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      final p = fake.projects.single;
      p['questions'] = [...p['questions'] as List, question('Q14', 'And this?')];
      await androidLooks(t);
      expect(phone.said, ['1 question waits for you|Bridge monitoring: 1']);
      for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      await t.pumpAndSettle();
      expect(phone.cleared, 1);
      await end(t, d);
    });

    testWidgets('behind the lock are not seen', (t) async {
      LockGate.debugAsk = () async => false;
      final d = await start(t, fake, saved: {'notify': 'all'});
      expect((await Store.told()).seen, isEmpty);
      await androidLooks(t);
      expect(phone.said, hasLength(1));
      LockGate.debugAsk = () async => true;
      await tap(t, find.text('Unlock'));
      expect(phone.cleared, 1);
      await end(t, d);
    });

    testWidgets('are not seen on coming back before the lock is opened', (t) async {
      final d = await start(t, fake, saved: {'notify': 'all'});
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      final p = fake.projects.single;
      p['questions'] = [...p['questions'] as List, question('Q14', 'And this?')];
      await androidLooks(t);
      expect(phone.said, hasLength(1));
      await t.pump(const Duration(minutes: 5));
      LockGate.debugAsk = () async => false;
      for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      await t.pumpAndSettle();
      expect(find.text('Unlock'), findsOneWidget);
      expect((phone.cleared, (await Store.told()).seen.length), (0, 2));
      LockGate.debugAsk = () async => true;
      await tap(t, find.text('Unlock'));
      expect((phone.cleared, (await Store.told()).seen.length), (1, 3));
      await end(t, d);
    });

    testWidgets('are no setting where the phone can not look for them', (t) async {
      Background.debugPossible = false;
      final d = await start(t, fake, saved: {'notify': 'all'});
      expect(scheduled, isEmpty);
      await tap(t, find.byTooltip('Settings'));
      expect(find.text('Notify me of new questions'), findsNothing);
      await end(t, d);
    });
  });

  testWidgets('says that Claude runs, but was not heard from', (t) async {
    fake.projects = [project('bridge', 'Bridge monitoring', more: {'session': null, 'silent': true, 'trouble': 'the helper says it too'})];
    fake.elsewhere = ['/home/ada/study'];
    final d = await start(t, fake);
    await tap(t, find.text('Bridge monitoring'));
    expect(find.textContaining('Type any message in it'), findsOneWidget);
    expect(find.textContaining('not heard from yet'), findsOneWidget);
    expect(find.textContaining('the helper says it too'), findsNothing);
    expect(find.textContaining('/home/ada/study'), findsNothing);
    await end(t, d);
  });

  testWidgets('says where else Claude runs, and adds it', (t) async {
    final gone = project('bridge', 'Bridge monitoring', more: {'session': null});
    fake
      ..projects = [gone]
      ..elsewhere = ['/home/ada/study'];
    final d = await start(t, fake);
    await tap(t, find.text('Bridge monitoring'));
    expect(find.textContaining('/home/ada/study'), findsOneWidget);
    fake.elsewhere = [];
    await tap(t, find.text('Add study'));
    expect(sent('add').single, containsPair('path', '/home/ada/study'));
    expect(find.textContaining('/home/ada/study'), findsNothing);
    // Nothing of it where a session is known.
    fake
      ..projects = [project('bridge', 'Bridge monitoring')]
      ..elsewhere = ['/home/ada/study'];
    await d.syncAll();
    await t.pumpAndSettle();
    expect(find.textContaining('/home/ada/study'), findsNothing);
    // Nor in a folder further on.
    await t.pageBack();
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('Add a project'));
    expect(find.text('/home/ada/study'), findsOneWidget);
    await tap(t, find.text('Add'));
    expect(sent('add').last, containsPair('path', '/home/ada/study'));
    await tap(t, find.text('paper'));
    expect(find.text('/home/ada/study'), findsNothing);
    await end(t, d);
  });

  testWidgets('folders are browsed and chosen', (t) async {
    final d = await start(t, fake);
    await tap(t, find.byTooltip('Add a project'));
    await tap(t, find.text('paper'));
    expect(sent('browse').last, containsPair('path', '/home/ada/paper'));
    await tap(t, find.byType(Checkbox).last);
    expect(sent('add').single, containsPair('path', '/home/ada/paper'));
    await tap(t, find.byType(Checkbox).first);
    expect(sent('remove').single, containsPair('path', '/home/ada/bridge'));
    await end(t, d);
  });

  group('where Claude has stopped', () {
    List<String> order(WidgetTester t) {
      final names = ['Alpha', 'Beta', 'Gamma'];
      return names..sort((a, b) => t.getTopLeft(find.text(a)).dy.compareTo(t.getTopLeft(find.text(b)).dy));
    }

    testWidgets('is shown first, until the author leaves it', (t) async {
      fake.projects = [
        project('a', 'Alpha', questions: [question('Q1', 'Which?', needed: 'blocking')], more: {'session': stopped(state: 'working')}),
        project('b', 'Beta', more: {'session': stopped(state: 'background')}),
        project('c', 'Gamma', more: {'session': stopped(), 'work': 'finished', 'now': 'Importing'}),
      ];
      final d = await start(t, fake);
      expect(order(t), ['Gamma', 'Alpha', 'Beta']);
      expect(find.text('Nothing waits'), findsOneWidget); // in Beta only
      expect(find.text('1 question waits for you, 1 blocking. Claude has stopped in 1 project.'), findsOneWidget);
      expect(find.text('Finished'), findsOneWidget);
      expect(find.textContaining('All 30 files are imported. - Next: plots'), findsOneWidget);
      expect(find.text('Importing'), findsNothing);
      expect(find.textContaining('Claude is working'), findsOneWidget);
      expect(find.textContaining('waits for a background job'), findsOneWidget);
      expect(find.textContaining('Claude has stopped · '), findsOneWidget);
      await tap(t, find.text('Gamma'));
      expect(find.textContaining('says the work is finished'), findsOneWidget);
      expect(find.textContaining('plots', findRichText: true), findsOneWidget);
      await tap(t, find.text('Leave it for now'));
      expect(find.textContaining('You left this for now'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(order(t), ['Alpha', 'Beta', 'Gamma']);
      expect(find.text('Finished'), findsNothing);
      expect(find.text('Importing'), findsOneWidget);
      expect(await Store.aside(), {'m1/c': 't1'});
      // Also after a restart, but not once Claude has done more.
      final again = Decisions(link: (_) => fake);
      await again.load();
      expect(again.projects.map(again.yourTurn), everyElement(isFalse));
      again.dispose();
      fake.projects.last['session'] = stopped(turn: 't2');
      await d.syncAll();
      await t.pumpAndSettle();
      expect(order(t), ['Gamma', 'Alpha', 'Beta']);
      await tap(t, find.text('Gamma'));
      await tap(t, find.text('Leave it for now'));
      await tap(t, find.text('Bring it back'));
      expect(d.yourTurn(d.find('m1', 'c')!), isTrue);
      await d.setAside(d.find('m1', 'c')!, true);
      expect(await Store.aside(), {'m1/c': 't2'});
      await d.removeMachine(d.machines.single);
      expect(await Store.aside(), isEmpty);
      await end(t, d);
    });

    testWidgets('leaving it is taken back if it can not be saved', (t) async {
      fake.projects = [project('c', 'Gamma', more: {'session': stopped()})];
      final d = await start(t, fake);
      await tap(t, find.text('Gamma'));
      final odd = _Odd.use()..onWrite = _Odd.full;
      await tap(t, find.text('Leave it for now'));
      expect(find.textContaining('Could not save it'), findsOneWidget);
      expect(d.isAside(d.projects.single), isFalse);
      odd.onWrite = null;
      await end(t, d);
    });

    testWidgets('is not for the author while something is on its way there', (t) async {
      final answered = question('Q1', 'Which?', more: {'answer': {'id': 'a1', 'reply': 'agree', 'note': '', 'stands': 'current', 'typed': false, 'delivered': false}});
      final d = await start(t, fake);
      Future<bool> yours(Map<String, dynamic> more) async {
        fake.projects = [project('c', 'Gamma', questions: [if (more['q'] case final Map<String, dynamic> q) q], more: {'session': stopped(), ...more}..remove('q'))];
        await d.syncAll();
        return d.yourTurn(d.projects.single);
      }

      expect(await yours({}), isTrue);
      expect(await yours({'q': answered}), isFalse);
      expect(await yours({'q': {...answered, 'answer': {...answered['answer'] as Map, 'delivered': true}}}), isTrue);
      expect(await yours({'asks': [{'id': 'x1', 'kind': 'message', 'note': 'Go on', 'at': '', 'typed': false}]}), isFalse);
      for (final (s, own) in [('asking', true), ('later', false), ('working', false), ('moved', true)]) {
        expect(await yours({'session': stopped(state: s)}), own, reason: s);
      }
      expect(await yours({'session': {...stopped(), 'running': false}}), isFalse);
      // What Claude left running may never end: what it says of the work counts.
      for (final (s, work, own) in [('background', 'finished', true), ('later', 'paused', true), ('background', 'going on', false), ('working', 'finished', false)]) {
        expect(await yours({'session': stopped(state: s), 'work': work}), own, reason: '$s, $work');
      }
      expect(await yours({'session': {...stopped(state: 'opened'), 'turn': null}}), isFalse);
      // An older helper can't tell a session that waits for a job from one that has stopped.
      expect(await yours({'session': {...stopped(), 'turn': null}}), isFalse);
      expect(await yours({}), isTrue);
      fake.error = LinkError('No connection.');
      await d.write(d.projects.single, 'Go on');
      expect(d.yourTurn(d.projects.single), isFalse);
      await t.pumpAndSettle();
      await end(t, d);
    });

    testWidgets('is not where it was only opened', (t) async {
      fake.projects = [project('c', 'Gamma', more: {'session': {...stopped(state: 'opened', said: null), 'turn': null}})];
      final d = await start(t, fake);
      expect(find.textContaining('Claude is open, with nothing to do yet'), findsOneWidget);
      expect(find.textContaining('has stopped'), findsNothing);
      await end(t, d);
    });

    testWidgets('its last message is folded while questions wait', (t) async {
      final said = find.textContaining('30 files', findRichText: true);
      fake.projects = [project('c', 'Gamma', questions: [question('Q1', 'Which?')], more: {'session': stopped()})];
      final d = await start(t, fake);
      await tap(t, find.text('Gamma'));
      expect(said, findsNothing);
      await tap(t, find.text('Claude\'s last message'));
      expect(said, findsOneWidget);
      await end(t, d);
    });

    testWidgets('at a dialog, it is answered in the session', (t) async {
      fake.projects = [project('c', 'Gamma', more: {'session': stopped(state: 'asking', dialog: 'dialog open')})];
      final d = await start(t, fake);
      expect(find.text('Waits in its session'), findsOneWidget);
      expect(find.text('Claude has stopped in 1 project.'), findsOneWidget);
      await tap(t, find.text('Gamma'));
      expect(find.textContaining('only you can answer there (dialog open)'), findsOneWidget);
      await end(t, d);
    });
  });

  group('a message', () {
    setUp(() => fake.projects = [project('bridge', 'Bridge monitoring', more: {'session': stopped()})]);

    testWidgets('is written, sent, and shown until Claude has read it', (t) async {
      final d = await start(t, fake);
      await tap(t, find.text('Bridge monitoring'));
      await tap(t, find.text('Write to Claude'));
      expect(send(t).onPressed, isNull);
      expect(find.textContaining('30 files', findRichText: true), findsOneWidget);
      await t.enterText(find.byType(TextField), '  \n');
      await t.pump();
      expect(send(t).onPressed, isNull);
      await t.enterText(find.byType(TextField), 'Go on with the paper.\n\nFigures first. ');
      await t.pump();
      await tap(t, find.text('Send'));
      expect(sent('ask').single, allOf(containsPair('kind', 'message'), containsPair('note', 'Go on with the paper.\n\nFigures first.')));
      expect(find.text('Write to Claude'), findsOneWidget); // back at the project
      fake.projects.single['asks'] = [{'id': d.outbox.isEmpty ? 'x' : d.outbox.single.id, 'kind': 'message', 'note': 'Go on with the paper.', 'at': '', 'typed': false}];
      await d.syncAll();
      await t.pumpAndSettle();
      expect(find.textContaining('Go on with the paper.\n\nOn Lab server'), findsOneWidget);
      expect(find.textContaining('Your prompt'), findsNothing);
      fake.projects.single
        ..['asks'] = <Object>[]
        ..['message'] = {'id': 'x', 'note': 'Go on with the paper.', 'at': '', 'read': '2026-12-22T10:00:00Z'};
      await d.syncAll();
      await t.pumpAndSettle();
      expect(find.textContaining('Go on with the paper.'), findsNothing);
      await tap(t, find.text('Write to Claude'));
      expect(note(t), isEmpty);
      expect(find.text('Go on with the paper.'), findsOneWidget);
      expect(find.textContaining('Your last message, read '), findsOneWidget);
      await end(t, d);
    });

    testWidgets('that the machine shows already is shown once', (t) async {
      final d = await start(t, fake);
      // The machine has it, but its reply got lost.
      fake.reply = (r) {
        if (r['op'] == 'ask') {
          fake.projects.single['asks'] = [{'id': r['id'], 'kind': 'message', 'note': r['note'], 'at': '', 'typed': false}];
          fake.reply = (r) => r['op'] == 'ask' ? throw LinkError('lost') : null;
          throw LinkError('lost');
        }
        return null;
      };
      await d.write(d.projects.single, 'Go on with the paper.');
      await t.pumpAndSettle();
      expect(d.outbox, hasLength(1));
      d.state('m1').overview = Overview({'version': 1, 'host': 'node12', 'projects': fake.projects, 'can': ['message']});
      await tap(t, find.text('Bridge monitoring'));
      expect(find.textContaining('Go on with the paper.'), findsOneWidget);
      await end(t, d);
    });

    testWidgets('that has arrived shows also before the next overview', (t) async {
      final d = await start(t, fake);
      fake.reply = (r) => r['op'] == 'list' ? throw LinkError('lost') : null;
      await d.write(d.projects.single, 'Go on with the paper.');
      await t.pumpAndSettle();
      expect(d.outbox.single.state, PendingState.sent);
      await tap(t, find.text('Bridge monitoring'));
      expect(find.textContaining('Go on with the paper.\n\nOn Lab server.'), findsOneWidget);
      expect(find.text('Don\'t send'), findsNothing);
      expect(d.yourTurn(d.projects.single), isFalse);
      await end(t, d);
    });

    testWidgets('does not take the place of another, and is no prompt', (t) async {
      final d = await start(t, fake);
      fake.error = LinkError('No connection.');
      final e = d.projects.single;
      await d.write(e, 'One.');
      await d.write(e, 'Two.');
      await d.ask(e, 'update');
      await t.pumpAndSettle();
      expect(d.outbox.map((p) => p.note), ['One.', 'Two.', '']);
      await tap(t, find.text('Bridge monitoring'));
      expect(find.textContaining('One.\n\nSaved on the phone'), findsOneWidget);
      expect(find.textContaining('Your prompt is saved'), findsOneWidget);
      expect(d.strays(e), isEmpty);
      // After a restart they are still there, in full.
      final again = Decisions(link: (_) => fake);
      await again.load();
      expect(again.outbox.map((p) => p.request), d.outbox.map((p) => p.request));
      again.dispose();
      fake.error = null;
      await d.syncAll();
      expect(sent('ask').where((r) => r['kind'] == 'message').map((r) => r['note']).toSet(), {'One.', 'Two.'});
      expect(sent('ask').last.containsKey('note'), isFalse);
      await t.pumpAndSettle();
      await end(t, d);
    });

    group('that is taken back', () {
      void there(bool on) => fake.projects.single['asks'] = [if (on) {'id': 'abcdef', 'kind': 'message', 'note': 'Go on.', 'at': '', 'typed': false}];

      testWidgets('is in the box again, on either page', (t) async {
        there(true);
        final d = await start(t, fake);
        fake.reply = (r) {
          if (r['op'] == 'cancel') there(false);
          return null;
        };
        await tap(t, find.text('Bridge monitoring'));
        await tap(t, find.text('Take it back'));
        expect(sent('cancel').last, containsPair('id', 'abcdef'));
        await tap(t, find.text('Write to Claude'));
        expect(note(t), 'Go on.');
        await t.enterText(find.byType(TextField), 'Now.');
        there(true);
        await d.syncAll();
        await t.pumpAndSettle();
        await tap(t, find.text('Take it back'));
        expect(note(t), 'Go on.\n\nNow.');
        await t.enterText(find.byType(TextField), '${note(t)} Please.');
        expect(d.draft(d.projects.single, Pending.message)!.note, 'Go on.\n\nNow. Please.');
        await d.syncAll();
        await t.pumpAndSettle();
        expect(note(t), 'Go on.\n\nNow. Please.');
        await end(t, d);
      });

      testWidgets('is not, if Claude had read it', (t) async {
        there(true);
        final d = await start(t, fake);
        await tap(t, find.text('Bridge monitoring'));
        fake.reply = (r) {
          if (r['op'] == 'cancel') {
            there(false);
            fake.projects.single['message'] = {'id': 'abcdef', 'note': 'Go on.', 'at': '', 'read': '2026-12-22T10:00:00Z'};
            return {'version': 1, 'error': 'it is not waiting any more'};
          }
          return null;
        };
        await tap(t, find.text('Take it back'));
        expect(find.text('Claude had already read it.'), findsOneWidget);
        expect(d.draft(d.projects.single, Pending.message), isNull);
        await end(t, d);
      });

      testWidgets('is not, if Claude had read it with a newer one', (t) async {
        there(true);
        final d = await start(t, fake);
        await tap(t, find.text('Bridge monitoring'));
        fake.reply = (r) {
          if (r['op'] != 'cancel') return null;
          there(false);
          fake.projects.single['message'] = {'id': 'newer1', 'note': 'And stop.', 'at': '', 'read': '2026-12-22T10:00:00Z'};
          return {'version': 1, 'result': 'received'};
        };
        await tap(t, find.text('Take it back'));
        expect(find.text('Claude had already read it.'), findsOneWidget);
        expect(d.draft(d.projects.single, Pending.message), isNull);
        expect(await Store.takenBack(), isEmpty);
        await end(t, d);
      });

      testWidgets('is not cut, however long it is with what is there', (t) async {
        final d = await start(t, fake);
        await tap(t, find.text('Bridge monitoring'));
        await tap(t, find.text('Write to Claude'));
        d.setDraft(d.projects.single, Pending.message, null, 'x' * 8000);
        await d.syncAll();
        await t.pumpAndSettle();
        await t.enterText(find.byType(TextField), 'x' * 8001);
        expect(d.draft(d.projects.single, Pending.message)!.note, hasLength(8001));
        await end(t, d);
      });

      testWidgets('is not lost, nor doubled, when the app is closed in between', (t) async {
        // As it is saved: before its words are in the box, and just after.
        for (final box in [null, 'Go on.', 'Go on.\n\nNow.', 'Now.']) {
          final p = Pending(id: 'abcdef', machine: 'm1', project: 'bridge', at: DateTime.utc(2026, 12, 24), kind: Pending.message, note: 'Go on.');
          final d = await start(t, fake, saved: {
            'taken_back_v1': jsonEncode([TakenBack(machine: 'm1', project: 'bridge', id: 'abcdef', note: 'Go on.').toJson()]),
            'outbox_v1': jsonEncode([p.toJson()]),
            if (box != null) 'drafts_v1': jsonEncode({'m1/bridge/message': Draft(Reply.custom, box).toJson()}),
          });
          expect(sent('ask'), isEmpty);
          expect(d.outbox, isEmpty);
          expect(await Store.outbox(), isEmpty);
          expect(await Store.takenBack(), isEmpty);
          expect(d.draft(d.projects.single, Pending.message)!.note, box == null || box == 'Go on.' ? 'Go on.' : 'Go on.\n\nNow.');
          await end(t, d);
        }
      });

      testWidgets('without a connection it is said so, and what is written on stays', (t) async {
        final p = Pending(id: 'abcdef', machine: 'm1', project: 'bridge', at: DateTime.utc(2026, 12, 24), kind: Pending.message, note: 'Go on.');
        final d = await start(t, fake);
        fake.error = LinkError('No connection.');
        await d.write(d.projects.single, 'More.');
        await t.pumpAndSettle();
        await tap(t, find.text('Bridge monitoring'));
        await tap(t, find.text('Don\'t send'));
        d.setDraft(d.projects.single, Pending.message, null, 'Less.');
        // Another, of an app that was closed in the middle of this.
        await Store.saveOutbox([p]);
        await Store.saveTakenBack([...await Store.takenBack(), const TakenBack(machine: 'm1', project: 'bridge', id: 'abcdef')]);
        await d.saveDrafts();
        await d.load();
        unawaited(d.syncAll());
        await t.pumpAndSettle();
        expect(find.textContaining('Go on.\n\nYou are taking this back'), findsOneWidget);
        expect(find.text('Don\'t send'), findsNothing);
        fake.error = null;
        await d.syncAll();
        await t.pumpAndSettle();
        expect(find.textContaining('taking this back'), findsNothing);
        expect(d.draft(d.projects.single, Pending.message)!.note, 'Less.');
        expect(sent('ask').where((r) => r['id'] == 'abcdef'), isEmpty);
        await end(t, d);
      });

      testWidgets('is asked for once its project is there again', (t) async {
        there(true);
        final d = await start(t, fake), e = d.projects.single, all = fake.projects;
        fake
          ..projects = []
          ..reply = (r) => r['op'] == 'cancel' ? {'version': 1, 'error': 'no such project'} : null;
        await d.takeBack(e, 'abcdef', 'Go on.');
        expect((await Store.drafts()).values.single.note, 'Go on.');
        fake
          ..projects = all
          ..reply = null;
        there(false);
        await d.syncAll();
        expect(sent('cancel'), hasLength(2));
        expect(await Store.takenBack(), isEmpty);
        expect(d.draft(d.projects.single, Pending.message)!.note, 'Go on.');
        await end(t, d);
      });

      testWidgets('stays as it is if that can not be saved', (t) async {
        there(true);
        final d = await start(t, fake);
        fake.error = LinkError('No connection.');
        await d.write(d.projects.single, 'And the rest.');
        await t.pumpAndSettle();
        await tap(t, find.text('Bridge monitoring'));
        final odd = _Odd.use()..onWrite = _Odd.full;
        for (final what in ['Take it back', 'Don\'t send']) {
          await tap(t, find.text(what));
          expect(find.textContaining('Could not save it on this phone'), findsOneWidget);
          expect(find.text(what), findsOneWidget);
          await t.pump(const Duration(seconds: 5));
          await t.pumpAndSettle();
        }
        odd.onWrite = null;
        expect(d.outbox, hasLength(1));
        await end(t, d);
      });

      testWidgets('comes back while another is being sent', (t) async {
        final d = await start(t, fake), e = d.projects.single;
        d.setDraft(e, Pending.message, null, 'And the rest.');
        _Odd.use().onWrite = (key) async {
          if (key == 'outbox_v1') d.setDraft(e, Pending.message, null, 'Go on.\n\nAnd the rest.');
        };
        await d.write(e, 'And the rest.');
        expect(d.draft(e, Pending.message)!.note, 'Go on.');
        await end(t, d);
      });

      testWidgets('is not lost with the connection', (t) async {
        there(true);
        final d = await start(t, fake);
        await tap(t, find.text('Bridge monitoring'));
        // The machine does it, but its reply gets lost, and the app is closed.
        fake.reply = (r) {
          there(false);
          throw LinkError('lost');
        };
        await tap(t, find.text('Take it back'));
        expect(find.textContaining('You are taking this back'), findsOneWidget);
        expect(find.text('Take it back'), findsNothing);
        final again = Decisions(link: (_) => fake);
        await again.load();
        expect(again.isTakenBack('abcdef'), isTrue);
        fake.reply = null;
        await again.syncAll();
        expect(again.draft(again.projects.single, Pending.message)!.note, 'Go on.');
        expect(again.isTakenBack('abcdef'), isFalse);
        expect(await Store.takenBack(), isEmpty);
        // With the machine, what was to be taken back there goes too.
        there(true);
        fake.error = LinkError('No connection.');
        await again.syncAll();
        expect(await again.takeBack(again.projects.single, 'abcdef', 'Go on.'), isNull);
        expect(await Store.takenBack(), hasLength(1));
        await again.removeMachine(again.machines.single);
        expect(await Store.takenBack(), isEmpty);
        fake.error = null;
        await again.end();
        await end(t, d);
      });

      testWidgets('is asked for again while the machine still has it', (t) async {
        there(true);
        final d = await start(t, fake);
        for (final odd in [{'error': 'the disk is full'}, {'result': 'stored'}, {'result': 5}]) {
          fake.asked.clear();
          fake.reply = (r) => r['op'] == 'cancel' ? {'version': 1, ...odd} : null;
          expect(await t.runAsync(() => d.takeBack(d.projects.single, 'abcdef', 'Go on.')), isNull);
          expect(d.draft(d.projects.single, Pending.message), isNull);
        }
        fake.reply = (r) {
          if (r['op'] == 'cancel') there(false);
          return null;
        };
        await d.syncAll();
        expect(sent('cancel'), hasLength(2));
        expect(d.draft(d.projects.single, Pending.message)!.note, 'Go on.');
        await end(t, d);
      });
    });

    testWidgets('that is not to be sent is taken back, should it have arrived', (t) async {
      final d = await start(t, fake);
      fake.reply = (r) => r['op'] == 'ask' ? throw LinkError('lost') : null;
      await d.write(d.projects.single, 'And the rest.');
      final id = d.outbox.single.id;
      d.setDraft(d.projects.single, Pending.message, null, 'Go on.');
      await t.pumpAndSettle();
      await tap(t, find.text('Bridge monitoring'));
      expect(find.textContaining('Your prompt'), findsNothing);
      await tap(t, find.text('Write to Claude'));
      await tap(t, find.text('Don\'t send'));
      expect(d.outbox, isEmpty);
      expect(note(t), 'And the rest.\n\nGo on.');
      expect(sent('cancel').single, containsPair('id', id));
      expect(sent('ask'), hasLength(2)); // again over a new connection
      await d.syncAll();
      expect(sent('cancel'), hasLength(1));
      // Had Claude read it, the author hears of that.
      fake.reply = (r) => r['op'] == 'cancel' ? {'version': 1, 'result': 'received'} : r['op'] == 'ask' ? throw LinkError('lost') : null;
      await d.write(d.projects.single, 'More.');
      await t.pumpAndSettle();
      await tap(t, find.text('Don\'t send'));
      expect(find.text('Claude had already read it.'), findsOneWidget);
      await end(t, d);
    });

    testWidgets('being written survives, and one that can not be saved', (t) async {
      final d = await start(t, fake);
      await tap(t, find.text('Bridge monitoring'));
      await tap(t, find.text('Write to Claude'));
      await t.enterText(find.byType(TextField), 'Half a tho');
      await t.pump(const Duration(seconds: 1));
      expect((await Store.drafts()).values.single.note, 'Half a tho');
      final odd = _Odd.use()..onWrite = _Odd.full;
      await tap(t, find.text('Send'));
      expect(find.textContaining('Could not save your message'), findsOneWidget);
      odd.onWrite = null;
      expect(note(t), 'Half a tho');
      expect(send(t).onPressed, isNotNull);
      expect(sent('ask'), isEmpty);
      // Its project goes: the words stay.
      fake.projects = [];
      await d.syncAll();
      await t.pumpAndSettle();
      expect(find.textContaining('What you were writing:\n\nHalf a tho'), findsOneWidget);
      await end(t, d);
    });

    testWidgets('is not sent twice, nor longer than Claude can be shown', (t) async {
      final d = await start(t, fake);
      await tap(t, find.text('Bridge monitoring'));
      await tap(t, find.text('Write to Claude'));
      d.setDraft(d.projects.single, Pending.message, null, 'x' * 6001);
      await d.syncAll();
      await t.pumpAndSettle();
      expect(note(t), hasLength(6001));
      expect(send(t).onPressed, isNull);
      await t.enterText(find.byType(TextField), 'x' * 6000);
      await t.pump();
      final press = send(t).onPressed!;
      press();
      await t.pump();
      if (t.any(find.text('Send'))) expect(send(t).onPressed, isNull);
      await t.pumpAndSettle();
      expect(sent('ask'), hasLength(1));
      await end(t, d);
    });

    testWidgets('needs a newer helper', (t) async {
      fake
        ..takesMessages = false
        ..renews = false
        ..release = null;
      (fake.projects.single['session'] as Map)['turn'] = null;
      final d = await start(t, fake);
      await tap(t, find.text('Bridge monitoring'));
      await tap(t, find.text('Write to Claude'));
      expect(find.text('How does it stand?'), findsNothing);
      await t.enterText(find.byType(TextField), 'Go on.');
      await t.pump();
      expect(find.textContaining('Run the two commands of step 1'), findsOneWidget);
      expect(find.textContaining('is idle, or waits for a background job'), findsOneWidget);
      expect(send(t).onPressed, isNull);
      await end(t, d);
    });

    testWidgets('can begin with a phrase that fits, which is not sent by itself', (t) async {
      final d = await start(t, fake);
      Future<void> look(String? work, List<String> there, List<String> not) async {
        fake.projects = [project('bridge', 'Bridge monitoring', more: {'work': work, 'session': stopped(state: there.contains('What next?') ? 'idle' : 'working')})];
        await d.syncAll();
        await t.pumpAndSettle();
        for (final l in there) {
          expect(find.text(l), findsOneWidget, reason: '$work: $l');
        }
        for (final l in not) {
          expect(find.text(l), findsNothing, reason: '$work: $l');
        }
      }

      await tap(t, find.text('Bridge monitoring'));
      await tap(t, find.text('Write to Claude'));
      await look('finished', ['What next?', 'How does it stand?', 'Check it'], ['Go on']);
      await look(null, ['How does it stand?'], ['Go on', 'What next?', 'Check it']);
      await look('paused', ['Go on', 'What next?', 'How does it stand?', 'Check it'], []);
      await tap(t, find.text('Go on'));
      expect(note(t), 'Go on as you proposed.');
      expect(find.text('What next?'), findsNothing);
      expect(sent('ask'), isEmpty);
      await t.enterText(find.byType(TextField), '');
      await t.pump();
      expect(find.text('What next?'), findsOneWidget);
      await tap(t, find.text('Go on'));
      await t.enterText(find.byType(TextField), '${note(t)} But no plots yet.');
      await tap(t, find.text('Send'));
      expect(sent('ask').single['note'], 'Go on as you proposed. But no plots yet.');
      await end(t, d);
    });

    testWidgets('whose project is gone is not thrown away', (t) async {
      final d = await start(t, fake);
      fake.error = LinkError('No connection.');
      await d.write(d.projects.single, 'Go on with the paper.');
      fake
        ..error = null
        ..projects = []
        ..reply = (r) => r['op'] == 'ask' ? {'version': 1, 'error': 'no such project'} : null;
      await d.syncAll();
      await t.pumpAndSettle();
      expect(find.textContaining('You wrote: Go on with the paper.'), findsOneWidget);
      await end(t, d);
    });

    testWidgets('leaves Send in sight above the keyboard, also with large letters', (t) async {
      t.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(t.platformDispatcher.clearAllTestValues);
      final d = await start(t, fake, size: const Size(320, 568));
      await tap(t, find.text('Bridge monitoring'));
      await tap(t, find.text('Write to Claude'));
      await t.enterText(find.byType(TextField), 'Line\n' * 12);
      t.view.viewInsets = const FakeViewPadding(bottom: 500);
      addTearDown(t.view.resetViewInsets);
      await t.pumpAndSettle();
      expect(find.text('Send').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      await end(t, d);
    });
  });

  group('a helper older than the app', () {
    const older = 'The helper on Lab server is older than this app.';

    testWidgets('is renewed from the overview', (t) async {
      fake.release = '0.3.9';
      final d = await start(t, fake);
      expect(find.textContaining(older), findsOneWidget);
      fake.reply = (r) {
        if (r['op'] != 'renew') return null;
        fake.release = helperRelease;
        return {'version': 1, 'result': 'renewed', 'release': helperRelease};
      };
      fake.hold = Completer<void>();
      await t.tap(find.text('Renew'));
      await t.pump();
      expect(find.text('Renewing the helper on Lab server…'), findsOneWidget);
      expect(t.widget<TextButton>(find.widgetWithText(TextButton, 'Renew')).onPressed, isNull);
      fake.hold!.complete();
      fake.hold = null;
      await t.pumpAndSettle();
      expect(sent('renew').single, {'op': 'renew', 'release': appVersion, 'sha256': helperSha256});
      expect(find.textContaining('is renewed'), findsOneWidget);
      expect(find.textContaining(older), findsNothing);
      await end(t, d);
    });

    testWidgets('changes the settings only once the author has seen how', (t) async {
      fake.release = '0.3.9';
      const change = '--- now\n+++ then\n+  "Notification": []';
      fake.reply = (r) => r['op'] != 'renew'
          ? null
          : r['seen'] == change
          ? {'version': 1, 'result': 'renewed'}
          : {'version': 1, 'result': 'asks', 'path': '/home/ada/.claude/settings.json', 'change': change};
      final d = await start(t, fake);
      await tap(t, find.text('Renew'));
      expect(find.textContaining('/home/ada/.claude/settings.json'), findsOneWidget);
      expect(find.textContaining('"Notification"'), findsOneWidget);
      await tap(t, find.text('Cancel'));
      expect(sent('renew'), hasLength(1));
      expect(find.textContaining('is renewed'), findsNothing);
      await tap(t, find.text('Renew'));
      await tap(t, find.text('Change and renew'));
      expect(sent('renew').last['seen'], change);
      expect(find.textContaining('is renewed'), findsOneWidget);
      await end(t, d);
    });

    testWidgets('says why it was not renewed, and lets one try again', (t) async {
      fake.release = '0.3.9';
      fake.reply = (r) => r['op'] == 'renew' ? {'version': 1, 'error': 'it could not be fetched: no such host'} : null;
      final d = await start(t, fake);
      await tap(t, find.text('Renew'));
      expect(find.text('Not renewed. Lab server: it could not be fetched: no such host.'), findsOneWidget);
      expect(t.widget<TextButton>(find.widgetWithText(TextButton, 'Renew')).onPressed, isNotNull);
      await tap(t, find.text('By hand'));
      expect(find.text('Set up Lab server'), findsOneWidget);
      await end(t, d);
    });

    testWidgets('that can\'t renew itself is renewed by hand', (t) async {
      fake
        ..release = null
        ..renews = false;
      final d = await start(t, fake);
      expect(find.textContaining('Run the two commands of step 1'), findsOneWidget);
      expect(find.text('Renew'), findsNothing);
      await tap(t, find.text('Set up'));
      expect(find.text('Set up Lab server'), findsOneWidget);
      await end(t, d);
    });

    testWidgets('is asked about, and told of, wherever the author is by then', (t) async {
      fake
        ..release = '0.3.9'
        ..projects = [for (var i = 0; i < 12; i++) project('p$i', 'Project $i')];
      fake.reply = (r) => r['op'] != 'renew'
          ? null
          : r['seen'] == null
          ? {'version': 1, 'result': 'asks', 'path': '/x', 'change': '+ a'}
          : {'version': 1, 'result': 'asks', 'path': '/x', 'change': '+ b'};
      final d = await start(t, fake, size: const Size(320, 568));
      fake.hold = Completer<void>();
      await t.tap(find.text('Renew'));
      await t.pump();
      await t.drag(find.byType(ListView), const Offset(0, -1500));
      await t.pump();
      expect(find.textContaining('Renewing'), findsNothing);
      fake.hold!.complete();
      fake.hold = null;
      await t.pumpAndSettle();
      await tap(t, find.text('Change and renew'));
      expect(find.textContaining('changed just now'), findsOneWidget);
      await end(t, d);
    });

    testWidgets('was not renewed if the machine was not even reached', (t) async {
      final d = await start(t, fake);
      fake.error = LinkError('Lab server does not answer.')..before = true;
      await expectLater(d.renew(d.machines.first), throwsA(isA<LinkError>().having((e) => e.message, 'message', 'Lab server does not answer.')));
      fake.error = LinkError('Lab server did not answer in time.');
      await expectLater(d.renew(d.machines.first), throwsA(isA<LinkError>().having((e) => e.message, 'message', startsWith('It is not known'))));
      await end(t, d);
    });

    testWidgets('may have been renewed though the reply was lost', (t) async {
      fake.release = '0.3.9';
      fake.reply = (r) {
        if (r['op'] != 'renew') return null;
        fake.release = helperRelease;
        throw LinkError('Lab server did not answer in time.');
      };
      final d = await start(t, fake);
      await tap(t, find.text('Renew'));
      expect(find.textContaining('is renewed'), findsOneWidget);
      expect(find.textContaining(older), findsNothing);
      await end(t, d);
      fake.release = '0.3.9';
      fake.reply = (r) => r['op'] == 'renew' ? throw (fake.error = LinkError('Lab server did not answer in time.')) : null;
      final again = await start(t, fake);
      await tap(t, find.text('Renew'));
      expect(find.text('It is not known whether the helper was renewed: Lab server did not answer in time.'), findsOneWidget);
      await end(t, again);
      // It did say so, whatever comes after.
      fake
        ..error = null
        ..reply = (r) {
          if (r['op'] != 'renew') return null;
          fake.error = LinkError('No network.');
          return {'version': 1, 'error': 'there is no curl here to fetch it with'};
        };
      final last = await start(t, fake);
      await tap(t, find.text('Renew'));
      expect(find.text('Not renewed. Lab server: there is no curl here to fetch it with.'), findsOneWidget);
      await end(t, last);
    });

    testWidgets('is one login, when the key is refused', (t) async {
      final d = await start(t, fake);
      fake
        ..error = (KeyRefused(lab)..before = true)
        ..asked.clear();
      await expectLater(d.renew(lab), throwsA(isA<KeyRefused>()));
      await t.pumpAndSettle();
      expect(fake.asked, hasLength(1));
      expect((await Store.refused())['m1']!.times, 1);
      await end(t, d);
    });

    testWidgets('does not wait for another machine, which is asked again too', (t) async {
      final other = Machine(id: 'm2', label: 'Office', hostname: 'office.example.org', username: 'ada');
      await start(t, fake, machines: [lab, other]).then((d) => end(t, d)); // the storage
      final second = FakeMachine();
      fake.release = '0.3.9';
      fake.reply = (r) {
        if (r['op'] != 'renew') return null;
        fake.release = helperRelease;
        return {'version': 1, 'result': 'renewed'};
      };
      final d = Decisions(link: (m) => m.id == 'm1' ? fake : second);
      await d.load();
      await d.syncAll();
      second
        ..asked.clear()
        ..hold = Completer<void>();
      final first = d.renew(lab);
      await expectLater(d.renew(lab), throwsA(isA<LinkError>()));
      expect(await first, isNull);
      expect(d.renewing('m1'), isFalse);
      expect(d.state('m1').overview!.outdated, isFalse);
      expect(second.asked, hasLength(1));
      expect(sent('renew'), hasLength(1));
      second.hold!.complete();
      await t.pumpAndSettle();
      d.dispose();
    });

    testWidgets('is named on the pages of machines and their setup, and where it is missed', (t) async {
      fake
        ..release = '0.3.9'
        ..takesMessages = false;
      final d = await start(t, fake);
      await tap(t, find.byTooltip('Machines'));
      expect(find.textContaining(older), findsOneWidget);
      await tap(t, find.text('By hand'));
      expect(find.textContaining(older), findsOneWidget);
      expect(find.text('By hand'), findsNothing);
      await t.pageBack();
      await t.pumpAndSettle();
      await t.pageBack();
      await t.pumpAndSettle();
      fake.error = LinkError('No network.');
      await tap(t, find.text('Bridge monitoring'));
      await tap(t, find.text('Write to Claude'));
      await d.syncAll();
      await t.pumpAndSettle();
      expect(find.textContaining(older), findsOneWidget, reason: 'why nothing can be sent');
      await end(t, d);
    });

    testWidgets('may have been renewed since the app was closed', (t) async {
      fake.release = '0.3.9';
      final d = await start(t, fake);
      await end(t, d);
      fake.hold = Completer<void>();
      final again = Decisions(link: (_) => fake);
      addTearDown(again.dispose);
      await t.pumpWidget(PocketDecisionsApp(key: UniqueKey(), decisions: again));
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 100)); // it doesn't settle: it is busy
      }
      expect(find.text('Bridge monitoring'), findsOneWidget);
      expect(find.textContaining(older), findsNothing);
      fake.hold!.complete();
      fake.hold = null;
      await t.pumpAndSettle();
      expect(find.textContaining(older), findsOneWidget);
      await end(t, again);
    });

    testWidgets('can be agreed to with very large letters', (t) async {
      fake.release = '0.3.9';
      fake.reply = (r) => r['op'] == 'renew' ? {'version': 1, 'result': 'asks', 'path': '/home/ada/.claude/settings.json', 'change': '+ a\n' * 20} : null;
      final d = await start(t, fake, size: const Size(320, 568));
      await t.tap(find.text('Renew'));
      t.platformDispatcher.textScaleFactorTestValue = 3.2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await t.pumpAndSettle();
      await tap(t, find.text('Cancel'));
      expect(find.byType(AlertDialog), findsNothing);
      await end(t, d);
    });

    testWidgets('is said of only when it is one', (t) async {
      for (final release in [helperRelease, '0.10.0', '0.40.0', '1.0.0', '$helperRelease.1']) {
        fake.release = release;
        final d = await start(t, fake);
        expect(find.textContaining(older), findsNothing, reason: release);
        await end(t, d);
      }
      for (final release in ['0.3.10', '0.0.99', 'x', '']) {
        fake.release = release;
        final d = await start(t, fake);
        expect(find.textContaining(older), findsOneWidget, reason: release);
        fake.error = LinkError('No network.');
        await d.syncAll();
        await t.pumpAndSettle();
        expect(find.textContaining(older), findsNothing, reason: 'not known now');
        fake.error = null;
        await end(t, d);
      }
    });
  });

  testWidgets('the place of the session', (t) async {
    final d = await start(t, fake);
    await tap(t, find.byTooltip('Where it runs'));
    for (final s in ['ada@lab.example.org', 'node12', '/home/ada/bridge', 'studies']) {
      expect(find.text(s), findsOneWidget);
    }
    await end(t, d);
  });

  testWidgets('a new host key is shown before it is trusted', (t) async {
    fake.error = UnknownHost(lab, 'ssh-ed25519', 'SHA256:abc', base64Decode('AAAAC3NzaC1lZDI1NTE5AAAAIB4SNzCqPtJ1OBR8GZ1y1XG0ZOoDTuPnq4gtDf3XcDPc'), changed: false);
    final d = await start(t, fake);
    await tap(t, find.text('Check the key'));
    expect(find.textContaining('SHA256:abc'), findsOneWidget);
    await tap(t, find.text('Cancel'));
    expect(await Store.knownHosts(), isEmpty);
    await tap(t, find.text('Check the key'));
    fake.error = null;
    await tap(t, find.text('Trust'));
    expect(await Store.knownHosts(), contains('lab.example.org ssh-ed25519'));
    expect(find.text('Bridge monitoring'), findsOneWidget);
    await end(t, d);
  });

  group('the lock', () {
    void go(WidgetTester t, List<AppLifecycleState> states) => states.forEach(t.binding.handleAppLifecycleStateChanged);
    const leave = [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused];
    const back = [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed];

    testWidgets('keeps the app shut until it is the author', (t) async {
      var allowed = false, asked = 0;
      LockGate.debugAsk = () async {
        asked++;
        return allowed;
      };
      final d = await start(t, fake);
      expect(find.text('Unlock'), findsOneWidget);
      expect(find.text('Bridge monitoring').hitTestable(), findsNothing);
      allowed = true;
      await tap(t, find.text('Unlock'));
      expect(find.text('Bridge monitoring').hitTestable(), findsOneWidget);
      // A moment away is fine; longer is not.
      go(t, leave);
      await t.pump(const Duration(seconds: 30));
      go(t, back);
      await t.pumpAndSettle();
      expect(asked, 2);
      allowed = false;
      go(t, leave);
      await t.pump(const Duration(seconds: 90));
      go(t, back);
      await t.pumpAndSettle();
      expect(asked, 3);
      expect(find.text('Bridge monitoring').hitTestable(), findsNothing);
      await end(t, d);
    });

    testWidgets('covers what is on the screen, and stops the back button', (t) async {
      final d = await start(t, fake);
      await openQuestion(t, title);
      go(t, leave);
      go(t, [AppLifecycleState.hidden]);
      await t.pump(const Duration(milliseconds: 1));
      go(t, [AppLifecycleState.inactive]);
      await t.pump();
      expect(find.text(title).hitTestable(), findsNothing);
      go(t, [AppLifecycleState.resumed]);
      await t.pumpAndSettle();
      expect(find.text('Agree').hitTestable(), findsOneWidget);
      LockGate.debugAsk = () async => false;
      go(t, leave);
      await t.pump(const Duration(seconds: 90));
      go(t, back);
      await t.pumpAndSettle();
      expect(await t.binding.handlePopRoute(), isTrue);
      await t.pumpAndSettle();
      LockGate.debugAsk = () async => true;
      await tap(t, find.text('Unlock'));
      expect(find.text('Agree').hitTestable(), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('Agree'), findsNothing);
      await end(t, d);
    });

    testWidgets('holds against the back gesture', (t) async {
      final d = await start(t, fake);
      await openQuestion(t, title);
      Future<void> gesture() async {
        for (final (method, args) in [
          ('startBackGesture', <String, Object?>{'touchOffset': [5.0, 300.0], 'progress': 0.0, 'swipeEdge': 0}),
          ('commitBackGesture', null),
        ]) {
          await t.binding.defaultBinaryMessenger.handlePlatformMessage(
              'flutter/backgesture', const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)), (_) {});
        }
        await t.pumpAndSettle();
      }

      LockGate.debugAsk = () async => false;
      go(t, leave);
      await t.pump(const Duration(seconds: 90));
      go(t, back);
      await t.pumpAndSettle();
      await gesture();
      LockGate.debugAsk = () async => true;
      await tap(t, find.text('Unlock'));
      expect(find.text('Agree').hitTestable(), findsOneWidget);
      await gesture();
      expect(find.text('Agree'), findsNothing);
      await end(t, d);
    });

    testWidgets('uncovers the app beside another one', (t) async {
      final d = await start(t, fake);
      final question = find.text('Bridge monitoring').hitTestable();
      go(t, leave);
      go(t, [AppLifecycleState.hidden, AppLifecycleState.inactive]);
      await t.pump();
      expect(question, findsNothing);
      await t.pump(const Duration(seconds: 1));
      await t.pump();
      expect(question, findsOneWidget);
      LockGate.debugAsk = () async => false;
      go(t, [AppLifecycleState.hidden, AppLifecycleState.paused]);
      await t.pump(const Duration(seconds: 90));
      go(t, [AppLifecycleState.hidden, AppLifecycleState.inactive]);
      await t.pump(const Duration(seconds: 1));
      await t.pump();
      expect(find.text('Unlock'), findsOneWidget);
      go(t, [AppLifecycleState.resumed]);
      await t.pump();
      await end(t, d);
    });

    testWidgets('only the author turns it off', (t) async {
      final d = await start(t, fake);
      await tap(t, find.byTooltip('Settings'));
      LockGate.debugAsk = () async => false;
      await tap(t, find.byType(Switch));
      expect(await Store.lock(), isTrue);
      LockGate.debugAsk = () async => true;
      await tap(t, find.byType(Switch));
      expect(await Store.lock(), isFalse);
      await end(t, d);
    });

    testWidgets('can be turned off', (t) async {
      LockGate.debugAsk = () async => false;
      final d = await start(t, fake, saved: {'lock': 'off'});
      expect(find.text('Bridge monitoring').hitTestable(), findsOneWidget);
      await end(t, d);
    });
  });

  testWidgets('dark, light or as the phone, and remembered', (t) async {
    Brightness shown() => Theme.of(t.element(find.byType(Scaffold).last)).brightness;
    t.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(t.platformDispatcher.clearAllTestValues);
    var d = await start(t, fake);
    expect(shown(), Brightness.dark);
    await tap(t, find.byTooltip('Settings'));
    await tap(t, find.text('Light'));
    expect(shown(), Brightness.light);
    t.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tap(t, find.text('Dark'));
    expect(shown(), Brightness.dark);
    final saved = (await Store.appearance())!;
    await end(t, d);
    d = await start(t, fake, saved: {'appearance': saved});
    expect(shown(), Brightness.dark);
    await end(t, d);
  });

  testWidgets('a prompt is taken back', (t) async {
    fake.projects = [project('paper', 'Paper', more: {'status': 'older', 'prompt': 'convert', 'asks': [{'id': 'abcdef', 'kind': 'convert', 'at': '', 'typed': false}]})];
    final d = await start(t, fake);
    await tap(t, find.text('Paper'));
    await tap(t, find.text('Take it back'));
    expect(sent('cancel').single, containsPair('id', 'abcdef'));
    await end(t, d);
  });

  testWidgets('fits a small phone with large letters', (t) async {
    t.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(t.platformDispatcher.clearAllTestValues);
    fake.projects.add(project('p', 'A project with a rather long name that goes on', more: {'status': 'problems', 'prompt': 'mend', 'trouble': 'something is written at its prompt'}));
    final d = await start(t, fake, size: const Size(320, 568));
    await tap(t, find.byTooltip('Where it runs').first);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await openQuestion(t, title);
    await tap(t, find.text('Agree'));
    t.view.viewInsets = const FakeViewPadding(bottom: 500);
    await t.pumpAndSettle();
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    await end(t, d);
  });

  testWidgets('shows lists, code and tables', (t) async {
    await t.pumpWidget(const MaterialApp(
      home: Scaffold(body: Prose('One\ntwo.\n\n- a **bold** `item`\n  goes on\n1. first\n\n```\nx = 1\n\ny = 2\n```\n| a | b |\n| 1 | 2 |')),
    ));
    for (final s in ['One two.', 'a bold item goes on', 'first', 'x = 1\n\ny = 2', '| a | b |\n| 1 | 2 |']) {
      expect(find.text(s, findRichText: true), findsOneWidget, reason: s);
    }
  });

  test('bold and italic text is told from other asterisks', () {
    for (final (text, shown) in [
      ('The menu has *Export*.', 'The menu has <Export>.'),
      ('*All of it* is (*really*) done, *so*: "*yes*"', '<All of it> is (<really>) done, <so>: "<yes>"'),
      ('*Érde* und *weiter*', '<Érde> und <weiter>'),
      ('**bold** and *not*, **a b**.', '[bold] and <not>, [a b].'),
      ('**Yes**/**No**, **Q12**/**Q13**: and/**or**', '[Yes]/[No], [Q12]/[Q13]: and/[or]'),
      ('**/compact** now, **/data/raw** is full', '[/compact] now, [/data/raw] is full'),
      ('**Note:** a **b**-c (**d**)', '[Note:] a [b]-c ([d])'),
      for (final s in [
        '2 * 3 * 4', 'a*b*c', 'x *= 2, y *= 3', 'only *one', '*.py and *.md', '*.py,*.md', //
        'src/*.py and lib/*.py', '/data/*/raw and /data/*/clean', 'SELECT *, a.* FROM t', 'rm run_* and test_*',
        'src/**/*.py and lib/**/*.py', '**/*.py and **/*.md', 'src/** and lib/**', '2 ** 3 ** 4', '2**3**4', 'skip **/node_modules/**', '**/a/** and **/dist/**', '**/tests and src/** too', //
        'rm *a*b', 'rm data/*old logs/run*', '**a**b', '**a ** b',
      ])
        (s, s),
    ]) {
      final spans = Prose.inline(text, null).children!.cast<TextSpan>();
      expect([
        for (final s in spans)
          s.style?.fontStyle == FontStyle.italic ? '<${s.text}>' : s.style?.fontWeight == FontWeight.bold ? '[${s.text}]' : s.text,
      ].join(), shown);
      expect(Prose.plain(text), shown.replaceAll(RegExp(r'[<>\[\]]'), ''));
    }
    // Code is as it is, also at the beginning of a message on the overview.
    expect(Prose.plain('Delete `src/*.o` and `lib/*.a`, **not `x`**?\n\n`a *b* c`'), 'Delete src/*.o and lib/*.a, not x? a *b* c');
    // Not in a time that grows with the square of the length.
    final time = Stopwatch()..start();
    Prose.inline('**a ' * 10000, null);
    expect(time.elapsedMilliseconds, lessThan(500));
    expect(Prose.inline('`a *b* c`', null).children!.cast<TextSpan>().single.text, 'a *b* c');
  });

  test('the version is the same everywhere', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(RegExp(r'^version: ([\d.]+)\+', multiLine: true).firstMatch(pubspec)!.group(1), appVersion);
    expect(File('CITATION.cff').readAsStringSync(), contains('\nversion: "$appVersion"\n'));
  });

  test('the app knows its helper', () {
    final file = File('helper/pocket_decisions.py');
    expect(sha256.convert(file.readAsBytesSync()).toString(), helperSha256,
        reason: 'The helper changed: put its new SHA-256 in lib/version.dart, and this release as its RELEASE and as helperRelease.');
    expect(file.readAsStringSync(), contains('\nRELEASE = "$helperRelease"'));
    expect(Overview({'release': appVersion}).outdated, isFalse, reason: 'or no app could renew it');
  });
}

/// The phone's storage, with something happening before each step.
class _Odd extends FlutterSecureStoragePlatform {
  _Odd(this.inner);
  final FlutterSecureStoragePlatform inner;
  Future<void> Function(String key)? onWrite, onDelete;
  Future<void> Function(String key, Map<String, String> options)? onRead;

  static _Odd use() => FlutterSecureStoragePlatform.instance = _Odd(FlutterSecureStoragePlatform.instance);
  static Future<void> full([Object? _]) async => throw PlatformException(code: 'full');

  @override
  Future<void> write({required String key, required String value, required Map<String, String> options}) async {
    await onWrite?.call(key);
    await inner.write(key: key, value: value, options: options);
  }

  @override
  Future<String?> read({required String key, required Map<String, String> options}) async {
    await onRead?.call(key, options);
    return inner.read(key: key, options: options);
  }

  @override
  Future<void> delete({required String key, required Map<String, String> options}) async {
    await onDelete?.call(key);
    await inner.delete(key: key, options: options);
  }

  @override
  Future<bool> containsKey({required String key, required Map<String, String> options}) => inner.containsKey(key: key, options: options);
  @override
  Future<void> deleteAll({required Map<String, String> options}) => inner.deleteAll(options: options);
  @override
  Future<Map<String, String>> readAll({required Map<String, String> options}) => inner.readAll(options: options);
}
