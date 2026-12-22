import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:pinenacl/ed25519.dart' as ed;

class GeneratedKey {
  GeneratedKey(this.privatePem, this.publicLine);
  final String privatePem;
  final String publicLine;
}

/// Creates a new Ed25519 key pair, in the same format `ssh-keygen -t ed25519`
/// writes.
GeneratedKey generateEd25519({String comment = 'pocket-decisions'}) {
  final signing = ed.SigningKey.generate();
  final publicKey = signing.verifyKey.asTypedList;
  final pair = OpenSSHEd25519KeyPair(
    publicKey,
    signing.asTypedList,
    comment,
  );
  return GeneratedKey(pair.toPem(), publicLineOf(pair));
}

/// The `authorized_keys` line for [pair], e.g. `ssh-ed25519 AAAA... comment`.
String publicLineOf(SSHKeyPair pair) {
  final blob = pair.toPublicKey().encode();
  final comment = pair.comment ?? '';
  final line = '${SSHHostKey.getType(blob)} ${base64.encode(blob)}';
  return comment.isEmpty ? line : '$line $comment';
}

/// Reads the public key line from a private key, or throws if it can't.
String publicLineFromPem(String pem, [String? passphrase]) {
  final pairs = SSHKeyPair.fromPem(pem, passphrase);
  if (pairs.isEmpty) throw const FormatException('No key found');
  return publicLineOf(pairs.first);
}
