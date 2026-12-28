import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_decisions/models/machine.dart';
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

    group('where Claude has stopped', () {
      void stands({String turn = 't1', String state = 'idle', String? work, List<Map<String, dynamic>> questions = const [], String status = 'ok'}) => fake.projects = [
            project('bridge', 'Bridge monitoring', questions: questions, more: {'session': stopped(turn: turn, state: state), 'work': work, 'status': status}),
            project('paper', 'Paper', more: {'session': stopped(state: 'working')}),
          ];

      setUp(() => Store.setNotifyStops(true));

      test('is told of once each time, and not what Claude said', () async {
        await Store.setNotifyAbout(NotifyAbout.nothing);
        stands(questions: [question('Q1', 'First?')]);
        await look();
        await look();
        expect(phone.said, ['Claude has stopped in 1 project|Bridge monitoring: Has stopped']);
        stands(state: 'working', turn: 't2');
        await look();
        expect(phone.cleared, 1);
        stands(turn: 't2', work: 'finished');
        await look();
        expect(phone.said.last, 'Claude has stopped in 1 project|Bridge monitoring: Finished');
        stands(turn: 't3', state: 'asking');
        await look();
        expect(phone.said.last, 'Claude has stopped in 1 project|Bridge monitoring: Waits in its session');
        expect(phone.quiet, [false, false, false]);
        // The dialog is closed: that turn ended long ago.
        stands(turn: 't2', work: 'finished');
        await look();
        expect(phone.quiet, [false, false, false, true]);
      });

      test('is not told of again after a message that was taken back', () async {
        stands();
        await look(seen: true);
        fake.projects.first['asks'] = [{'id': 'abcdef', 'kind': 'message', 'note': 'Go on.', 'at': '', 'typed': false}];
        await look();
        fake.projects.first['asks'] = <Object>[];
        await look();
        expect(phone.said, isEmpty);
      });

      test('is remembered for the latest turns only, and while there is a project', () async {
        for (var i = 1; i < 10; i++) {
          stands(turn: 't$i');
          await look();
        }
        final told = (await Store.told()).told;
        expect(told, hasLength(6));
        expect(told, containsAll(['m1/bridge/turn/t9', 'm1/bridge/turn/t8']));
        fake.projects = [];
        await look();
        expect((await Store.told()).told, isEmpty);
      });

      test('is told of beside the questions', () async {
        stands(questions: [question('Q1', 'First?', needed: 'blocking')]);
        fake.projects.last['session'] = stopped(turn: 'p1');
        await look();
        expect(phone.said, ['1 question waits for you, 1 blocking. Claude has stopped in 2 projects|Bridge monitoring: 1, 1 blocking. Has stopped\nPaper: Has stopped']);
      });

      test('is not told of when that is off, or was seen, or left', () async {
        await Store.setNotifyStops(false);
        stands();
        await look();
        await Store.setNotifyStops(true);
        await look(seen: true);
        await look();
        expect(phone.said, isEmpty);
        stands(turn: 't2');
        final d = Decisions(link: (_) => fake);
        await d.load();
        await d.syncAll();
        await d.setAside(d.projects.firstWhere((e) => e.project.key == 'bridge'), true);
        await d.end();
        await look();
        expect(phone.said, isEmpty);
      });

      test('in a file with mistakes is taken away once it goes on', () async {
        stands(status: 'problems');
        await look();
        stands(status: 'problems', state: 'working');
        await look();
        expect((phone.said.length, phone.cleared, phone.there), (1, 1, false));
      });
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

    test('one that was taken away while a file was mended comes back, quietly', () async {
      ask([question('Q1', 'First?', needed: 'blocking')]);
      await look();
      ask([], status: 'problems');
      await look();
      expect(phone.cleared, 1);
      ask([question('Q1', 'First?', needed: 'blocking')]);
      await look();
      await look();
      expect((phone.said.length, phone.there), (2, true));
      expect(phone.quiet, [false, true]);
    });

    test('in a file with mistakes, one that waits again after an answer is new', () async {
      Map<String, dynamic> q(bool answered) => question('Q1', 'First?', more: {
            if (answered) 'answer': {'id': 'a1', 'reply': 'explain', 'note': '', 'stands': 'open'},
          });
      ask([q(false)], status: 'problems');
      await look(seen: true);
      ask([q(true)], status: 'problems');
      await look();
      ask([q(false)], status: 'problems');
      await look();
      expect(phone.said, hasLength(1));
    });

    test('one that was swiped away comes back only with something new', () async {
      ask([question('Q1', 'First?'), question('Q2', 'Second?')]);
      await look();
      phone.there = false;
      ask([question('Q2', 'Second?')]);
      await look();
      expect(phone.said, hasLength(1));
      ask([question('Q2', 'Second?'), question('Q3', 'Third?')]);
      await look();
      expect(phone.said, hasLength(2));
    });

    test('what the phone kept back is told of once it may be', () async {
      phone.allows = false;
      await look();
      expect(phone.said, isEmpty);
      phone.allows = true;
      await look();
      expect(phone.said, hasLength(1));
    });

    test('one goes by what the one before has kept', () async {
      final d = Decisions(link: (_) => fake);
      await d.load();
      await d.syncAll();
      await Future.wait([Herald.tell(d, seen: false), Herald.tell(d, seen: false)]);
      expect(phone.said, hasLength(1));
      await d.end();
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

    test('leaves a machine alone that refused the key, and the app knows of it', () async {
      final m = (await Store.machines()).single;
      fake.error = KeyRefused(m)..before = true;
      for (var i = 0; i < 4; i++) {
        await check().run();
      }
      expect(fake.asked, hasLength(1));
      final d = Decisions(link: (_) => fake);
      await d.load();
      expect(d.state(m.id).error, isA<KeyRefused>());
      await d.look();
      expect(fake.asked, hasLength(1));
      // Another address is another matter.
      fake.error = null;
      await d.saveMachine(Machine(id: m.id, hostname: 'other', username: 'ada'));
      await d.sync(m.id);
      expect(d.state(m.id).error, isNull);
      expect(await Store.refused(), isEmpty);
      await d.end();
    });

    test('looks also if only sessions that stop are wanted', () async {
      await Store.setNotifyAbout(NotifyAbout.nothing);
      await Store.setNotifyStops(true);
      fake.projects = [project('bridge', 'Bridge monitoring', more: {'session': stopped()})];
      await BackgroundCheck(() => Decisions(link: (_) => fake)).run();
      expect(phone.said, hasLength(1));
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

    test('does not wait for an app that is gone when a new one starts', () async {
      final to = ReceivePort(), said = StreamIterator(to);
      final gone = await Isolate.spawn(_dies, (to.sendPort, 'pocket-decisions-app'));
      await said.moveNext();
      final run = check().run();
      await said.moveNext(); // it said that it does the check
      gone.kill(priority: Isolate.immediate);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final took = Stopwatch()..start();
      await Turns.appStarts(() async {});
      expect(took.elapsed, lessThan(const Duration(seconds: 1)));
      await run;
      expect(fake.asked, isEmpty);
      Turns.appEnds();
      to.close();
    });

    test('that is gone does not hold up the app for long, and only once', () async {
      final before = Turns.limit;
      Turns.limit = const Duration(milliseconds: 300);
      addTearDown(() => Turns.limit = before);
      final to = ReceivePort(), said = StreamIterator(to);
      final gone = await Isolate.spawn(_dies, (to.sendPort, 'pocket-decisions-check'));
      await said.moveNext();
      final start = Turns.appStarts(() async {});
      await said.moveNext();
      gone.kill(priority: Isolate.immediate);
      await start.timeout(const Duration(seconds: 2));
      // Now it doesn't even say that it is there.
      await Turns.appStarts(() async {});
      expect(IsolateNameServer.lookupPortByName('pocket-decisions-check'), isNull);
      Turns.appEnds();
      to.close();
    });

    test('that Android stops while it tells ends once that is kept', () async {
      final going = phone.hold = Completer();
      final c = check();
      unawaited(c.run());
      while (phone.said.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      var over = false;
      final stop = c.stop().then((_) => over = true);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(over, isFalse);
      going.complete();
      await stop;
      expect((await Store.told()).told, hasLength(1));
    });

    test('that Android stops ends also if the phone never answers', () async {
      final before = Turns.limit;
      Turns.limit = const Duration(milliseconds: 400);
      addTearDown(() => Turns.limit = before);
      phone.hold = Completer();
      final c = check();
      unawaited(c.run());
      while (phone.said.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await c.stop().timeout(const Duration(seconds: 2));
      phone.hold!.complete();
      await c.run();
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

/// Stands in for the app or a check that says it is there, and no more.
void _dies((SendPort, String) of) {
  final port = ReceivePort();
  IsolateNameServer.removePortNameMapping(of.$2);
  IsolateNameServer.registerPortWithName(port.sendPort, of.$2);
  port.listen((from) {
    (from as SendPort).send('here');
    of.$1.send('asked');
  });
  of.$1.send('there');
}
