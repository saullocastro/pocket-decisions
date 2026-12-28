import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/machine.dart';
import '../models/pending.dart';
import 'keys.dart';
import 'notices.dart';

/// How often a machine refused this phone's key, and until when it is left
/// alone.
typedef Refusal = ({int times, DateTime until});

/// The questions the author was told of, those they have seen, and what the
/// notification says now.
typedef Told = ({Set<String> told, Set<String> seen, String? shown});

/// Everything is kept in the platform's secure storage: the iOS Keychain
/// and, on Android, values encrypted with a key held in the Android Keystore.
class Store {
  // By default the plugin erases everything when it can't decrypt a value.
  // Answers may be in there: better to say so, and to try again.
  static const _storage = FlutterSecureStorage(aOptions: AndroidOptions(resetOnError: false));

  static Future<Object?> _json(String key) async {
    final raw = await _storage.read(key: key);
    return raw == null || raw.isEmpty ? null : jsonDecode(raw);
  }

  /// Erases what can't be read, and nothing else. Only if Android has lost
  /// the key to all of it, and can't even delete, everything goes.
  static Future<void> eraseUnreadable() async {
    for (final (key, read) in <(String, Future<Object?> Function())>[
      ('machines_v1', machines),
      ('outbox_v1', outbox),
      ('drafts_v1', drafts),
      ('names_v1', names),
      ('known_hosts_v1', knownHosts),
      ('key_v1', () => _storage.read(key: 'key_v1')),
      ('aside_v1', aside),
      ('taken_back_v1', takenBack),
      ('notify', notifyAbout),
      ('notify_stops', notifyStops),
      ('told_v1', () => _storage.read(key: 'told_v1')),
    ]) {
      try {
        await read();
      } catch (_) {
        try {
          await _storage.delete(key: key);
        } catch (_) {
          await const FlutterSecureStorage(aOptions: AndroidOptions(resetOnError: true)).read(key: key);
        }
      }
    }
    _key = null;
  }

  static Future<void> _save(String key, Object? value) => _storage.write(key: key, value: jsonEncode(value));

  static Future<List<Machine>> machines() async =>
      [for (final m in await _json('machines_v1') as List? ?? []) Machine.fromJson((m as Map).cast())];
  static Future<void> saveMachines(List<Machine> machines) =>
      _save('machines_v1', [for (final m in machines) m.toJson()]);

  static Future<List<Pending>> outbox() async =>
      [for (final p in await _json('outbox_v1') as List? ?? []) Pending.fromJson((p as Map).cast())];
  static Future<void> saveOutbox(List<Pending> outbox) => _save('outbox_v1', [for (final p in outbox) p.toJson()]);

  /// The last overview of a machine, to read without a connection. One that
  /// can't be read is only a copy: it is fetched again.
  static Future<Map<String, dynamic>?> overview(String machine) async {
    try {
      return (await _json('overview_$machine') as Map?)?.cast();
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveOverview(String machine, Map<String, dynamic>? overview) =>
      overview == null ? _storage.delete(key: 'overview_$machine') : _save('overview_$machine', overview);

  /// Notes being written, by question.
  static Future<Map<String, Draft>> drafts() async => {
        for (final e in (await _json('drafts_v1') as Map? ?? {}).entries)
          e.key as String: Draft.fromJson((e.value as Map).cast()),
      };
  static Future<void> saveDrafts(Map<String, Draft> drafts) =>
      _save('drafts_v1', {for (final e in drafts.entries) e.key: e.value.toJson()});

  /// The author's own names for projects, by machine and folder.
  static Future<Map<String, Map<String, String>>> names() async => {
        for (final e in (await _json('names_v1') as Map? ?? {}).entries) e.key as String: (e.value as Map).cast<String, String>(),
      };
  static Future<void> saveNames(Map<String, Map<String, String>> names) => _save('names_v1', names);

  /// Where Claude has stopped and the author leaves it at that, for now: the
  /// turn it stopped at, by project.
  static Future<Map<String, String>> aside() async => (await _json('aside_v1') as Map? ?? {}).cast<String, String>().map(MapEntry.new);
  static Future<void> saveAside(Map<String, String> aside) => _save('aside_v1', aside);

  static Future<List<TakenBack>> takenBack() async =>
      [for (final t in await _json('taken_back_v1') as List? ?? []) TakenBack.fromJson((t as Map).cast())];
  static Future<void> saveTakenBack(List<TakenBack> all) => _save('taken_back_v1', [for (final t in all) t.toJson()]);

  /// Without it, a machine is only tried sooner: no reason to stop.
  static Future<Map<String, Refusal>> refused() async {
    try {
      return {
        for (final e in (await _json('refused_v1') as Map? ?? {}).entries)
          e.key as String: (times: (e.value as Map)['times'] as int, until: DateTime.parse((e.value as Map)['until'] as String)),
      };
    } catch (_) {
      return {};
    }
  }

  static Future<void> saveRefused(Map<String, Refusal> all) =>
      _save('refused_v1', {for (final e in all.entries) e.key: {'times': e.value.times, 'until': e.value.until.toUtc().toIso8601String()}});

  static Future<String> knownHosts() async => await _storage.read(key: 'known_hosts_v1') ?? '';
  static Future<void> saveKnownHosts(String text) => _storage.write(key: 'known_hosts_v1', value: text);

  static Future<bool> lock() async => await _storage.read(key: 'lock') != 'off';
  static Future<void> setLock(bool on) => _storage.write(key: 'lock', value: on ? 'on' : 'off');

  /// The name of a ThemeMode.
  static Future<String?> appearance() => _storage.read(key: 'appearance');
  static Future<void> setAppearance(String mode) => _storage.write(key: 'appearance', value: mode);

  static Future<NotifyAbout> notifyAbout() async => NotifyAbout.of(await _storage.read(key: 'notify'));
  static Future<void> setNotifyAbout(NotifyAbout about) => _storage.write(key: 'notify', value: about.name);

  /// Whether to tell of sessions that have stopped.
  static Future<bool> notifyStops() async => await _storage.read(key: 'notify_stops') == 'on';
  static Future<void> setNotifyStops(bool on) => _storage.write(key: 'notify_stops', value: on ? 'on' : 'off');

  /// Whether there is anything to look for while the app is closed.
  static Future<bool> notifies() async => await notifyAbout() != NotifyAbout.nothing || await notifyStops();

  /// Without it, some are told of again: no reason to stop.
  static Future<Told> told() async {
    try {
      final j = await _json('told_v1') as Map? ?? {};
      return (told: {...(j['told'] as List).cast<String>()}, seen: {...(j['seen'] as List).cast<String>()}, shown: j['shown'] as String?);
    } catch (_) {
      return (told: <String>{}, seen: <String>{}, shown: null);
    }
  }

  static Future<void> saveTold(Told t) => _save('told_v1', {'told': [...t.told], 'seen': [...t.seen], 'shown': t.shown});

  static Future<String>? _key;

  /// This phone's own private key, made the first time it is needed.
  static Future<String> key() => _key ??= _loadKey();

  static Future<String> _loadKey() async {
    try {
      final saved = await _storage.read(key: 'key_v1');
      if (saved != null) return saved;
      final made = generateEd25519().privatePem;
      await _storage.write(key: 'key_v1', value: made);
      return made;
    } catch (_) {
      _key = null; // to be tried again
      rethrow;
    }
  }
}
