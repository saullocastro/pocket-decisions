import 'package:material_ui/material_ui.dart';

import 'screens/home_screen.dart';
import 'services/decisions.dart';
import 'services/store.dart';
import 'theme.dart';
import 'widgets/lock_gate.dart';
import 'widgets/scope.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await loadAppearance();
  runApp(PocketDecisionsApp(decisions: Decisions()));
}

/// Before the first picture, or a dark app would open with a white flash.
Future<void> loadAppearance() async {
  try {
    final saved = await Store.appearance();
    appearance.value = ThemeMode.values.firstWhere((m) => m.name == saved, orElse: () => ThemeMode.system);
  } catch (_) {} // as the phone, then
}

class PocketDecisionsApp extends StatelessWidget {
  const PocketDecisionsApp({super.key, required this.decisions});

  final Decisions decisions;

  @override
  Widget build(BuildContext context) {
    return DecisionsScope(
      notifier: decisions,
      child: BackGuard(
        child: ValueListenableBuilder(
          valueListenable: appearance,
          builder: (_, mode, _) => MaterialApp(
            title: 'Pocket Decisions',
            debugShowCheckedModeBanner: false,
            theme: appTheme(Brightness.light),
            darkTheme: appTheme(Brightness.dark),
            themeMode: mode,
            builder: (_, child) => LockGate(child: child!),
            home: const HomeScreen(),
          ),
        ),
      ),
    );
  }
}
