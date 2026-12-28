/// The app's sync against the real helper, over a real SSH connection.
/// Needs Python with asyncssh: POCKET_TEST_PYTHON says which.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_decisions/models/machine.dart';
import 'package:pocket_decisions/models/overview.dart';
import 'package:pocket_decisions/models/pending.dart';
import 'package:pocket_decisions/services/decisions.dart';
import 'package:pocket_decisions/services/keys.dart';
import 'package:pocket_decisions/services/link.dart';
import 'package:pocket_decisions/services/store.dart';
import 'package:pocket_decisions/version.dart';

final python = Platform.environment['POCKET_TEST_PYTHON'] ?? 'python3';

const questions = '''
---
format: 1
project: Bridge monitoring
now: Importing
---

## Q12: Which rate do we keep?

- Needed: blocking

We have 1.5 TB.

- A: Keep 200 Hz.
- B: Keep 50 Hz.

Recommendation: B, because it fits.

## Q13: What is it called?

- Needed: whenever

It appears in the paper.

Recommendation: "Bridge records", as it says what is in it.
''';

void main() {
  late Directory home;
  late Process server;
  late Machine machine;
  late Decisions d;

  File file(String name) => File('${home.path}/$name');
  void write(String text) => file('bridge/QUESTION_TO_AUTHOR.md').writeAsStringSync(text);
  Entry entry() => d.projects.single;
  Question q(String id) => entry().project.questions.firstWhere((q) => q.id == id);
  LinkError? error() => d.state(machine.id).error;

  Future<Map<String, dynamic>> ask(Map<String, dynamic> request) async {
    final p = await Process.start(python, ['helper/pocket_decisions.py', 'app'], environment: {'HOME': home.path});
    p.stdin.write(jsonEncode(request));
    await p.stdin.close();
    return jsonDecode(await p.stdout.transform(utf8.decoder).join()) as Map<String, dynamic>;
  }

  Future<void> helper(List<String> args) async {
    final r = await Process.run(python, ['helper/pocket_decisions.py', ...args], environment: {'HOME': home.path});
    expect(r.exitCode, 0, reason: '${r.stderr}');
  }

  /// The answers the machine has, by question.
  Future<Map<String, dynamic>> there() async {
    final p = ((await ask({'op': 'list'}))['projects'] as List).single as Map;
    return {for (final q in p['questions'] as List) if ((q as Map)['answer'] != null) q['id'] as String: q['answer']};
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    home = Directory.systemTemp.createTempSync('pocket');
    Directory('${home.path}/bridge').createSync();
    write(questions);
    await helper(['add', '${home.path}/bridge']);
    server = await Process.start(python, ['test/fixtures/server.py', home.path]);
    unawaited(server.stderr.transform(utf8.decoder).forEach(printOnFailure));
    final port = await server.stdout.transform(utf8.decoder).transform(const LineSplitter()).firstWhere((l) => l.startsWith('PORT'));
    machine = Machine(id: 'm1', hostname: '127.0.0.1', port: int.parse(port.split(' ')[1]), username: 'me');
    file('keys').writeAsStringSync(publicLineFromPem(await Store.key()));
    d = Decisions();
    await d.load();
    await d.saveMachine(machine);
    await d.sync(machine.id);
    if (error() case final UnknownHost e) await e.trust();
    await d.sync(machine.id);
  });

  tearDown(() {
    d.dispose();
    server.kill();
    home.deleteSync(recursive: true);
  });

  test('shows the questions of the machine', () {
    expect(error(), isNull);
    expect(entry().project.name, 'Bridge monitoring');
    expect(entry().project.status, FileStatus.ok);
    expect(d.waiting(entry()).map((q) => q.id), ['Q12', 'Q13']);
    expect(q('Q12').options, {'A': 'Keep 200 Hz.', 'B': 'Keep 50 Hz.'});
    expect(q('Q12').recommended, {'B'});
  });

  test('a host key is trusted once, and a changed one is not', () async {
    expect(await Store.knownHosts(), contains('ssh-ed25519'));
    await Store.saveKnownHosts((await Store.knownHosts()).replaceFirst(RegExp(r'AAAA\S+'), generateEd25519().publicLine.split(' ')[1]));
    await d.sync(machine.id);
    final e = error();
    expect(e, isA<UnknownHost>());
    expect((e! as UnknownHost).changed, isTrue);
    await (e as UnknownHost).trust();
    await d.sync(machine.id);
    expect(error(), isNull);
    expect((await Store.knownHosts()).trim().split('\n'), hasLength(1));
  });

  test('says when the key is refused, or the helper is missing', () async {
    final keys = file('keys').readAsStringSync();
    file('keys').writeAsStringSync('');
    await d.sync(machine.id);
    expect(error(), isA<KeyRefused>());
    file('keys').writeAsStringSync(keys);
    file('nohelper').writeAsStringSync('');
    await d.sync(machine.id);
    expect(error(), isA<NoHelper>());
    expect(d.projects, hasLength(1), reason: 'the last overview stays');
  });

  test('something printed at login does no harm', () async {
    file('noise').writeAsStringSync('');
    await d.sync(machine.id);
    expect(error(), isNull);
  });

  test('an answer arrives, with its note', () async {
    await d.answer(entry(), q('Q12'), Reply.custom, 'Keep it all, "é" ☂\nreally');
    expect(d.standing(entry(), q('Q12')), Standing.waiting);
    await d.sync(machine.id);
    expect((await there())['Q12'], containsPair('note', 'Keep it all, "é" ☂\nreally'));
    expect(d.outbox, isEmpty);
    expect(d.standing(entry(), q('Q12')), Standing.answered);
    expect(d.waiting(entry()).single.id, 'Q13');
  });

  test('an answer is kept without a connection, also when the app is closed', () async {
    server.kill();
    await server.exitCode;
    await d.answer(entry(), q('Q12'), Reply.agree, '');
    await d.sync(machine.id);
    expect(error(), isNotNull);
    expect(d.standing(entry(), q('Q12')), Standing.waiting);
    d.dispose();
    d = Decisions();
    await d.load();
    expect(d.outbox.single.question, 'Q12');
    expect(d.standing(entry(), q('Q12')), Standing.waiting);
    // Back on the net, at another port as it happens.
    server = await Process.start(python, ['test/fixtures/server.py', home.path]);
    final port = await server.stdout.transform(utf8.decoder).transform(const LineSplitter()).firstWhere((l) => l.startsWith('PORT'));
    await d.saveMachine(Machine(id: 'm1', hostname: '127.0.0.1', port: int.parse(port.split(' ')[1]), username: 'me'));
    await d.sync(machine.id);
    await (error()! as UnknownHost).trust();
    await d.sync(machine.id);
    expect((await there()).keys, ['Q12']);
    expect(d.outbox, isEmpty);
  });

  test('an answer whose confirmation got lost is stored once', () async {
    file('deaf').writeAsStringSync('');
    await d.answer(entry(), q('Q12'), Reply.agree, '');
    final id = d.outbox.single.id;
    await d.sync(machine.id);
    if (d.outbox.isNotEmpty) await d.sync(machine.id);
    expect(d.outbox, isEmpty);
    final folder = Directory('${home.path}/.pocket-decisions').listSync(recursive: true).map((f) => f.path);
    expect(folder.where((p) => p.contains('/answers/')).map((p) => p.split('/').last), ['$id.json']);
  });

  test('a question that was reworded meanwhile comes back with the answer', () async {
    final before = q('Q12');
    write(questions.replaceFirst('1.5 TB', '3 TB'));
    await d.answer(entry(), before, Reply.custom, 'Buy storage');
    await d.sync(machine.id);
    expect(d.standing(entry(), q('Q12')), Standing.changed);
    expect(q('Q12').text, contains('3 TB'));
    expect(d.outbox.single.note, 'Buy storage');
    expect(await there(), isEmpty);
    await d.answer(entry(), q('Q12'), Reply.agree, '');
    await d.sync(machine.id);
    expect((await there())['Q12'], containsPair('reply', 'agree'));
    expect(d.outbox, isEmpty);
  });

  test('an answer to a question that was closed is not thrown away', () async {
    final before = q('Q13');
    await helper(['--file', '${home.path}/bridge/QUESTION_TO_AUTHOR.md', 'withdraw', 'Q13', 'moot']);
    await d.answer(entry(), before, Reply.custom, 'Call it Span');
    await d.sync(machine.id);
    expect(d.strays(entry()).single.note, 'Call it Span');
    await d.discard(d.strays(entry()).single);
    expect(await Store.outbox(), isEmpty);
  });

  test('an answer refused for now is sent again', () async {
    write(questions.replaceFirst('## Q13', '## Q12'));
    await d.answer(entry(), q('Q12'), Reply.agree, '');
    await d.sync(machine.id);
    expect(d.outbox.single.reason, isNotNull);
    write(questions);
    await d.sync(machine.id);
    expect(d.outbox, isEmpty);
    expect((await there()).keys, ['Q12']);
  });

  test('a newer answer takes the place of an older one', () async {
    await d.answer(entry(), q('Q12'), Reply.agree, '');
    await d.answer(entry(), q('Q12'), Reply.explain, 'Why?');
    expect(d.outbox.where((p) => p.question == 'Q12'), hasLength(1));
    await d.sync(machine.id);
    expect((await there())['Q12'], containsPair('reply', 'explain'));
  });

  test('sends a prompt, and takes it back', () async {
    await d.ask(entry(), 'update');
    await d.sync(machine.id);
    expect(d.outbox, isEmpty);
    expect(entry().project.asks.single.kind, 'update');
    final link = d.open(machine);
    addTearDown(link.close);
    final reply = await link.request({'op': 'cancel', 'project': entry().project.key, 'id': entry().project.asks.single.id});
    expect(reply['result'], 'cancelled');
    await d.sync(machine.id);
    expect(entry().project.asks, isEmpty);
  });

  test('a message arrives once, in the author\'s own words, and is read', () async {
    expect(d.takesMessages(entry()), isTrue);
    const words = 'Go on with the paper.\n\nFigures first: "wide" ones, 100 % — naïve 😀.';
    await d.write(entry(), ' $words ');
    await d.sync(machine.id);
    expect(d.outbox, isEmpty);
    expect(entry().project.asks.single, (id: entry().project.asks.single.id, kind: Pending.message, note: words, typed: false));
    // The machine has it, but its reply got lost: it is sent again.
    final again = Pending(id: entry().project.asks.single.id, machine: machine.id, project: entry().project.key, at: DateTime.now(), kind: Pending.message, note: words);
    final link = d.open(machine);
    addTearDown(link.close);
    expect((await link.request(again.request))['result'], 'stored');
    final r = await Process.run(python, ['helper/pocket_decisions.py', '--file', '${home.path}/bridge/QUESTION_TO_AUTHOR.md', 'answers'],
        environment: {'HOME': home.path, 'PYTHONIOENCODING': 'utf-8'}, stdoutEncoding: utf8);
    expect(r.stdout, contains('> ${words.replaceAll('\n\n', '\n>\n> ')}'));
    await d.sync(machine.id);
    expect(entry().project.asks, isEmpty);
    expect(entry().project.message!.note, words);
  });

  test('an answer to a project that was removed is shown as lost', () async {
    final e = entry(), question = q('Q12');
    await helper(['remove', '${home.path}/bridge']);
    await d.answer(e, question, Reply.custom, 'Yes');
    await d.sync(machine.id);
    expect(d.projects, isEmpty);
    expect(d.lost.single.note, 'Yes');
  });

  test('a connection that dies after login ends by itself', () async {
    var frozen = false;
    final proxy = await ServerSocket.bind('127.0.0.1', 0);
    addTearDown(proxy.close);
    proxy.listen((a) async {
      final b = await Socket.connect('127.0.0.1', machine.port);
      for (final (from, to) in [(a, b), (b, a)]) {
        to.done.ignore();
        from.listen((data) => frozen ? null : to.add(data), onError: (Object _) {}, onDone: () => frozen ? null : to.destroy());
      }
    });
    await Store.saveKnownHosts((await Store.knownHosts()).replaceAll(':${machine.port}', ':${proxy.port}'));
    d.dispose();
    d = Decisions(link: (m) => SshLink(m, patience: const Duration(seconds: 2)));
    await d.load();
    await d.saveMachine(Machine(id: 'm1', hostname: '127.0.0.1', port: proxy.port, username: 'me'));
    // Slow is not dead.
    file('drip').writeAsStringSync('');
    await d.sync(machine.id);
    expect(error(), isNull);
    unawaited(d.answer(entry(), q('Q12'), Reply.agree, ''));
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    frozen = true;
    for (var i = 0; i < 100 && d.state('m1').busy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect('${error()}', contains('did not answer in time'));
    expect(d.unsent(), hasLength(1));
    file('drip').deleteSync();
    frozen = false;
    await d.sync(machine.id);
    expect(error(), isNull);
    expect(d.outbox, isEmpty);
    expect((await there()).keys, ['Q12']);
  });

  test('a connection that went dead is left at once on coming back', () async {
    // Passes everything on, until it freezes.
    var frozen = false;
    final proxy = await ServerSocket.bind('127.0.0.1', 0);
    addTearDown(proxy.close);
    proxy.listen((a) async {
      if (frozen) return;
      final b = await Socket.connect('127.0.0.1', machine.port);
      for (final (from, to) in [(a, b), (b, a)]) {
        to.done.ignore();
        from.listen((data) => frozen ? null : to.add(data), onError: (Object _) {}, onDone: () => frozen ? null : to.destroy());
      }
    });
    await Store.saveKnownHosts((await Store.knownHosts()).replaceAll(':${machine.port}', ':${proxy.port}'));
    await d.saveMachine(Machine(id: 'm1', hostname: '127.0.0.1', port: proxy.port, username: 'me'));
    await d.sync(machine.id);
    expect(error(), isNull);
    for (final when in ['before login', 'in the reply']) {
      file('slow').writeAsStringSync('');
      frozen = when == 'before login';
      await d.answer(entry(), q('Q12'), Reply.custom, when);
      await Future<void>.delayed(const Duration(seconds: 1));
      frozen = true;
      expect(d.state('m1').busy, isTrue);
      file('slow').deleteSync();
      final clock = Stopwatch()..start();
      final again = d.syncAfresh();
      frozen = false;
      await again;
      expect(clock.elapsed, lessThan(const Duration(seconds: 6)), reason: when);
      expect(error(), isNull, reason: when);
      expect(d.outbox, isEmpty, reason: when);
      expect((await there())['Q12'], containsPair('note', when));
    }
  });

  test('while the app is on screen one login does, and a lost connection is made anew', () async {
    int logins() => file('logins').readAsLinesSync().length;
    final before = logins();
    d.keepConnections(true);
    for (var i = 0; i < 5; i++) {
      await d.look();
      expect(error(), isNull);
    }
    expect(logins(), before + 1);
    file('deaf').writeAsStringSync('');
    await d.look();
    expect(error(), isNull);
    expect(logins(), before + 2);
    // Also with something to send, which then arrives once.
    file('deaf').writeAsStringSync('');
    await d.answer(entry(), q('Q12'), Reply.agree, '');
    await d.sync(machine.id);
    expect((error(), d.outbox.length), (null, 0));
    expect((await there()).keys, ['Q12']);
    expect(logins(), before + 3);
    d.keepConnections(false);
    await d.look();
    await d.look();
    expect(logins(), before + 5);
  });

  test('a refused key is not tried again and again', () async {
    d.keepConnections(true);
    file('keys').writeAsStringSync('');
    final before = file('logins').readAsLinesSync().length;
    for (var i = 0; i < 10; i++) {
      await d.look();
    }
    expect(error(), isA<KeyRefused>());
    expect(file('logins').readAsLinesSync(), hasLength(before + 1));
  });

  test('so is one refused by hanging up, and it counts whatever it was for', () async {
    file('strict').writeAsStringSync('');
    final link = d.open(machine);
    addTearDown(link.close);
    await expectLater(link.request({'op': 'browse'}), throwsA(isA<KeyRefused>()));
    expect((await Store.refused()).values.single.times, 1);
    await d.look();
    expect(error(), isA<KeyRefused>());
    expect((await Store.refused()).values.single.times, 1);
    // Let in, but without the helper: that is no refusal.
    file('strict').deleteSync();
    file('nohelper').writeAsStringSync('');
    await d.sync(machine.id);
    expect(error(), isA<NoHelper>());
    expect(await Store.refused(), isEmpty);
    expect(d.leftAloneUntil(machine.id), isNull);
  });

  test('browses and chooses folders', () async {
    Directory('${home.path}/second/.git').createSync(recursive: true);
    final link = d.open(machine);
    addTearDown(link.close);
    final list = FolderList(await link.request({'op': 'browse'}));
    expect(list.folders.map((f) => (f.name, f.chosen, f.project)), [('bridge', true, false), ('second', false, true)]);
    expect((await link.request({'op': 'add', 'path': list.folders.last.path}))['result'], 'chosen');
    await d.sync(machine.id);
    expect(d.projects.map((e) => e.project.status), [FileStatus.ok, FileStatus.missing]);
  });

  test('the setup line lets in this phone for the helper only', () async {
    final line = setupLine(publicLineFromPem(await Store.key()));
    Directory('${home.path}/.ssh').createSync();
    file('.ssh/authorized_keys').writeAsStringSync('ssh-rsa AAAA other'); // without a line end
    final r = await Process.run('sh', ['-c', line], environment: {'HOME': home.path});
    expect(r.exitCode, 0);
    final lines = file('.ssh/authorized_keys').readAsLinesSync();
    expect(lines.first, 'ssh-rsa AAAA other');
    expect(lines.last, startsWith('restrict,command="~/.pocket-decisions/bin/pocket-decisions app" ssh-ed25519 AAAA'));
    expect(lines, hasLength(2));
  });

  test('the helper there is replaced by the one of this app', () async {
    // In place of the one that is published; the tests stand in for curl.
    Directory('${home.path}/bin').createSync();
    file('bin/curl').writeAsStringSync('#!/bin/sh\ncat "${Directory.current.path}/helper/pocket_decisions.py"\n');
    await Process.run('chmod', ['700', file('bin/curl').path]);
    expect(d.state(machine.id).overview!.outdated, isFalse);
    expect(d.state(machine.id).overview!.renews, isTrue);
    final change = (await d.renew(machine))!;
    expect(change.path, endsWith('/.claude/settings.json'));
    expect(change.change, contains('SessionStart'));
    expect(file('.pocket-decisions/bin/pocket-decisions').existsSync(), isFalse);
    expect(await d.renew(machine, seen: change), isNull);
    expect(file('.pocket-decisions/bin/pocket-decisions').readAsStringSync(), contains('RELEASE = "$helperRelease"'));
    expect(file('.claude/settings.json').readAsStringSync(), contains('hook wait'));
    expect(await d.renew(machine), isNull);
    file('bin/curl').writeAsStringSync('#!/bin/sh\necho "import os"\n');
    await expectLater(d.renew(machine), throwsA(isA<LinkError>().having((e) => e.message, 'message', contains('not the helper that belongs'))));
    expect(d.renewing(machine.id), isFalse);
  });

  test('drafts survive', () async {
    d.setDraft(entry(), 'Q12', Reply.explain, 'half a thou');
    await d.saveDrafts();
    d.dispose();
    d = Decisions();
    await d.load();
    expect((d.draft(entry(), 'Q12')!.reply, d.draft(entry(), 'Q12')!.note), (Reply.explain, 'half a thou'));
  });

  test('an outbox entry reads back as it was', () {
    final p = Pending(id: 'abc', machine: 'm', project: 'p', at: DateTime.utc(2026), question: 'Q1', title: 'T', wording: 'w', reply: Reply.explain, note: 'n', state: PendingState.changed, reason: 'r');
    expect(Pending.fromJson(jsonDecode(jsonEncode(p)) as Map<String, dynamic>).toJson(), p.toJson());
  });
}
