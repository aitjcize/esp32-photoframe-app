import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_gallery_saver_plus/image_gallery_saver_plus.dart';

import '../services/picture_services.dart';

/// Asks what a picture should show, has it made, and shows it.
class PictureForm extends StatefulWidget {
  const PictureForm({
    super.key,
    required this.makers,
    required this.make,
    required this.actions,
    this.portrait,
    this.note = '',
  });

  /// The services that can be used, of [pictureMakers]; at least one
  final Set<String> makers;
  final Future<Uint8List> Function(PictureRequest request) make;

  /// What can be done with the picture, next to saving it on the phone
  final Widget Function(Uint8List picture) actions;

  /// The frame's orientation; null asks
  final bool? portrait;
  final String note;

  @override
  State<PictureForm> createState() => _PictureFormState();
}

class _PictureFormState extends State<PictureForm> {
  final _prompt = TextEditingController();
  late String _maker;
  late String _model;
  bool _portrait = false;
  bool _making = false;
  Uint8List? _picture;

  @override
  void initState() {
    super.initState();
    _use(pictureMakers.keys.firstWhere(widget.makers.contains));
  }

  @override
  void didUpdateWidget(PictureForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.makers.contains(_maker)) {
      _use(pictureMakers.keys.firstWhere(widget.makers.contains));
    }
  }

  void _use(String maker) {
    _maker = maker;
    _model = pictureModels[maker]!.keys.first;
  }

  @override
  void dispose() {
    _prompt.dispose();
    super.dispose();
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _create() async {
    final prompt = _prompt.text.trim();
    if (prompt.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _making = true;
      _picture = null;
    });
    try {
      final picture = await widget.make((
        maker: _maker,
        model: _model,
        prompt: prompt,
        portrait: widget.portrait ?? _portrait,
      ));
      if (mounted) setState(() => _picture = picture);
    } catch (e) {
      _say('Generation failed: $e');
    } finally {
      if (mounted) setState(() => _making = false);
    }
  }

  Future<void> _save(Uint8List picture) async {
    try {
      await ImageGallerySaverPlus.saveImage(
        picture,
        quality: 95,
        name: 'ai-generated-${DateTime.now().millisecondsSinceEpoch}',
      );
      _say('Saved to photo album');
    } catch (e) {
      _say('Failed to save: $e');
    }
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      TextField(
        controller: _prompt,
        minLines: 3,
        maxLines: 6,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(
          labelText: 'What should it show?',
          hintText: 'A lighthouse at dusk, painted in oil',
          border: OutlineInputBorder(),
          alignLabelWithHint: true,
        ),
      ),
      const SizedBox(height: 12),
      if (widget.portrait == null) ...[
        SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: false, label: Text('Landscape')),
            ButtonSegment(value: true, label: Text('Portrait')),
          ],
          selected: {_portrait},
          onSelectionChanged: (v) => setState(() => _portrait = v.single),
        ),
        const SizedBox(height: 12),
      ],
      if (widget.makers.length > 1) ...[
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: [
            for (final MapEntry(:key, :value) in pictureMakers.entries)
              if (widget.makers.contains(key))
                ButtonSegment(value: key, label: Text(value)),
          ],
          selected: {_maker},
          onSelectionChanged: (v) => setState(() => _use(v.single)),
        ),
        const SizedBox(height: 12),
      ],
      DropdownButtonFormField<String>(
        // Another list for each service
        key: ValueKey(_maker),
        initialValue: _model,
        isExpanded: true,
        decoration: const InputDecoration(
          labelText: 'Model',
          border: OutlineInputBorder(),
        ),
        items: [
          for (final MapEntry(:key, :value) in pictureModels[_maker]!.entries)
            DropdownMenuItem(
              value: key,
              child: Text(value, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (v) {
          if (v != null) setState(() => _model = v);
        },
      ),
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: _making ? null : _create,
        icon: _making
            ? const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.auto_awesome),
        label: Text(_making ? 'Creating…' : 'Create'),
      ),
      if (widget.note.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            widget.note,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      if (_picture case final picture?) ...[
        const SizedBox(height: 16),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Image.memory(picture, fit: BoxFit.contain),
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: widget.actions(picture)),
            const SizedBox(width: 8),
            IconButton(
              onPressed: () => _save(picture),
              icon: const Icon(Icons.save_alt),
              tooltip: 'Save to photo album',
            ),
          ],
        ),
      ],
    ],
  );
}
