import 'dart:io';

/// Why a connection to [name], at [host] and [port], could not be made, and
/// what may help. Only what [e] tells for sure: a machine that is off and one
/// that this network doesn't reach look the same from here.
String unreachable(SocketException e, String name, String host, int port) {
  final said = '${e.message} ${e.osError?.message ?? ''}'.toLowerCase();
  if (said.contains('host lookup')) {
    return 'The address $host was not found. Check that this phone is online, and that its VPN is on if $name needs one.';
  }
  if (said.contains('timed out')) {
    return '$name does not answer. It may be off, or out of reach from this network: check the VPN if it needs one.';
  }
  if (said.contains('refused')) {
    return '$name refused the connection. Nothing accepts SSH on port $port there now: it may be starting up, or a firewall is in between.';
  }
  if (said.contains('unreachable') || said.contains('no route') || said.contains('host is down')) {
    return 'There is no way to $name from this network now. Check that this phone is online, and its VPN if $name needs one. $name may also be off.';
  }
  return 'Could not reach $name (${e.message}).';
}
