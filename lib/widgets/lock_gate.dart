import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:local_auth/local_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../services/store.dart';

/// Asks for the phone's fingerprint, face or PIN on opening the app, and on
/// coming back after a while: an answer goes to Claude in the author's name.
class LockGate extends StatefulWidget {
  const LockGate({super.key, required this.child});

  final Widget child;

  static const away = Duration(minutes: 1);

  /// Tests: stands in for the phone's own question.
  @visibleForTesting
  static Future<bool> Function()? debugAsk;

  /// Whether the app is shut now, for what lies outside of it: the back
  /// button, and what counts as seen.
  static bool get shut => state.value;
  static final ValueNotifier<bool> state = ValueNotifier(false);

  /// Asks the phone whether this is the author.
  static Future<({bool open, String? message})> ask() async {
    try {
      if (debugAsk != null) return (open: await debugAsk!(), message: null);
      final open = await LocalAuthentication().authenticate(
        localizedReason: 'Your answers go to Claude in your name',
        persistAcrossBackgrounding: true,
      );
      return (open: open, message: null);
    } on LocalAuthException catch (e) {
      return switch (e.code) {
        // A phone without a screen lock has nothing to ask for.
        LocalAuthExceptionCode.noCredentialsSet => (open: true, message: null),
        LocalAuthExceptionCode.userCanceled || LocalAuthExceptionCode.systemCanceled => (open: false, message: null),
        _ => (open: !await phoneCanAsk(), message: e.description ?? 'The phone could not check that it is you (${e.code.name}).'),
      };
    } catch (e) {
      return (open: false, message: 'The phone could not check that it is you: $e');
    }
  }

  /// Whether the phone has a screen lock at all.
  static Future<bool> phoneCanAsk() async {
    if (debugAsk != null) return true;
    try {
      return await LocalAuthentication().isDeviceSupported();
    } catch (_) {
      return true;
    }
  }

  @override
  State<LockGate> createState() => _LockGateState();
}

/// Keeps the back button from what lies behind the lock. It has to be asked
/// before the app's own navigator, so it goes around the whole app.
class BackGuard extends StatefulWidget {
  const BackGuard({super.key, required this.child});

  final Widget child;

  @override
  State<BackGuard> createState() => _BackGuardState();
}

class _BackGuardState extends State<BackGuard> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Future<bool> didPopRoute() async => LockGate.shut;

  @override
  Widget build(BuildContext context) => widget.child;
}

class _LockGateState extends State<LockGate> with WidgetsBindingObserver {
  bool _locked = true, _asking = false, _covered = false, _on = true;
  String? _message;
  DateTime? _left;
  Timer? _settled;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_ask());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _settled?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // What is on the screen now is what the list of recent apps shows, and
    // what coming back begins with. An iPhone makes that picture at once.
    final covered = _on && state != AppLifecycleState.resumed && (state != AppLifecycleState.inactive || _covered || Platform.isIOS);
    if (covered != _covered) setState(() => _covered = covered);
    _settled?.cancel();
    if (state == AppLifecycleState.paused) {
      _left ??= clock.now();
    } else if (state == AppLifecycleState.resumed) {
      _isBack();
    } else if (state == AppLifecycleState.inactive && _covered && !Platform.isIOS) {
      // On its way back, or in sight beside another app that is in use.
      _settled = Timer(const Duration(seconds: 1), _isBack);
    }
  }

  void _isBack() {
    final left = _left;
    _left = null;
    // Also when the clock was set back meanwhile.
    final gone = left == null ? Duration.zero : clock.now().difference(left);
    if (!_locked && (gone > LockGate.away || gone.isNegative)) unawaited(_lockAgain());
    if (_covered) setState(() => _covered = false);
  }

  Future<void> _lockAgain() async {
    FocusManager.instance.primaryFocus?.unfocus();
    LockGate.state.value = true; // at once: what the app does on coming back goes by it
    setState(() => _locked = true);
    await _ask();
  }

  Future<void> _ask() async {
    if (_asking) return;
    _asking = true;
    String? message;
    var open = false;
    try {
      _on = await _wanted();
      (:open, :message) = _on ? await LockGate.ask() : (open: true, message: null);
    } finally {
      _asking = false;
    }
    if (!mounted) return;
    setState(() {
      _locked = !open;
      _message = message;
    });
  }

  Future<bool> _wanted() async {
    try {
      return await Store.lock();
    } catch (_) {
      return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    LockGate.state.value = _locked;
    return Stack(
      children: [
        // Kept alive, so that coming back finds everything as it was.
        ExcludeSemantics(excluding: _locked, child: ExcludeFocus(excluding: _locked, child: widget.child)),
        if (_covered && !_locked) Positioned.fill(child: ColoredBox(color: theme.colorScheme.surface)),
        if (_locked)
          Positioned.fill(
            child: Material(
              color: theme.colorScheme.surface,
              child: SafeArea(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // With large letters it can be higher than a small
                      // screen; the button stays in sight.
                      Flexible(
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.lock_outline, size: 56, color: theme.colorScheme.primary),
                              const SizedBox(height: 16),
                              Text('Pocket Decisions', style: theme.textTheme.titleLarge, textAlign: TextAlign.center),
                              if (_message != null)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
                                  child: Text(_message!, textAlign: TextAlign.center),
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      FilledButton(onPressed: _ask, child: const Text('Unlock')),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
