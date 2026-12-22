/// A computer where Claude sessions run.
class Machine {
  Machine({String? id, this.label = '', required this.hostname, this.port = 22, required this.username})
      : id = id ?? DateTime.now().microsecondsSinceEpoch.toString();

  final String id;
  final String label;
  final String hostname;
  final int port;
  final String username;

  String get title => label.trim().isNotEmpty ? label.trim() : hostname;
  String get address => port == 22 ? '$username@$hostname' : '$username@$hostname:$port';

  Map<String, dynamic> toJson() =>
      {'id': id, 'label': label, 'hostname': hostname, 'port': port, 'username': username};

  factory Machine.fromJson(Map<String, dynamic> j) => Machine(
        id: j['id'] as String,
        label: (j['label'] as String?) ?? '',
        hostname: j['hostname'] as String,
        port: (j['port'] as num?)?.toInt() ?? 22,
        username: j['username'] as String,
      );
}
