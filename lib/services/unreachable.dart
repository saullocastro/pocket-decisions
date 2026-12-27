import 'dart:io';

/// Why a connection to [name], at [host] and [port], could not be made, and
/// what may help. A machine that is off and one that this network doesn't reach
/// often look the same from here, so the text says no more than that.
String unreachable(SocketException e, String name, String host, int port) {
  final said = '${e.message} ${e.osError?.message ?? ''}'.toLowerCase();
  if (said.contains('host lookup')) {
    return 'The address $host was not found. Check its spelling, that this phone is online, and that its VPN is on if $name needs one.';
  }
  if (said.contains('timed out')) {
    return '$name does not answer. It may be off, or out of reach from this network: check the VPN if it needs one.';
  }
  if (said.contains('refused')) {
    return '$name refused the connection. Nothing accepts SSH on port $port there now: it may be starting up, or a firewall is in between.';
  }
  // From a machine of the same network, or a router on the way.
  if (said.contains('no route') || said.contains('host is down') || said.contains('host is unreachable')) {
    return '$name does not respond. It may be off or asleep, or out of reach from this network: check the VPN if it needs one.';
  }
  if (said.contains('unreachable') || said.contains('network is down')) {
    return 'There is no way to $name from this phone now. Check that it is online, and that its VPN is on if $name needs one.';
  }
  return 'Could not reach $name (${e.osError?.message.isEmpty ?? true ? e.message : e.osError!.message}).';
}
