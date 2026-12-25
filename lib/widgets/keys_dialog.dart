import 'package:flutter/material.dart';

import '../services/picture_services.dart';
import 'dialogs.dart';

/// Has the owner change the API keys kept on this phone. Whether they were.
Future<bool> editPictureKeys(BuildContext context) async {
  var keys = const <String, String>{};
  try {
    keys = await PictureKeys.load();
  } catch (e) {
    debugPrint('Reading the API keys: $e');
  }
  if (!context.mounted) return false;
  final given = await showDialog<Map<String, String>>(
    context: context,
    builder: (_) => _KeysDialog(keys),
  );
  if (given == null) return false;
  try {
    await PictureKeys.save(given);
  } catch (e) {
    if (context.mounted) say(context, 'The keys were not saved: $e');
  }
  return true;
}

/// Edits the API keys on this phone. Pops with them.
class _KeysDialog extends StatefulWidget {
  const _KeysDialog(this.keys);

  final Map<String, String> keys;

  @override
  State<_KeysDialog> createState() => _KeysDialogState();
}

class _KeysDialogState extends State<_KeysDialog> {
  static const _labels = {
    'openai': 'OpenAI API key',
    'google': 'Google Gemini API key',
  };
  late final _fields = {
    for (final maker in _labels.keys)
      maker: TextEditingController(text: widget.keys[maker]),
  };

  @override
  void dispose() {
    for (final field in _fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('API keys'),
    scrollable: true,
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        const Text('One is enough. They are kept on this phone only.'),
        for (final MapEntry(key: maker, value: label) in _labels.entries)
          TextField(
            controller: _fields[maker],
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: label,
              border: const OutlineInputBorder(),
            ),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, {
          for (final MapEntry(key: maker, value: field) in _fields.entries)
            maker: field.text.trim(),
        }),
        child: const Text('Save'),
      ),
    ],
  );
}
