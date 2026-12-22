import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/overview.dart';
import '../services/decisions.dart';
import '../services/link.dart';
import '../widgets/empty_state.dart';
import '../widgets/parts.dart';
import '../widgets/scope.dart';

/// The standard prompts, to read and to send to a project's session.
class PromptsScreen extends StatefulWidget {
  const PromptsScreen({super.key, required this.entry, this.suggested});

  final Entry entry;

  /// The one that fits the project's status.
  final String? suggested;

  @override
  State<PromptsScreen> createState() => _PromptsScreenState();
}

class _PromptsScreenState extends State<PromptsScreen> {
  List<StandardPrompt>? _prompts;
  String _layout = '';
  LinkError? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() => _error = null);
    final link = DecisionsScope.read(context).open(widget.entry.machine);
    try {
      final reply = await link.request({'op': 'prompts'});
      final found = [for (final p in reply['prompts'] as List? ?? []) StandardPrompt((p as Map).cast())];
      if (found.isEmpty) throw LinkError('${reply['error'] ?? 'There are no prompts on this machine.'}');
      // The one that fits first.
      final fits = found.where((p) => p.kind == widget.suggested);
      if (mounted) {
        setState(() {
          _prompts = [...fits, ...found.where((p) => !fits.contains(p))];
          _layout = '${reply['layout'] ?? ''}';
        });
      }
    } on LinkError catch (e) {
      if (mounted) setState(() => _error = e);
    } catch (_) {
      if (mounted) setState(() => _error = LinkError('${widget.entry.machine.title} gave no proper answer.'));
    } finally {
      link.close();
    }
  }

  Future<void> _send(StandardPrompt p) async {
    try {
      await DecisionsScope.read(context).ask(widget.entry, p.kind);
    } catch (e) {
      if (mounted) snack(context, 'Could not save it on this phone: $e');
      return;
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final prompts = _prompts;
    Widget full(String text) => SelectableText(text, style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5));
    return Scaffold(
      appBar: AppBar(title: const Text('Send a prompt')),
      body: _error != null
          ? EmptyState(
              icon: Icons.cloud_off_outlined,
              title: 'Could not fetch the prompts',
              message: _error!.message,
              actions: [FilledButton(onPressed: _load, child: const Text('Try again'))],
            )
          : prompts == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                      child: Text('The line is typed into the session of ${DecisionsScope.of(context).nameOf(widget.entry)} as if you wrote it, '
                          'once Claude is idle. With it, Claude gets the full prompt and the layout of the questions file.'),
                    ),
                    for (final p in prompts)
                      Card(
                        clipBehavior: Clip.antiAlias,
                        child: ExpansionTile(
                          title: Row(
                            children: [
                              Flexible(child: Text(p.title)),
                              if (p.kind == widget.suggested)
                                const Padding(padding: EdgeInsets.only(left: 8), child: Tag('Fits now')),
                            ],
                          ),
                          subtitle: Padding(padding: const EdgeInsets.only(top: 4), child: Text('“${p.line}”')),
                          initiallyExpanded: p.kind == widget.suggested,
                          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          expandedCrossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            full(p.text),
                            const SizedBox(height: 8),
                            Align(
                              alignment: Alignment.centerRight,
                              child: FilledButton.icon(
                                onPressed: () => _send(p),
                                icon: const Icon(Icons.send),
                                label: const Text('Send'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (_layout.isNotEmpty)
                      Card(
                        clipBehavior: Clip.antiAlias,
                        child: ExpansionTile(
                          title: const Text('The layout Claude is given'),
                          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          expandedCrossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            full(_layout),
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton.icon(
                                onPressed: () => Clipboard.setData(ClipboardData(text: _layout)),
                                icon: const Icon(Icons.copy),
                                label: const Text('Copy'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text('Nothing is typed while Claude works, or where you have begun to write.', style: theme.textTheme.bodySmall),
                    ),
                  ],
                ),
    );
  }
}
