import 'package:flutter/material.dart';

/// Prompts to start from. Panels have a few strong colors, so these ask for
/// clear shapes and styles that need no more than that.
const examplePrompts = {
  'Woodblock print':
      'A small fishing boat below a snowy mountain at sunrise, as a Japanese '
      'woodblock print with flat colors and bold outlines',
  'Oil painting':
      'A lighthouse on a rocky coast at dusk, as an oil painting with thick '
      'brush strokes and warm light in the windows',
  'Travel poster':
      'A red mountain train crossing a stone bridge, as a vintage travel '
      'poster in a few strong colors, without any text',
  'Paper cut':
      'A fox in a forest of tall pines, as layered cut paper in red, yellow, '
      'green and blue',
  'Ink drawing':
      'An old pine on a cliff above the clouds, as a black ink drawing on '
      'white paper with a single red sun',
  'Watercolor':
      'A field of poppies under a wide summer sky, as a loose watercolor on '
      'white paper',
  'Stained glass':
      'A blue bird among yellow flowers, as a stained glass window with thick '
      'black lines',
  'Picture book':
      'A bear reading by lantern light in front of its tent, as a picture '
      'book illustration, without any text',
};

/// Asks what a picture should show, with [examplePrompts] to start from.
class PromptField extends StatefulWidget {
  const PromptField({
    super.key,
    required this.initial,
    required this.onChanged,
  });

  final String initial;

  /// Told of what is typed and of an example taken
  final ValueChanged<String> onChanged;

  @override
  State<PromptField> createState() => _PromptFieldState();
}

class _PromptFieldState extends State<PromptField> {
  late final _text = TextEditingController(text: widget.initial);

  /// The owner's own words, while an example is in their place
  String? _replaced;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _fill(String text, {String? replaced}) {
    setState(() => _replaced = replaced);
    _text.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    widget.onChanged(text);
  }

  void _take(String example) {
    final now = _text.text;
    final own = now.trim().isNotEmpty && !examplePrompts.containsValue(now);
    // From one example to the next, the way back stays
    _fill(example, replaced: own ? now : _replaced);
  }

  void _typed(String text) {
    if (_replaced != null) setState(() => _replaced = null);
    widget.onChanged(text);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _text,
          minLines: 3,
          maxLines: 6,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            labelText: 'Prompt',
            hintText: 'Describe a picture, or start from an example',
            border: const OutlineInputBorder(),
            alignLabelWithHint: true,
            // Here rather than among the examples, which scroll away
            suffixIcon: switch (_replaced) {
              final own? => IconButton(
                icon: const Icon(Icons.undo),
                tooltip: 'Undo',
                onPressed: () => _fill(own),
              ),
              null => null,
            },
          ),
          onChanged: _typed,
        ),
        const SizedBox(height: 4),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            spacing: 8,
            children: [
              Text(
                'Examples',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              for (final MapEntry(:key, :value) in examplePrompts.entries)
                ActionChip(label: Text(key), onPressed: () => _take(value)),
            ],
          ),
        ),
      ],
    );
  }
}
