import 'package:flutter/material.dart';

import '../models/server.dart';
import '../services/picture_services.dart';

/// Chooses the service that makes pictures, one of [makers], and its model.
class PictureMakerFields extends StatelessWidget {
  const PictureMakerFields({
    super.key,
    required this.makers,
    required this.maker,
    required this.model,
    required this.onChanged,
  });

  /// The services that can be used, of [pictureMakers]; at least one
  final Set<String> makers;
  final String maker;
  final String model;
  final void Function(String maker, String model) onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      if (makers.length > 1)
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: [
            for (final MapEntry(:key, :value) in pictureMakers.entries)
              if (makers.contains(key))
                ButtonSegment(value: key, label: Text(value)),
          ],
          selected: {maker},
          onSelectionChanged: (v) =>
              onChanged(v.single, pictureModels[v.single]!.keys.first),
        ),
      DropdownButtonFormField<String>(
        // Another list for each service
        key: ValueKey(maker),
        initialValue: model,
        isExpanded: true,
        decoration: const InputDecoration(
          labelText: 'Model',
          border: OutlineInputBorder(),
        ),
        items: [
          for (final MapEntry(:key, :value) in {
            ...pictureModels[maker]!,
            // Set elsewhere
            if (!pictureModels[maker]!.containsKey(model)) model: model,
          }.entries)
            DropdownMenuItem(
              value: key,
              child: Text(value, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (v) {
          if (v != null) onChanged(maker, v);
        },
      ),
    ],
  );
}

/// Asks what the pictures the server makes for a schedule should show, and which
/// service makes them.
class FramePromptFields extends StatelessWidget {
  const FramePromptFields({
    super.key,
    required this.makers,
    required this.prompt,
    required this.onChanged,
  });

  /// The services the server has a key for
  final Set<String> makers;
  final FramePrompt prompt;
  final ValueChanged<FramePrompt> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      TextFormField(
        initialValue: prompt.text,
        minLines: 3,
        maxLines: 6,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(
          labelText: 'What should the pictures show?',
          hintText: 'A lighthouse at dusk, painted in oil',
          border: OutlineInputBorder(),
          alignLabelWithHint: true,
        ),
        onChanged: (text) =>
            onChanged((maker: prompt.maker, model: prompt.model, text: text)),
      ),
      if (makers.contains(prompt.maker))
        PictureMakerFields(
          makers: makers,
          maker: prompt.maker,
          model: prompt.model,
          onChanged: (maker, model) =>
              onChanged((maker: maker, model: model, text: prompt.text)),
        ),
      Text(
        makers.isEmpty
            ? 'Your PhotoFrame server needs an OpenAI or Google Gemini API '
                  'key for this. Add one in its settings.'
            : 'Your server makes a new picture each time, which may cost you '
                  'something.',
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    ],
  );
}

/// Asks for a schedule's [prompt]. Pops with it, or with nothing.
class FramePromptDialog extends StatefulWidget {
  const FramePromptDialog({
    super.key,
    required this.makers,
    required this.prompt,
  });

  final Set<String> makers;
  final FramePrompt prompt;

  @override
  State<FramePromptDialog> createState() => _FramePromptDialogState();
}

class _FramePromptDialogState extends State<FramePromptDialog> {
  late var _prompt = usablePrompt(widget.prompt, widget.makers);

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('AI Generation'),
    scrollable: true,
    content: SizedBox(
      width: 480,
      child: FramePromptFields(
        makers: widget.makers,
        prompt: _prompt,
        onChanged: (prompt) => setState(() => _prompt = prompt),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: widget.makers.isEmpty || _prompt.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, _prompt),
        child: const Text('Save'),
      ),
    ],
  );
}
