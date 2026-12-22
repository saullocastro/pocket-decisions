import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_decisions/models/overview.dart';
import 'package:pocket_decisions/services/background.dart';
import 'package:pocket_decisions/services/decisions.dart';
import 'package:pocket_decisions/services/link.dart';
import 'package:pocket_decisions/services/notices.dart';
import 'package:pocket_decisions/services/store.dart';

import 'fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeMachine fake;
  late FakeNotices phone;

  void ask(List<Map<String, dynamic>> questions, {String status = 'ok'}) =>
      fake.projects = [project('bridge', 'Bridge monitoring', questions: questions, more: {'status': status})];

  /// What one look finds, by an app that was started anew.
  Future<void> look({bool seen = false}) async {
    final d = Decisions(link: (_) => fake);
    await d.load();
    await d.syncAll();
    await Herald.tell(d, seen: seen);
    await d.end();
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({'notify': 'all'});
    await Store.saveMachines([lab]);
    fake = FakeMachine();
    Notices.phone = phone = FakeNotices();
    ask([question('Q1', 'First?')]);
  });

  group('the notification', () {
    test('tells of each question once, and not what it asks', () async {
      await look();
      expect(phone.said, ['1 question waits for you|Bridge monitoring: 1']);
      await look();
      expect(phone.said, hasLength(1));
      ask([question('Q1', 'First?'), question('Q2', 'Second?', needed: 'blocking')]);
      await look();
      expect(phone.said.last, '2 questions wait for you, 1 blocking|Bridge monitoring: 2, 1 blocking');
      expect(phone.quiet, [false, false]);
    });

    test('says nothing of what was seen in the app', () async {
      await look(seen: true);
      ask([question('Q1', 'First?'), question('Q2', 'Second?')]);
      await look();
      expect(phone.said, ['1 question waits for you|Bridge monitoring: 1']);
      await look(seen: true);
      expect(phone.cleared, 1);
      await look();
      expect(phone.said, hasLength(1));
    });

    test('goes once nothing waits any more, and follows quietly', () async {
      ask([question('Q1', 'First?'), question('Q2', 'Second?')]);
      await look();
      ask([question('Q2', 'Second?')]);
      await look();
      expect(phone.said.last, '1 question waits for you|Bridge monitoring: 1');
      expect(phone.quiet, [false, true]);
      ask([]);
      await look();
      expect((phone.said.length, phone.cleared), (2, 1));
      await look();
      expect(phone.cleared, 1);
    });

    test('only blocking ones, if so wanted, also those that become it', () async {
      await Store.setNotifyAbout(NotifyAbout.blocking);
      await look();
      expect(phone.said, isEmpty);
      ask([question('Q1', 'First?', needed: 'blocking')]);
      await look();
      expect(phone.said, ['1 question waits for you, 1 blocking|Bridge monitoring: 1, 1 blocking']);
    });

    test('a question that became blocking is told of again, not one that is less urgent', () async {
      await look(seen: true);
      ask([question('Q1', 'First?', needed: 'blocking')]);
      await look();
      expect(phone.said, hasLength(1));
      ask([question('Q1', 'First?', needed: 'whenever')]);
      await look();
      expect(phone.quiet, [false, true]);
    });

    test('one that waits again after an answer is new', () async {
      Map<String, dynamic> answered(String stands) => question('Q1', 'First?', more: {
            'answer': {'id': 'a1', 'reply': 'agree', 'note': '', 'stands': stands},
          });
      await look(seen: true);
      ask([answered('open')]);
      await look();
      expect(phone.said, isEmpty);
      ask([answered('changed')]);
      await look();
      expect(phone.said, hasLength(1));
      // Also if it was answered and reworded between two looks.
      ask([question('Q1', 'First?')]);
      await look(seen: true);
      ask([answered('changed')]);
      await look();
      expect(phone.said, hasLength(2));
    });

    test('questions that are missing while the file is mended are not new after', () async {
      await look(seen: true);
      ask([], status: 'problems');
      await look();
      ask([question('Q1', 'First?')]);
      await look();
      expect(phone.said, isEmpty);
      // Gone from a proper file, its number may be there again.
      ask([]);
      await look();
      ask([question('Q1', 'First?')]);
      await look();
      expect(phone.said, hasLength(1));
    });

    test('nothing at all when it is off, or for a machine that is not there', () async {
      fake.error = LinkError('Could not reach it.');
      await look();
      fake.error = null;
      ask([question('Q1', 'First?', needed: 'blocking')]);
      await Store.setNotifyAbout(NotifyAbout.nothing);
      await look();
      expect(phone.said, isEmpty);
      expect(phone.cleared, 0);
    });

    test('one that fails does not keep the next from it', () async {
      phone.broken = true;
      final d = Decisions(link: (_) => fake);
      await d.load();
      await d.syncAll();
      final first = expectLater(Herald.tell(d, seen: false), throwsStateError), second = Herald.tell(d, seen: false);
      await first;
      await second;
      expect(phone.said, hasLength(1));
      await d.end();
    });

    test('what was told can be lost without harm', () async {
      FlutterSecureStorage.setMockInitialValues({'notify': 'all', 'told_v1': '{"told": 5'});
      await Store.saveMachines([lab]);
      await look();
      expect(phone.said, hasLength(1));
    });
  });

  group('a check in the background', () {
    BackgroundCheck check() => BackgroundCheck(() => Decisions(link: (_) => fake));

    test('sends what waits, and tells of new questions', () async {
      fake.error = LinkError('Could not reach it.');
      final d = Decisions(link: (_) => fake);
      await d.load();
      ask([question('Q1', 'First?')]);
      fake.error = null;
      await d.syncAll();
      fake.error = LinkError('Could not reach it.');
      await d.answer(d.projects.single, d.projects.single.project.questions.single, Reply.agree, '');
      await d.end();
      fake
        ..error = null
        ..asked.clear();
      ask([question('Q2', 'Second?')]);
      await check().run();
      expect(fake.asked.map((r) => r['op']), ['answer', 'list']);
      expect(phone.said, hasLength(1));
      expect(await Store.outbox(), isEmpty);
    });

    test('does nothing when it is off', () async {
      await Store.setNotifyAbout(NotifyAbout.nothing);
      await check().run();
      expect(fake.asked, isEmpty);
    });

    test('leaves it to the app if that is there', () async {
      var asked = 0;
      final going = Completer<void>();
      await Turns.appStarts(() {
        asked++;
        return going.future;
      });
      var over = false;
      final run = check().run().then((_) => over = true);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect((asked, over), (1, false));
      going.complete();
      await run;
      expect(fake.asked, isEmpty);
      Turns.appEnds();
    });

    test('is not kept from it by an app that is gone', () async {
      final gone = ReceivePort();
      IsolateNameServer.registerPortWithName(gone.sendPort, 'pocket-decisions-app');
      gone.close();
      await check().run();
      expect(phone.said, hasLength(1));
      Turns.appEnds();
    });

    test('makes way for the app when that starts', () async {
      fake.hold = Completer();
      final run = check().run();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(fake.asked, hasLength(1));
      await Turns.appStarts(() async {});
      // It is over by now, and has told nothing.
      expect(fake.hungUp, 1);
      expect(IsolateNameServer.lookupPortByName('pocket-decisions-check'), isNull);
      expect(phone.said, isEmpty);
      await run;
      Turns.appEnds();
    });

    test('that Android stops ends soon', () async {
      // What was there before is not told of: the check found nothing new.
      await Store.setNotifyAbout(NotifyAbout.nothing);
      await look();
      await Store.setNotifyAbout(NotifyAbout.all);
      fake.hold = Completer();
      final c = check(), run = c.run();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await c.stop();
      await run.timeout(const Duration(seconds: 1));
      expect(phone.said, isEmpty);
    });
  });
}
