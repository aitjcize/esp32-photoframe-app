import 'package:flutter/material.dart';

import '../widgets/frame_picture.dart';

/// One photo, framed, with what can be done with it. Pops with the action
/// chosen. The photo grows out of the thumbnail with the same [heroTag].
class PhotoView<T> extends StatelessWidget {
  const PhotoView({
    super.key,
    required this.heroTag,
    required this.image,
    this.caption = '',
    this.show,
    this.actions = const [],
  });

  final Object heroTag;
  final ImageProvider image;
  final String caption;

  /// What the button that puts it on the frame pops with. Null: no button.
  final T? show;
  final List<({IconData icon, String label, T action})> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: const CloseButton(),
        actions: [
          for (final (:icon, :label, :action) in actions)
            IconButton(
              icon: Icon(icon),
              tooltip: label,
              onPressed: () => Navigator.pop(context, action),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                child: Hero(
                  tag: heroTag,
                  child: FramePicture(image: image, semanticLabel: caption),
                ),
              ),
            ),
            if (caption.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                child: Text(
                  caption,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (show case final show?)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(context, show),
                    child: const Text('Show on frame'),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
