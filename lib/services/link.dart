import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import '../models/machine.dart';
import 'store.dart';

/// Something went wrong, in words for the author.
class LinkError implements Exception {
  LinkError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The machine doesn't accept this phone's key (yet).
class KeyRefused extends LinkError {
  KeyRefused(Machine m) : super('${m.title} doesn\'t accept this phone\'s key yet.');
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
  SshLink(this.machine);

  final Machine machine;
  static const command = '~/.pocket-decisions/bin/pocket-decisions app';
  static const _most = 20 * 1024 * 1024;

  SSHClient? _client;
  bool _closed = false;

  Future<SSHClient> _connect() async {
    final client = _client;
    if (client != null && !client.isClosed) return client;
    UnknownHost? unknown;
    SSHClient? made;
    try {
      final identities = SSHKeyPair.fromPem(await Store.key());
      final known = SSHKnownHosts.parse(await Store.knownHosts());
      final socket = await SSHSocket.connect(machine.hostname, machine.port, timeout: const Duration(seconds: 15));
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
      await made.authenticated.timeout(const Duration(seconds: 25));
      if (_closed) throw LinkError('Stopped.');
      return _client = made;
    } catch (e) {
      made?.close();
      if (unknown != null) throw unknown!;
      throw _describe(e);
    }
  }

  LinkError _describe(Object e) => switch (e) {
        LinkError() => e,
        SSHAuthFailError() => KeyRefused(machine),
        SocketException() => LinkError('Could not reach ${machine.title} (${e.message}).'),
        TimeoutException() => LinkError('${machine.title} did not answer in time.'),
        SSHAuthAbortError() || SSHHostkeyError() => LinkError('Could not log in to ${machine.title}.'),
        _ => LinkError('The connection to ${machine.title} was lost.'),
      };

  @override
  Future<Map<String, dynamic>> request(Map<String, dynamic> request) async {
    final client = await _connect();
    try {
      return await _ask(client, request).timeout(const Duration(seconds: 40));
    } catch (e) {
      if (e is! NoHelper) {
        client.close();
        _client = null;
      }
      throw _describe(e);
    }
  }

  Future<Map<String, dynamic>> _ask(SSHClient client, Map<String, dynamic> request) async {
    final session = await client.execute(command);
    final out = BytesBuilder(copy: false), err = BytesBuilder(copy: false);
    final read = Future.wait([
      session.stdout.forEach((d) {
        if (out.length + d.length > _most) throw LinkError('The reply of ${machine.title} is too long.');
        out.add(d);
      }),
      session.stderr.forEach((d) {
        if (err.length < 10000) err.add(d);
      }),
    ]);
    session.stdin.add(Uint8List.fromList(utf8.encode(jsonEncode(request))));
    await session.stdin.close();
    await read;
    await session.done;
    // A login script may print something first: the reply is the last line.
    final lines = utf8.decode(out.takeBytes(), allowMalformed: true).trim().split('\n');
    try {
      final reply = (jsonDecode(lines.last) as Map).cast<String, dynamic>();
      if (reply['version'] != 1) throw const FormatException();
      return reply;
    } catch (_) {
      if (session.exitCode == 127 || session.exitCode == 126) throw NoHelper(machine);
      final said = utf8.decode(err.takeBytes(), allowMalformed: true).trim().split('\n').last;
      throw LinkError('${machine.title} gave no proper answer${said.isEmpty ? '' : ': $said'}.');
    }
  }

  @override
  void close() {
    _closed = true;
    _client?.close();
    _client = null;
  }
}
