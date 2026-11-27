import 'package:material_ui/material_ui.dart';

import '../core/worker_api.dart';

class NoahNotesScreen extends StatefulWidget {
  const NoahNotesScreen({required this.api, super.key});

  final WorkerApi api;

  @override
  State<NoahNotesScreen> createState() => _NoahNotesScreenState();
}

class _NoahNotesScreenState extends State<NoahNotesScreen> {
  Json? _data;
  bool _busy = true;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _update();
  }

  Future<void> _update([Future<void> Function()? change]) async {
    setState(() => _busy = true);
    try {
      if (change != null) await change();
      final data = await widget.api.noahNotes();
      if (mounted)
        setState(() {
          _data = data;
          _loadFailed = false;
        });
    } catch (error) {
      if (mounted) {
        setState(() => _loadFailed = true);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(requestError(error))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit([Json? note]) async {
    var content = note?['content'] as String? ?? '';
    final saved = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(note == null ? 'Add a note' : 'Edit note'),
        content: TextFormField(
          initialValue: content,
          maxLength: 200,
          maxLines: 3,
          decoration: const InputDecoration(
            labelText: 'What should Noah remember?',
          ),
          onChanged: (value) => content = value,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              if (content.trim().isNotEmpty)
                Navigator.pop(context, content.trim());
            },
            child: const Text('Save note'),
          ),
        ],
      ),
    );
    if (saved == null || !mounted) return;
    await _update(
      () => widget.api.saveNoahNote(saved, id: note?['id'] as String?),
    );
  }

  Future<void> _delete(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this note?'),
        content: const Text(
          'Noah will stop using the saved note. It may still appear in your chat history.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete note'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted)
      await _update(() => widget.api.deleteNoahNote(id));
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _data?['enabled'] == true;
    final notes = (_data?['notes'] as List? ?? []).cast<Json>();
    return Scaffold(
      appBar: AppBar(title: const Text('Noah’s notes')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Save study goals, routines, or preferences you want Noah to use in future chats. Saved notes stay until you delete them, even after chat history expires.',
          ),
          SwitchListTile(
            title: const Text('Use notes in chats'),
            subtitle: const Text(
              'Relevant notes are sent to the AI service when enabled.',
            ),
            value: enabled,
            onChanged: _busy || _loadFailed
                ? null
                : (value) =>
                      _update(() => widget.api.setNoahNotesEnabled(value)),
          ),
          if (_loadFailed)
            TextButton(
              onPressed: _busy ? null : () => _update(),
              child: const Text('Reload notes'),
            ),
          if (_busy) const LinearProgressIndicator(),
          if (enabled && notes.length < 30)
            TextButton.icon(
              onPressed: _busy || _loadFailed ? null : () => _edit(),
              icon: const Icon(Icons.add),
              label: const Text('Add note'),
            ),
          for (final note in notes)
            ListTile(
              title: Text(note['content'] as String),
              onTap: _busy || _loadFailed ? null : () => _edit(note),
              trailing: IconButton(
                tooltip: 'Delete note',
                icon: const Icon(Icons.delete_outline),
                onPressed: _busy || _loadFailed
                    ? null
                    : () => _delete(note['id'] as String),
              ),
            ),
        ],
      ),
    );
  }
}
