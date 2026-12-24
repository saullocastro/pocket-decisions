import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../models/overview.dart';
import 'decisions.dart';
import 'store.dart';

/// Which new questions the author wants to be told of.
enum NotifyAbout {
  nothing('Off'),
  blocking('Blocking'),
  all('All');

  const NotifyAbout(this.label);
  final String label;

  static NotifyAbout of(Object? v) => values.firstWhere((n) => n.name == v, orElse: () => nothing);
}

/// The one notification of the app, in the phone's own words.
abstract class Notices {
  /// Tests: stands in for the phone.
  static Notices phone = PhoneNotices();

  /// Asks the author, if the phone wants that; whether they may be shown.
  Future<bool> allowed();

  /// The same, without asking.
  Future<bool> permitted();

  /// Whether it is there: the author may have swiped it away.
  Future<bool> showing();

  /// Takes the place of the one before, if there is one. A [quiet] one makes
  /// no sound.
  Future<void> show(String title, String text, {required bool quiet});
  Future<void> clear();
}

class PhoneNotices implements Notices {
  static const _id = 1;
  final _plugin = FlutterLocalNotificationsPlugin();
  Future<void>? _ready;

  Future<void> _start() => _ready ??= _plugin.initialize(
        settings: const InitializationSettings(android: AndroidInitializationSettings('ic_notice')),
      );

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  @override
  Future<bool> allowed() async {
    await _start();
    return await _android?.requestNotificationsPermission() ?? false;
  }

  @override
  Future<bool> permitted() async => await _android?.areNotificationsEnabled() ?? false;

  @override
  Future<bool> showing() async => (await _plugin.getActiveNotifications()).any((n) => n.id == _id);

  @override
  Future<void> show(String title, String text, {required bool quiet}) async {
    await _start();
    await _plugin.show(
      id: _id,
      title: title,
      body: text,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'questions',
          'Questions',
          channelDescription: 'New questions, and projects where Claude has stopped',
          silent: quiet,
          styleInformation: BigTextStyleInformation(text),
        ),
      ),
    );
  }

  @override
  Future<void> clear() async {
    await _start();
    await _plugin.cancel(id: _id);
  }
}

/// What waits for the author: a question, or without one, a session that has
/// stopped.
typedef _Matter = (Entry, Question?);

/// Tells the author of new questions and of sessions that stop, each once.
class Herald {
  static Future<void>? _last;

  /// One after the other: each goes by what the one before has saved.
  static Future<void> _next(Future<void> Function() step) {
    final before = _last;
    late final Future<void> mine;
    mine = () async {
      try {
        await before;
      } catch (_) {} // was told to who asked for it
      try {
        await step();
      } finally {
        if (identical(_last, mine)) _last = null;
      }
    }();
    return _last = mine;
  }

  /// Compares what waits for the author with what they were told before.
  /// While they look at the app, all of it is [seen], and nothing is said.
  static Future<void> tell(Decisions d, {required bool seen}) =>
      _next(() => _tell(d, seen: seen));

  /// Takes the notification away, and forgets what was told.
  static Future<void> hush() => _next(() async {
        await Notices.phone.clear();
        await Store.saveTold((told: {}, seen: {}, shown: null));
      });

  static Future<void> _tell(Decisions d, {required bool seen}) async {
    final about = await Store.notifyAbout(), stops = await Store.notifyStops();
    if (about == NotifyAbout.nothing && !stops) return;
    // Nothing counts as told of while the phone doesn't let it be shown.
    if (!seen && !await Notices.phone.permitted()) return;
    final before = await Store.told();
    final waiting = <String, _Matter>{};
    for (final e in d.projects) {
      if (d.yourTurn(e)) waiting['${e.machine.id}/${e.project.key}$_turn${e.project.session!.turn}'] = (e, null);
      for (final q in d.waiting(e)) {
        waiting[_key(d, e, q)] = (e, q);
      }
    }
    // While a file has mistakes, its questions may be missing for a moment:
    // they aren't new when they are back.
    final unsure = {
      for (final e in d.projects)
        if (e.project.status != FileStatus.ok) '${e.machine.id}/${e.project.key}/': {for (final q in e.project.questions) q.id},
    };
    bool missing(String key) => unsure.entries.any((e) =>
        key.startsWith(e.key) && !e.value.contains(key.substring(e.key.length).split('/').first.replaceFirst('!', '')));
    // A turn stays told: it is the same one again after a dialog, or after a
    // message that was taken back.
    final turns = [for (final e in d.projects) '${e.machine.id}/${e.project.key}$_turn'];
    Iterable<String> latest(Set<String> keys) sync* {
      for (final t in turns) {
        final of = keys.where((k) => k.startsWith(t)).toList()..sort();
        yield* of.skip(of.length > 5 ? of.length - 5 : 0);
      }
    }

    bool kept(String key) => !key.contains(_turn) && (
        waiting.containsKey(key) || key.endsWith('!') && waiting.containsKey(key.substring(0, key.length - 1)) || missing(key));
    final of = {
      for (final e in waiting.entries)
        if (switch (e.value.$2) {
          null => stops,
          final q => about == NotifyAbout.all || about == NotifyAbout.blocking && q.needed == Needed.blocking,
        })
          e.key: e.value,
    };
    final told = {...before.told.where(kept), ...latest(before.told)}, seenNow = {...before.seen.where(kept), ...latest(before.seen)};
    if (seen) {
      told.addAll(waiting.keys);
      seenNow.addAll(waiting.keys);
    }
    final news = of.keys.where((k) => !_has(told, k)).toList();
    final unseen = [for (final e in of.entries) if (!_has(seenNow, e.key)) e.value];
    final words = unseen.isEmpty ? null : _words(d, unseen);
    if (words == null) {
      if (before.shown != null) await Notices.phone.clear();
    } else if (news.isNotEmpty || before.shown == null || before.shown != '$words' && await Notices.phone.showing()) {
      // Without news it is one that was taken away above, too early, or one
      // that changes. The author may have swiped that away, though.
      await Notices.phone.show(words.$1, words.$2, quiet: news.isEmpty);
    }
    final next = (told: told..addAll(news), seen: seenNow, shown: words == null ? null : '$words');
    if (!_same(before, next)) await Store.saveTold(next);
  }

  /// Between a project and the turn that Claude stopped at.
  static const _turn = '/turn/';

  /// What makes a question a new one. One that waits again after an answer,
  /// or that has become blocking, is told of again.
  static String _key(Decisions d, Entry e, Question q) => '${e.machine.id}/${e.project.key}/${q.id}'
      '${d.standing(e, q) == Standing.changed ? '/${q.wording}' : ''}'
      '${q.needed == Needed.blocking ? '!' : ''}';

  /// One that was blocking before isn't new for being less urgent.
  static bool _has(Set<String> keys, String key) => keys.contains(key) || keys.contains('$key!');

  static bool _same(Told a, Told b) =>
      a.shown == b.shown &&
      a.told.length == b.told.length &&
      a.told.containsAll(b.told) &&
      a.seen.length == b.seen.length &&
      a.seen.containsAll(b.seen);

  static (String, String) _words(Decisions d, List<_Matter> found) {
    String count(Iterable<Question> q) {
      final blocking = q.where((q) => q.needed == Needed.blocking).length;
      return blocking == 0 ? '' : ', $blocking blocking';
    }

    final byProject = <String, List<_Matter>>{};
    for (final f in found) {
      (byProject[d.nameOf(f.$1)] ??= []).add(f);
    }
    final questions = found.map((f) => f.$2).nonNulls, n = questions.length, stopped = found.length - n;
    final projects = stopped == 1 ? '1 project' : '$stopped projects';
    // Neither what they ask nor what Claude said: the phone may show this
    // while it is locked.
    String line(List<_Matter> of) {
      final asked = of.map((f) => f.$2).nonNulls;
      return [
        if (asked.isNotEmpty) '${asked.length}${count(asked)}',
        for (final f in of)
          if (f.$2 == null) stoppedAs(f.$1.project),
      ].join('. ');
    }

    return (
      n == 0
          ? 'Claude has stopped in $projects'
          : '${n == 1 ? '1 question waits' : '$n questions wait'} for you${count(questions)}'
                '${stopped == 0 ? '' : '. Claude has stopped in $projects'}',
      [for (final p in byProject.entries) '${p.key}: ${line(p.value)}'].join('\n'),
    );
  }
}
