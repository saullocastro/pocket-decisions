import 'package:material_ui/material_ui.dart';

import '../models/machine.dart';
import '../models/overview.dart';
import '../services/decisions.dart';
import '../services/link.dart';
import '../widgets/empty_state.dart';
import '../widgets/parts.dart';
import '../widgets/scope.dart';

/// Browses a machine's folders, to choose which are projects.
class BrowseScreen extends StatefulWidget {
  const BrowseScreen({super.key, required this.machine});

  final Machine machine;

  @override
  State<BrowseScreen> createState() => _BrowseScreenState();
}

class _BrowseScreenState extends State<BrowseScreen> {
  late final Decisions _decisions = DecisionsScope.read(context);
  late final Link _link = _decisions.open(widget.machine);
  FolderList? _list;
  LinkError? _error;
  bool _busy = true;
  String? _path;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _go(null));
  }

  @override
  void dispose() {
    _link.close();
    super.dispose();
  }

  Future<Map<String, dynamic>?> _ask(Map<String, dynamic> request) async {
    setState(() => _busy = true);
    try {
      final reply = await _link.request(request);
      if (reply['error'] != null) throw LinkError('${reply['error']}');
      _error = null;
      return reply;
    } on LinkError catch (e) {
      _error = e;
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _go(String? path) async {
    final reply = await _ask({'op': 'browse', 'path': ?path});
    if (!mounted) return;
    setState(() {
      if (reply != null) {
        _list = FolderList(reply);
        _path = _list!.path;
      } else {
        _path = path ?? _path;
      }
    });
    // Folders that can't be opened: a word about it, and stay.
    if (reply == null && _list != null) snack(context, _error!.message);
  }

  Future<void> _choose(String path, bool on) async {
    final reply = await _ask({'op': on ? 'add' : 'remove', 'path': path});
    if (!mounted) return;
    if (reply == null) return snack(context, _error!.message);
    snack(context, on ? 'Added to your projects' : 'Removed from your projects');
    final next = _decisions.sync(widget.machine.id);
    await _go(_list?.path);
    await next;
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    final root = list?.parent == null;
    return PopScope(
      canPop: list == null,
      onPopInvokedWithResult: (done, _) {
        if (!done) Navigator.pop(context);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text('Choose projects on ${widget.machine.title}'),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(2),
            child: _busy ? const LinearProgressIndicator(minHeight: 2) : const SizedBox(height: 2),
          ),
        ),
        body: list == null
            ? _busy
                ? const SizedBox.shrink()
                : EmptyState(
                    icon: Icons.cloud_off_outlined,
                    title: 'Could not open the folders',
                    message: _error?.message,
                    actions: [
                      FilledButton(
                        onPressed: () async {
                          final e = _error;
                          if (e is UnknownHost && !await trustHost(context, e)) return;
                          if (mounted) await _go(null);
                        },
                        child: Text(_error is UnknownHost ? 'Check the key' : 'Try again'),
                      ),
                    ],
                  )
            : Column(
                children: [
                  ListTile(
                    leading: IconButton(
                      tooltip: 'Up',
                      icon: const Icon(Icons.arrow_upward),
                      onPressed: _busy || root ? null : () => _go(list.parent),
                    ),
                    title: Text(list.path, maxLines: 2, overflow: TextOverflow.ellipsis),
                    trailing: list.chosen
                        ? OutlinedButton(onPressed: _busy ? null : () => _choose(list.path, false), child: const Text('Remove'))
                        : FilledButton(onPressed: _busy ? null : () => _choose(list.path, true), child: const Text('Add this')),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: list.folders.isEmpty
                        ? const Center(child: Text('No folders in here.'))
                        : ListView(
                            children: [
                              for (final f in list.folders)
                                ListTile(
                                  leading: Icon(f.project || f.questions ? Icons.folder_special_outlined : Icons.folder_outlined),
                                  title: Text(f.name),
                                  subtitle: f.session || f.questions
                                      ? Text([
                                          if (f.session) 'Claude runs here',
                                          if (f.questions) 'has a questions file',
                                        ].join(' · '))
                                      : null,
                                  trailing: Checkbox(
                                    value: f.chosen,
                                    semanticLabel: '${f.name} is a project',
                                    onChanged: _busy ? null : (v) => _choose(f.path, v ?? false),
                                  ),
                                  onTap: _busy ? null : () => _go(f.path),
                                ),
                              if (list.more > 0) ListTile(title: Text('and ${list.more} more, not shown')),
                            ],
                          ),
                  ),
                ],
              ),
      ),
    );
  }
}
