import 'dart:async';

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

  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> with WidgetsBindingObserver {
  bool _locked = true, _asking = false;
  String? _message;
  DateTime? _left;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_ask());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _left ??= clock.now();
    } else if (state == AppLifecycleState.resumed) {
      final left = _left;
      _left = null;
      if (_locked || left == null) return;
      // Also when the clock was set back meanwhile.
      final gone = clock.now().difference(left);
      if (gone > LockGate.away || gone.isNegative) unawaited(_lockAgain());
    }
  }

  Future<void> _lockAgain() async {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _locked = true);
    await _ask();
  }

  Future<void> _ask() async {
    if (_asking) return;
    _asking = true;
    String? message;
    var open = false;
    try {
      if (!await _wanted()) {
        open = true;
      } else if (LockGate.debugAsk != null) {
        open = await LockGate.debugAsk!();
      } else {
        open = await LocalAuthentication().authenticate(
          localizedReason: 'Your answers go to Claude in your name',
          persistAcrossBackgrounding: true,
        );
      }
    } on LocalAuthException catch (e) {
      switch (e.code) {
        // A phone without a screen lock has nothing to ask for.
        case LocalAuthExceptionCode.noCredentialsSet:
          open = true;
        case LocalAuthExceptionCode.userCanceled || LocalAuthExceptionCode.systemCanceled:
          break;
        default:
          open = !await _phoneCanAsk();
          message = e.description ?? 'The phone could not check that it is you (${e.code.name}).';
      }
    } catch (e) {
      message = 'The phone could not check that it is you: $e';
    } finally {
      _asking = false;
    }
    if (!mounted) return;
    setState(() {
      _locked = !open;
      _message = message;
    });
  }

  Future<bool> _phoneCanAsk() async {
    try {
      return await LocalAuthentication().isDeviceSupported();
    } catch (_) {
      return true;
    }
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
    return Stack(
      children: [
        // Kept alive, so that coming back finds everything as it was.
        ExcludeSemantics(excluding: _locked, child: ExcludeFocus(excluding: _locked, child: widget.child)),
        if (_locked)
          Positioned.fill(
            child: Material(
              color: theme.colorScheme.surface,
              child: SafeArea(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.lock_outline, size: 56, color: theme.colorScheme.primary),
                      const SizedBox(height: 16),
                      Text('Pocket Decisions', style: theme.textTheme.titleLarge),
                      if (_message != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
                          child: Text(_message!, textAlign: TextAlign.center),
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
