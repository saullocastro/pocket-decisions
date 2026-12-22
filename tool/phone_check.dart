/// The app as it is, set up for the check on a phone: tool/phone_check.py
/// builds and drives it. Never part of a release.
library;

import 'package:flutter/widgets.dart';
import 'package:pocket_decisions/main.dart' as app;
import 'package:pocket_decisions/models/machine.dart';
import 'package:pocket_decisions/services/decisions.dart';
import 'package:pocket_decisions/services/keys.dart';
import 'package:pocket_decisions/services/link.dart';
import 'package:pocket_decisions/services/notices.dart';
import 'package:pocket_decisions/services/store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if ((await Store.machines()).isEmpty) await _setUp();
  await app.main();
}

Future<void> _setUp() async {
  debugPrint('PHONE KEY ${publicLineFromPem(await Store.key())}');
  final machine = Machine(id: 'm1', label: 'lab', hostname: '127.0.0.1', port: 2222, username: 'me');
  final d = Decisions();
  await d.load();
  await d.saveMachine(machine);
  while (true) {
    await d.sync(machine.id);
    final error = d.state(machine.id).error;
    if (error == null) break;
    debugPrint('PHONE WAITS $error');
    if (error case final UnknownHost e) await e.trust();
    await Future<void>.delayed(const Duration(seconds: 1));
  }
  await d.end();
  debugPrint('PHONE ALLOWED ${await Notices.phone.allowed()}');
  await Store.setNotifyAbout(NotifyAbout.all);
}
