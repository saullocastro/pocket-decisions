import 'package:material_ui/material_ui.dart';

import '../services/decisions.dart';

/// Hands the [Decisions] to the screens, which rebuild as it changes.
class DecisionsScope extends InheritedNotifier<Decisions> {
  const DecisionsScope({super.key, required Decisions super.notifier, required super.child});

  static Decisions of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DecisionsScope>()!.notifier!;

  /// Without rebuilding: for callbacks.
  static Decisions read(BuildContext context) => context.getInheritedWidgetOfExactType<DecisionsScope>()!.notifier!;
}

void snack(BuildContext context, String text, {bool brief = false}) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text), duration: Duration(milliseconds: brief ? 1200 : 4000)));
