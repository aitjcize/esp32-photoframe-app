import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_gallery_saver_plus/image_gallery_saver_plus.dart';

import '../services/picture_services.dart';
import 'picture_maker_fields.dart';
import 'prompt_field.dart';

/// Asks what a picture should show, has it made, and shows it.
class PictureForm extends StatefulWidget {
  const PictureForm({
    super.key,
    required this.makers,
    required this.make,
    required this.actions,
    this.portrait,
    this.waiting = false,
    this.grayscale = false,
    this.frameField,
    this.note = '',
  });

  /// The services that can be used, of [pictureMakers]; at least one
  final Set<String> makers;
  final Future<Uint8List> Function(PictureRequest request) make;

  /// What can be done with the picture, next to saving it on the phone
  final Widget Function(Uint8List picture) actions;

  /// The frame's orientation; null asks
  final bool? portrait;

  /// Whether what is needed of the frame is still to come
  final bool waiting;

  /// Whether the frame has no colors
  final bool grayscale;

  /// Chooses the frame, if there is a choice
  final Widget? frameField;
  final String note;

  @override
  State<PictureForm> createState() => _PictureFormState();
}

class _PictureFormState extends State<PictureForm> {
  String _prompt = '';
  late String _maker;
  late String _model;
  bool _portrait = false;
  bool _making = false;

  /// Whether what was used last is known
  bool _ready = false;
  Uint8List? _picture;

  @override
  void initState() {
    super.initState();
    _use(pictureMakers.keys.firstWhere(widget.makers.contains));
    unawaited(_restore());
  }

  Future<void> _restore() async {
    final last = await LastPictureRequest.load();
    if (!mounted) return;
    setState(() {
      _ready = true;
      if (last == null) return;
      _prompt = last.prompt;
      _portrait = last.portrait;
      if (!widget.makers.contains(last.maker)) return;
      _use(last.maker);
      // One no longer offered may be gone
      if (pictureModels[last.maker]!.containsKey(last.model)) {
        _model = last.model;
      }
    });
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

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _create() async {
    final prompt = _prompt.trim();
    if (prompt.isEmpty) return;
    FocusScope.of(context).unfocus();
    // The last picture stays: it was paid for, and this one may fail
    setState(() => _making = true);
    try {
      PictureRequest request(String prompt, bool portrait) =>
          (maker: _maker, model: _model, prompt: prompt, portrait: portrait);
      // What was chosen here, without what the frame adds
      unawaited(LastPictureRequest.save(request(prompt, _portrait)));
      final picture = await widget.make(
        request(
          // As the server asks for its frames' own pictures (ai_generation.go)
          widget.grayscale
              ? '$prompt Black and white, grayscale, high tonal contrast.'
              : prompt,
          widget.portrait ?? _portrait,
        ),
      );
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
  Widget build(BuildContext context) => !_ready
      ? const SizedBox.shrink()
      : ListView(
          padding: const EdgeInsets.all(16),
          children: [
            PromptField(
              initial: _prompt,
              onChanged: (text) => setState(() => _prompt = text),
            ),
            const SizedBox(height: 12),
            if (widget.frameField case final field?) ...[
              field,
              const SizedBox(height: 12),
            ],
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
            PictureMakerFields(
              makers: widget.makers,
              maker: _maker,
              model: _model,
              onChanged: (maker, model) => setState(() {
                _maker = maker;
                _model = model;
              }),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _making || widget.waiting ? null : _create,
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
