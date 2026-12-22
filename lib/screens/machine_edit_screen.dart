import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/machine.dart';
import '../widgets/scope.dart';
import 'machine_setup_screen.dart';

class MachineEditScreen extends StatefulWidget {
  const MachineEditScreen({super.key, this.machine});

  final Machine? machine;

  @override
  State<MachineEditScreen> createState() => _MachineEditScreenState();
}

class _MachineEditScreenState extends State<MachineEditScreen> {
  final _form = GlobalKey<FormState>();
  late final _label = TextEditingController(text: widget.machine?.label);
  late final _hostname = TextEditingController(text: widget.machine?.hostname);
  late final _port = TextEditingController(text: '${widget.machine?.port ?? 22}');
  late final _username = TextEditingController(text: widget.machine?.username);

  @override
  void dispose() {
    for (final c in [_label, _hostname, _port, _username]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final m = Machine(
      id: widget.machine?.id,
      label: _label.text.trim(),
      hostname: _hostname.text.trim(),
      port: int.parse(_port.text),
      username: _username.text.trim(),
    );
    try {
      await DecisionsScope.read(context).saveMachine(m);
    } catch (e) {
      if (mounted) snack(context, 'Could not save it: $e');
      return;
    }
    if (!mounted) return;
    if (widget.machine != null) return Navigator.pop(context);
    await Navigator.pushReplacement(
      context,
      MaterialPageRoute<void>(builder: (_) => MachineSetupScreen(machine: m)),
    );
  }

  @override
  Widget build(BuildContext context) {
    const gap = SizedBox(height: 16);
    String? required(String? v) => (v == null || v.trim().isEmpty) ? 'Required' : null;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.machine == null ? 'New machine' : 'Edit machine'),
        actions: [TextButton(onPressed: _save, child: const Text('Save'))],
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _label,
              decoration: const InputDecoration(labelText: 'Name (optional)', border: OutlineInputBorder()),
            ),
            gap,
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 3,
                  child: TextFormField(
                    controller: _hostname,
                    autocorrect: false,
                    enableSuggestions: false,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(labelText: 'Host name or IP', border: OutlineInputBorder()),
                    validator: required,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: _port,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: const InputDecoration(labelText: 'Port', border: OutlineInputBorder()),
                    validator: (v) {
                      final p = int.tryParse(v ?? '');
                      return (p == null || p < 1 || p > 65535) ? '1–65535' : null;
                    },
                  ),
                ),
              ],
            ),
            gap,
            TextFormField(
              controller: _username,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(labelText: 'Username', border: OutlineInputBorder()),
              validator: required,
            ),
            gap,
            const Text('No password is needed: this phone has a key of its own, which can do nothing on the machine but talk to '
                'the Pocket Decisions helper. The next screen shows how to let it in.'),
          ],
        ),
      ),
    );
  }
}
