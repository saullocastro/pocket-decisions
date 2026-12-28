import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import '../models/machine.dart';
import 'store.dart';
import 'unreachable.dart';

/// Something went wrong, in words for the author.
class LinkError implements Exception {
  LinkError(this.message);
  final String message;

  /// Whether it came up before the machine was asked anything.
  bool before = false;
  @override
  String toString() => message;
}

/// It was closed on this side.
class Stopped extends LinkError {
  Stopped() : super('Stopped.');
}

/// This phone's own key is there, but can't be read.
class KeyUnreadable extends LinkError {
  KeyUnreadable(Object e) : super('Could not read this phone\'s key: $e');
}

/// The machine doesn't accept this phone's key (yet).
class KeyRefused extends LinkError {
  KeyRefused(Machine m) : super('${m.title} doesn\'t accept this phone\'s key.');
}

/// The helper isn't there.
class NoHelper extends LinkError {
  NoHelper(Machine m) : super('The Pocket Decisions helper is not installed on ${m.title}.');
}

/// The machine is new, or its host key is not the one it had.
class UnknownHost extends LinkError {
  UnknownHost(this.machine, this.type, this.fingerprint, this.hostKey, {required this.changed})
      : super(changed
            ? 'The host key of ${machine.title} has changed.'
            : '${machine.title} is new: check its host key first.');
  final Machine machine;
  final String type, fingerprint;
  final Uint8List hostKey;
  final bool changed;

  /// Accepts the key from now on.
  Future<void> trust() async {
    var text = await Store.knownHosts();
    if (changed) text = SSHKnownHosts.removeHost(text, machine.hostname, port: machine.port);
    if (text.isNotEmpty && !text.endsWith('\n')) text += '\n';
    await Store.saveKnownHosts('$text${SSHKnownHosts.line(machine.hostname, hostKey, port: machine.port)}\n');
  }
}

/// Asks a machine's helper something: a JSON request, a JSON reply.
abstract class Link {
  Future<Map<String, dynamic>> request(Map<String, dynamic> request);
  void close();
}

/// The line that lets this phone in on a machine, for the helper only: no
/// shell, no forwarding.
String setupLine(String publicKey) =>
    "(umask 077; mkdir -p ~/.ssh; printf '\\n%s\\n' 'restrict,command=\"${SshLink.command}\" $publicKey' "
    '>> ~/.ssh/authorized_keys)';

class SshLink implements Link {
  SshLink(this.machine, {this.patience = const Duration(seconds: 45)});

  final Machine machine;
  static const command = '~/.pocket-decisions/bin/pocket-decisions app';
  static const _most = 20 * 1024 * 1024;

  /// A connection that went dead says nothing: it is given up after this
  /// long without a word. A busy machine may take a while.
  final Duration patience;

  SSHClient? _client;
  bool _closed = false;
  final _stop = Completer<Never>()..future.ignore();

  Future<SSHClient> _connect() async {
    final client = _client;
    if (client != null && !client.isClosed) return client;
    UnknownHost? unknown;
    SSHClient? made;
    final List<SSHKeyPair> identities;
    final SSHKnownHosts known;
    try {
      identities = SSHKeyPair.fromPem(await Store.key());
      known = SSHKnownHosts.parse(await Store.knownHosts());
    } catch (e) {
      throw KeyUnreadable(e)..before = true;
    }
    try {
      final socket = await SSHSocket.connect(machine.hostname, machine.port, timeout: const Duration(seconds: 15));
      if (_closed) {
        socket.destroy();
        throw Stopped();
      }
      made = SSHClient(
        socket,
        username: machine.username,
        identities: identities,
        algorithms: SSHAlgorithms(hostkey: known.hostKeyAlgorithms(machine.hostname, port: machine.port)),
        onVerifyHostKeyBlob: (type, fingerprint, hostKey) {
          final status = known.verify(machine.hostname, hostKey, port: machine.port);
          if (status == SSHKnownHostStatus.known) return true;
          if (status != SSHKnownHostStatus.revoked) {
            unknown = UnknownHost(
              machine,
              SSHHostKey.getType(hostKey),
              utf8.decode(fingerprint, allowMalformed: true),
              hostKey,
              changed: status == SSHKnownHostStatus.changed,
            );
          }
          return false;
        },
      );
      await Future.any([made.authenticated, _stop.future]).timeout(const Duration(seconds: 25));
      return _client = made;
    } catch (e) {
      made?.close();
      if (unknown != null) throw unknown!..before = true;
      final why = e is SSHAuthAbortError ? e.reason ?? e : e;
      throw switch (why) {
        SSHAuthFailError() || SocketException() || SSHHostkeyError() || LinkError() => _describe(why),
        TimeoutException() => LinkError('${machine.title} took the connection, but did not finish the login in time.'),
        // The latter: no way to encrypt that both know.
        SSHHandshakeError() || SSHInternalError() => LinkError(
          'What answers at ${machine.title}, port ${machine.port}, does not speak SSH in a way this app knows.',
        ),
        // So says a server that allows few attempts: the key was one.
        SSHDisconnectError(:final message) when message.toLowerCase().contains('too many authentication failures') => KeyRefused(machine),
        SSHDisconnectError(:final message) when message.trim().isNotEmpty => LinkError(
          '${machine.title} ended the connection before the login: ${_sentence(message)}',
        ),
        _ => LinkError(
          '${machine.title} was reached, but the connection ended before the login. It may be busy or starting up, '
          'or its port ${machine.port} is not for SSH.',
        ),
      }..before = true;
    }
  }

  /// The words of a server nobody has checked yet, kept short.
  static String _sentence(String words) {
    final s = words.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (s.length > 200) return '${s.substring(0, 200)}…';
    return RegExp(r'[.!?…]$').hasMatch(s) ? s : '$s.';
  }

  LinkError _describe(Object e) => switch (e) {
        LinkError() => e,
        SSHAuthFailError() => KeyRefused(machine),
        SocketException() => LinkError(unreachable(e, machine.title, machine.hostname, machine.port)),
        TimeoutException() => LinkError('${machine.title} did not answer in time.'),
        SSHHostkeyError() => LinkError('Could not log in to ${machine.title}.'),
        _ => LinkError('The connection to ${machine.title} was lost.'),
      };

  @override
  Future<Map<String, dynamic>> request(Map<String, dynamic> request) =>
      _closed ? Future.error(Stopped()) : Future.any([_request(request), _stop.future]);

  Future<Map<String, dynamic>> _request(Map<String, dynamic> request) async {
    final client = await _connect();
    try {
      return await _ask(client, request);
    } catch (e) {
      if (e is! NoHelper) {
        client.close();
        _client = null;
      }
      throw _describe(e);
    }
  }

  /// Ends when the machine has been silent for too long, whatever it was
  /// that was waited for.
  Future<Map<String, dynamic>> _ask(SSHClient client, Map<String, dynamic> request) async {
    final silent = Completer<Never>()..future.ignore();
    Timer? timer;
    void wait() {
      timer?.cancel();
      timer = Timer(patience, () => silent.completeError(TimeoutException(null)));
    }

    wait();
    try {
      return await Future.any([_talk(client, request, wait), silent.future]);
    } finally {
      timer?.cancel();
    }
  }

  Future<Map<String, dynamic>> _talk(SSHClient client, Map<String, dynamic> request, void Function() heard) async {
    final session = await client.execute(command);
    final out = BytesBuilder(copy: false), err = BytesBuilder(copy: false);
    session.stdin.add(Uint8List.fromList(utf8.encode(jsonEncode(request))));
    await Future.wait([
      session.stdin.close(),
      session.stdout.forEach((d) {
        heard();
        if (out.length + d.length > _most) throw LinkError('The reply of ${machine.title} is too long.');
        out.add(d);
      }),
      session.stderr.forEach((d) {
        if (err.length < 10000) err.add(d);
      }),
    ], eagerError: true);
    await session.done;
    // A login script may print something first: the reply is the last line.
    final lines = utf8.decode(out.takeBytes(), allowMalformed: true).trim().split('\n');
    try {
      final reply = (jsonDecode(lines.last) as Map).cast<String, dynamic>();
      if (reply['version'] != 1) throw const FormatException();
      return reply;
    } catch (_) {
      if (session.exitCode == null && session.exitSignal == null) throw LinkError('The connection to ${machine.title} was lost.');
      if (session.exitCode == 127 || session.exitCode == 126) throw NoHelper(machine);
      final said = utf8.decode(err.takeBytes(), allowMalformed: true).trim().split('\n').last;
      throw LinkError('${machine.title} gave no proper answer${said.isEmpty ? '' : ': $said'}.');
    }
  }

  @override
  void close() {
    _closed = true;
    if (!_stop.isCompleted) _stop.completeError(Stopped());
    _client?.close();
    _client = null;
  }
}
