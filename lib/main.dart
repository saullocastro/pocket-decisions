import 'package:material_ui/material_ui.dart';

import 'screens/home_screen.dart';
import 'services/decisions.dart';
import 'theme.dart';
import 'widgets/lock_gate.dart';
import 'widgets/scope.dart';

void main() {
  runApp(PocketDecisionsApp(decisions: Decisions()));
}

class PocketDecisionsApp extends StatelessWidget {
  const PocketDecisionsApp({super.key, required this.decisions});

  final Decisions decisions;

  @override
  Widget build(BuildContext context) {
    return DecisionsScope(
      notifier: decisions,
      child: MaterialApp(
        title: 'Pocket Decisions',
        debugShowCheckedModeBanner: false,
        theme: appTheme(Brightness.light),
        darkTheme: appTheme(Brightness.dark),
        builder: (_, child) => LockGate(child: child!),
        home: const HomeScreen(),
      ),
    );
  }
}
