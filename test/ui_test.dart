import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_decisions/services/link.dart';
import 'package:pocket_decisions/services/store.dart';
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
    await t.enterText(find.byType(TextField), '${note(t)}\nbut only for 2025');
    await tap(t, find.text('B'));
    expect(note(t), 'Option B: Keep 50 Hz. Fits, and covers every analysis so far. Cannot be undone.\nbut only for 2025');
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
    expect(find.text('Look at the new wording first'), findsOneWidget);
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

  testWidgets('without a connection the last questions stay, and an answer waits', (t) async {
    final d = await start(t, fake);
    fake.error = LinkError('Could not reach Lab server.');
    await openQuestion(t, title);
    await tap(t, find.text('Agree'));
    await tap(t, find.text('Send'));
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.textContaining('Saved on the phone, to be sent'), findsOneWidget);
    expect(find.textContaining('Could not reach Lab server.'), findsOneWidget);
    fake.error = null;
    await tap(t, find.text('Try again'));
    expect(sent('answer').toList(), hasLength(2));
    expect(sent('answer').map((a) => a['id']).toSet(), hasLength(1));
    await end(t, d);
  });

  testWidgets('an answer that could not be saved is not taken for given', (t) async {
    final d = await start(t, fake);
    await openQuestion(t, title);
    await tap(t, find.text('Explain more'));
    await t.enterText(find.byType(TextField), 'Why?');
    FlutterSecureStoragePlatform.instance = _Full(FlutterSecureStoragePlatform.instance);
    await tap(t, find.text('Send'));
    expect(find.textContaining('Could not save'), findsOneWidget);
    expect(note(t), 'Why?');
    expect(sent('answer'), isEmpty);
    expect(d.outbox, isEmpty);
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

  test('the version is the same everywhere', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(RegExp(r'^version: ([\d.]+)\+', multiLine: true).firstMatch(pubspec)!.group(1), appVersion);
  });
}

/// A phone without room for more.
class _Full extends FlutterSecureStoragePlatform {
  _Full(this.inner);
  final FlutterSecureStoragePlatform inner;
  @override
  Future<void> write({required String key, required String value, required Map<String, String> options}) =>
      throw PlatformException(code: 'full');
  @override
  Future<String?> read({required String key, required Map<String, String> options}) => inner.read(key: key, options: options);
  @override
  Future<bool> containsKey({required String key, required Map<String, String> options}) => inner.containsKey(key: key, options: options);
  @override
  Future<void> delete({required String key, required Map<String, String> options}) => inner.delete(key: key, options: options);
  @override
  Future<void> deleteAll({required Map<String, String> options}) => inner.deleteAll(options: options);
  @override
  Future<Map<String, String>> readAll({required Map<String, String> options}) => inner.readAll(options: options);
}
