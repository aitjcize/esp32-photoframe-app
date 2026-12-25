import 'package:flutter/material.dart';

import '../services/server_client.dart';

/// What went wrong, in words for the owner.
String reasonOf(Object error) =>
    error is ServerException ? error.message : '$error';

/// Shows [text] at the bottom, in place of what was there.
void say(BuildContext context, String text) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text)));

/// Asks whether to go on. [yes] says what happens then.
Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String text,
  required String yes,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(yes),
          ),
        ],
      ),
    ) ==
    true;

/// Asks for a line of text, [initial] at first; [plain] if it isn't words. Null
/// if there is none.
Future<String?> askText(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  String yes = 'Save',
  bool obscure = false,
  bool plain = false,
}) => showDialog<String>(
  context: context,
  builder: (_) => _TextDialog(
    title: title,
    label: label,
    initial: initial,
    yes: yes,
    obscure: obscure,
    plain: plain || obscure,
  ),
);

class _TextDialog extends StatefulWidget {
  const _TextDialog({
    required this.title,
    required this.label,
    required this.initial,
    required this.yes,
    required this.obscure,
    required this.plain,
  });

  final String title;
  final String label;
  final String initial;
  final String yes;
  final bool obscure;
  final bool plain;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() {
    // Spaces can be part of a password
    final text = widget.obscure ? _text.text : _text.text.trim();
    if (text.isNotEmpty) Navigator.pop(context, text);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _text,
      autofocus: true,
      obscureText: widget.obscure,
      autocorrect: !widget.plain,
      textCapitalization: widget.plain
          ? TextCapitalization.none
          : TextCapitalization.sentences,
      decoration: InputDecoration(labelText: widget.label),
      onSubmitted: (_) => _done(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _done, child: Text(widget.yes)),
    ],
  );
}

/// In place of a page that could not be loaded.
class LoadProblem extends StatelessWidget {
  const LoadProblem(this.message, {super.key, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          Text(message, textAlign: TextAlign.center),
          FilledButton(onPressed: onRetry, child: const Text('Try again')),
        ],
      ),
    ),
  );
}
