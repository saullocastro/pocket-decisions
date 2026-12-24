// ignore_for_file: invalid_use_of_visible_for_testing_member
// Pictures of the screens, with made-up projects:
//
//   flutter test tool/screenshots_test.dart     writes build/shots/*.png
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show TextField;
import 'package:pocket_decisions/services/background.dart';
import 'package:pocket_decisions/services/link.dart';
import 'package:pocket_decisions/version.dart';

import '../test/fake.dart';

Future<void> font(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final f in files) {
    loader.addFont(File(f).readAsBytes().then(ByteData.sublistView));
  }
  await loader.load();
}

String ago(int hours) => DateTime.now().toUtc().subtract(Duration(hours: hours)).toIso8601String();

void main() {
  setUpAll(() async {
    final root = Platform.environment['FLUTTER_ROOT'] ?? '/opt/flutter';
    final fonts = '$root/bin/cache/artifacts/material_fonts';
    await font('Roboto', [for (final w in ['Regular', 'Medium', 'Bold']) '$fonts/Roboto-$w.ttf']);
    await font('MaterialIcons', ['$fonts/MaterialIcons-Regular.otf']);
    await font('monospace', ['/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf']);
    Directory('build/shots').createSync(recursive: true);
  });

  testWidgets('screens', (tester) async {
    Future<void> shot(String name) async {
      await tester.pumpAndSettle();
      final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
      await tester.runAsync(() async {
        final image = await layer.toImage(Offset.zero & (tester.view.physicalSize));
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File('build/shots/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }

    final fake = FakeMachine();
    var d = await start(tester, fake, machines: []);
    await shot('01-empty');
    await end(tester, d);

    fake.projects = [
      project('bridge', 'Bridge monitoring', more: {
        'topic': 'data pipeline',
        'now': 'Importing the 2025 sensor data, 12 of 30 files done',
        'session': stopped(state: 'working'),
        'recent': [
          {'id': 'x', 'question': 'Q9', 'title': 'May the old import script go?', 'reply': 'agree', 'note': '', 'how': 'applied', 'what': 'Removed it, and its tests.'},
        ],
      }, questions: [
        archive(),
        question('Q13', 'What should the public dataset be called?', needed: 'whenever'),
        question('Q14', 'Do we drop the two sensors that failed in March?', more: {
          'answer': {'id': 'a', 'reply': 'agree', 'note': '', 'stands': 'current', 'typed': true, 'delivered': true},
        }),
        question('Q15', 'Is a weekly report enough?', more: {
          'answer': {'id': 'b', 'reply': 'custom', 'note': 'Daily', 'stands': 'changed', 'typed': true, 'delivered': true},
        }),
      ]),
      project('viewer', 'Mesh viewer', more: {
        'work': 'finished', 'now': 'All three milestones are done', //
        'message': {'id': 'm', 'note': 'Yes, go on with the export, STL first.', 'at': '', 'read': ago(5)},
        'session': stopped(
          since: ago(2),
          said: 'The export works for **STL** and **PLY**, and all 84 tests pass.\n\n## What changed\n\n- `export.py` writes both formats\n- The menu has *Export*\n\n'
              'Next I could add colours to PLY, or start on the measuring tool. Which one first?',
        ),
      }),
      project('mesh', 'Mesh generator', more: {'session': stopped(state: 'asking', since: ago(1), dialog: 'permission prompt', said: null)}),
      project('study', 'Parameter study', more: {'session': stopped(state: 'background', since: ago(3))}),
      project('paper', 'Buckling paper', more: {
        'status': 'older', 'prompt': 'convert', //
        'session': {'running': true, 'state': 'idle', 'turn': null, 'dir': '/home/ada/paper', 'zellij': 'writing', 'tab': 'paper'},
      }),
      project('solver', 'Solver speed-up', more: {'status': 'missing', 'prompt': 'start', 'session': null}),
    ];
    d = await start(tester, fake);
    await shot('02-home');
    await tester.tap(find.byTooltip('Where it runs').first);
    await shot('03-info');
    await tester.tapAt(const Offset(200, 40));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Bridge monitoring'));
    await shot('04-project');
    await tester.tap(find.textContaining('sampling rate'));
    await shot('05-question');
    await tester.tap(find.text('Agree'));
    await shot('06-agree');
    await tester.tap(find.text('A'));
    await shot('07-option');
    tester.view.viewInsets = const FakeViewPadding(bottom: 600);
    await shot('08-keyboard');
    tester.view.resetViewInsets();
    await end(tester, d);

    d = await start(tester, fake);
    await tester.tap(find.text('Mesh viewer'));
    await shot('18-stopped');
    await tester.tap(find.text('Write to Claude'));
    await shot('19-message');
    await tester.enterText(find.byType(TextField), 'Colours first, for PLY.\n\nThen the measuring tool: distances and angles, no areas yet.');
    tester.view.viewInsets = const FakeViewPadding(bottom: 600);
    await shot('20-message-keyboard');
    tester.view.resetViewInsets();
    await d.write(d.find('m1', 'viewer')!, 'Colours first, for PLY.');
    fake.projects[1]['asks'] = [{'id': 'x', 'kind': 'message', 'note': 'Colours first, for PLY.', 'at': '', 'typed': true}];
    await d.syncAll();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await shot('21-message-sent');
    await end(tester, d);
    (fake.projects[1]['asks'] as List).clear();

    d = await start(tester, fake, saved: {'appearance': 'dark'});
    await shot('14-dark-home');
    await tester.tap(find.textContaining('Bridge monitoring'));
    await shot('15-dark-project');
    await tester.tap(find.textContaining('sampling rate'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Agree'));
    await shot('16-dark-question');
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    Background.debugPossible = true;
    await tester.tap(find.byTooltip('Settings'));
    await shot('17-dark-settings');
    Background.debugPossible = null;
    await end(tester, d);

    d = await start(tester, fake);
    await tester.tap(find.textContaining('Buckling paper'));
    await shot('09-older');
    await tester.tap(find.text('Ask Claude to convert it'));
    await shot('10-prompts');
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add a project'));
    await shot('11-browse');
    await tester.pageBack();
    await tester.pumpAndSettle();
    fake.release = '0.1.0';
    await d.syncAll();
    await shot('22-older-helper');
    fake.reply = (r) => r['op'] != 'renew'
        ? null
        : {
            'result': 'asks',
            'path': '/home/ada/.claude/settings.json',
            'change': '--- now\n+++ then\n@@ -40,2 +40,12 @@\n       }\n+    ],\n+    "SubagentStop": [\n+      {\n+        "hooks": [\n'
                '+          {\n+            "type": "command",\n+            "command": "/home/ada/.pocket-decisions/bin/pocket-decisions hook stop"\n+          }\n+        ]\n+      }\n     ]\n',
          };
    await tester.tap(find.text('Renew'));
    await shot('23-renewing');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    fake
      ..reply = null
      ..release = helperRelease
      ..error = KeyRefused(lab);
    await d.syncAll();
    await shot('12-refused');
    await tester.tap(find.text('Set up'));
    await shot('13-setup');
    await end(tester, d);
  });
}
