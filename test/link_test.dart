import 'dart:async';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_decisions/models/machine.dart';
import 'package:pocket_decisions/services/link.dart';

/// What the app says about servers with which no login is possible.
void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<LinkError> met(Future<void> Function(Socket) serve) async {
    final server = await ServerSocket.bind('127.0.0.1', 0);
    server.listen((s) {
      s.listen((_) {}, onError: (Object _) {});
      s.done.ignore();
      serve(s).ignore();
    });
    final link = SshLink(Machine(id: 'm', label: 'Lab server', hostname: '127.0.0.1', port: server.port, username: 'ada'));
    addTearDown(() async {
      link.close();
      await server.close();
    });
    try {
      await link.request({'op': 'list'});
    } on LinkError catch (e) {
      return e;
    }
    fail('It answered.');
  }

  test('a connection that ends before the login was not lost: there was none', () async {
    for (final said in ['', 'SSH-2.0-OpenSSH_9.6\r\n', 'Exceeded MaxStartups\r\n', 'HTTP/1.1 400 Bad Request\r\n\r\n']) {
      final e = await met((s) async {
        s.write(said);
        await s.flush();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        s.destroy();
      });
      expect(e.message, startsWith('Lab server was reached, but the connection ended before the login.'), reason: said);
      expect(e.before, isTrue);
    }
  });

  test('a server that speaks no SSH known here is named as such', () async {
    final e = await met((s) async {
      s.write('SSH-1.5-old\r\n');
      await s.flush();
    });
    expect(e.message, contains('does not speak SSH in a way this app knows'));
  });

  // An SSH packet that is not encrypted yet.
  List<int> packet(List<int> payload) {
    final pad = 16 - (5 + payload.length) % 8;
    final n = 1 + payload.length + pad;
    return [0, 0, n >> 8, n & 255, pad, ...payload, ...List.filled(pad, 0)];
  }

  List<int> str(String s) => [0, 0, s.length >> 8, s.length & 255, ...s.codeUnits];

  test('what a server says as it ends the connection is passed on, kept short', () async {
    Future<String> ended(String words) async =>
        (await met((s) async => s.add([...'SSH-2.0-x\r\n'.codeUnits, ...packet([1, 0, 0, 0, 12, ...str(words), ...str('')])]))).message;
    const begin = 'Lab server ended the connection before the login: ';
    expect(await ended('Too many\n\nfailures'), '${begin}Too many failures.');
    expect(await ended('Come back later!'), '${begin}Come back later!');
    expect(await ended('x' * 1200), '$begin${'x' * 200}…');
  });

  test('a server with no way to encrypt that the app knows is not called busy', () async {
    final e = await met((s) async => s.add([
          ...'SSH-2.0-x\r\n'.codeUnits,
          ...packet([
            20, ...List.filled(16, 1), //
            for (final l in ['diffie-hellman-group99', 'ssh-ed25519', 'aes256-ctr', 'aes256-ctr', 'hmac-sha2-256', 'hmac-sha2-256', 'none', 'none', '', ''])
              ...str(l),
            0, 0, 0, 0, 0,
          ]),
        ]));
    expect(e.message, contains('does not speak SSH in a way this app knows'));
  });

  test('a machine that refuses the connection', () async {
    final server = await ServerSocket.bind('127.0.0.1', 0);
    final port = server.port;
    await server.close();
    final link = SshLink(Machine(id: 'm', label: 'Lab server', hostname: '127.0.0.1', port: port, username: 'ada'));
    addTearDown(link.close);
    await expectLater(
      link.request({'op': 'list'}),
      throwsA(isA<LinkError>().having((e) => e.message, 'message', startsWith('Lab server refused the connection.')).having((e) => e.before, 'before', isTrue)),
    );
  });
}
