import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:workmanager/workmanager.dart';

import 'decisions.dart';
import 'notices.dart';
import 'store.dart';

/// Where Android starts the app without its screens, now and then.
@pragma('vm:entry-point')
void backgroundCheck() {
  DartPluginRegistrant.ensureInitialized();
  final check = BackgroundCheck(Decisions.new);
  Workmanager().executeTask((_, _) async {
    try {
      await check.run().timeout(const Duration(minutes: 5), onTimeout: check.stop);
    } catch (e) {
      debugPrint('The check in the background failed: $e');
    }
    return true; // the next one comes anyway
  }, onTaskStopped: (_, _) => check.stop());
}

/// Has Android check for questions, and send what waits, while the app is
/// closed.
class Background {
  static const _name = 'check';

  /// An iPhone lets only few apps do this, and seldom.
  static bool get possible => debugPossible ?? Platform.isAndroid;

  @visibleForTesting
  static bool? debugPossible;

  /// Tests: stands in for Android's schedule.
  @visibleForTesting
  static Future<void> Function(bool on)? debugSchedule;

  static Future<void> schedule(bool on) async {
    if (debugSchedule != null) return debugSchedule!(on);
    // After an update of the app too: Android has to know where it starts.
    if (on) await Workmanager().initialize(backgroundCheck);
    await (on
        ? Workmanager().registerPeriodicTask(
            _name,
            _name,
            frequency: const Duration(minutes: 15), // no more often, says Android
            constraints: Constraints(networkType: NetworkType.connected),
            existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
          )
        : Workmanager().cancelByUniqueName(_name));
  }
}

/// The app and a check in the background are two programs with the same
/// storage: only one of them may use it at a time. While the app is there,
/// also out of sight, it does the check itself; a check that is under way
/// when the app starts makes way.
class Turns {
  static const _app = 'pocket-decisions-app', _check = 'pocket-decisions-check';

  /// How long the other one has to say that it is there.
  static const _patience = Duration(seconds: 3);
  static ReceivePort? _port;

  /// The app is there from now on, and has the storage to itself when this
  /// returns. Asked to, it does the [check].
  static Future<void> appStarts(Future<void> Function() check) async {
    _port?.close();
    final port = _port = ReceivePort()
      ..listen((from) async {
        if (from is! SendPort) return;
        from.send('here');
        try {
          await check();
        } catch (e) {
          debugPrint('The check failed: $e');
        } finally {
          from.send('done');
        }
      });
    _register(port, _app);
    final other = IsolateNameServer.lookupPortByName(_check);
    if (other != null) await _ask(other, _patience);
  }

  @visibleForTesting
  static void appEnds() {
    _port?.close();
    _port = null;
    IsolateNameServer.removePortNameMapping(_app);
  }

  /// Runs [check], unless the app is there to do it. [stop] has to make it
  /// end soon.
  static Future<void> checkStarts(Future<void> Function() check, Future<void> Function() stop) async {
    final over = Completer<void>();
    var stopped = false;
    final port = ReceivePort()
      ..listen((from) async {
        if (from is! SendPort) return;
        from.send('here');
        stopped = true;
        unawaited(stop());
        await over.future;
        from.send('done');
      });
    // First this, then the look for the app, which does it the other way
    // around: at least one of them sees the other.
    _register(port, _check);
    try {
      final app = IsolateNameServer.lookupPortByName(_app);
      if (app != null && await _ask(app, _patience)) return;
      if (!stopped) await check();
    } finally {
      over.complete();
      if (IsolateNameServer.lookupPortByName(_check) == port.sendPort) IsolateNameServer.removePortNameMapping(_check);
      port.close();
    }
  }

  static void _register(ReceivePort port, String name) {
    IsolateNameServer.removePortNameMapping(name);
    IsolateNameServer.registerPortWithName(port.sendPort, name);
  }

  /// Whether the other one was there; if so, once it has done its part. One
  /// that is gone may have left its name behind.
  static Future<bool> _ask(SendPort other, Duration patience) async {
    final port = ReceivePort();
    final here = Completer<bool>(), done = Completer<void>();
    port.listen((m) {
      if (!here.isCompleted) here.complete(true);
      if (m == 'done' && !done.isCompleted) done.complete();
    });
    try {
      other.send(port.sendPort);
      if (!await here.future.timeout(patience, onTimeout: () => false)) return false;
      await done.future.timeout(const Duration(minutes: 4), onTimeout: () {});
      return true;
    } finally {
      port.close();
    }
  }
}

/// One check without the app's screens.
class BackgroundCheck {
  BackgroundCheck(this._make);

  final Decisions Function() _make;
  Decisions? _decisions;
  bool _stopped = false;

  Future<void> run() => Turns.checkStarts(_run, stop);

  Future<void> _run() async {
    if (_stopped || await Store.notifyAbout() == NotifyAbout.nothing) return;
    final d = _decisions = _make();
    try {
      await d.load();
      if (_stopped) return;
      await d.syncAll();
      if (!_stopped) await Herald.tell(d, seen: false);
    } finally {
      _decisions = null;
      await d.end();
    }
  }

  Future<void> stop() async {
    _stopped = true;
    await _decisions?.end();
  }
}
