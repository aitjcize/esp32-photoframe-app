import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/device_provider.dart';
import '../services/epaper/image_processor.dart' show ScaleMode;
import '../services/epaper/processing_settings.dart';
import '../widgets/frame_picture.dart';

/// One photo, framed, with what can be done with it. Pops with the action
/// chosen. The photo grows out of the thumbnail with the same [heroTag].
class PhotoView<T> extends StatelessWidget {
  const PhotoView({
    super.key,
    required this.heroTag,
    required this.image,
    this.caption = '',
    this.onFrame = true,
    this.keepFaces = false,
    this.show,
    this.actions = const [],
  });

  final Object heroTag;
  final ImageProvider image;
  final String caption;

  /// Whether it is laid out as the open frame would show it, or whole
  final bool onFrame;

  /// Whether it is still to be cropped to the frame, with the faces in view.
  /// A frame doesn't look for them in the pictures it has.
  final bool keepFaces;

  /// What the button that puts it on the frame pops with. Null: no button.
  final T? show;
  final List<({IconData icon, String label, T action})> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final frame = onFrame ? context.watch<DeviceProvider>() : null;
    final processing = switch (frame?.processingSettings) {
      final json? => ProcessingSettings.fromJson(json),
      null => null,
    };
    FramePicture picture({required bool keepFaces}) => FramePicture(
      image: image,
      shape: frame?.shape,
      around: processing?.scaleMode != ScaleMode.fit
          ? null
          : processing!.background == 'black'
          ? Colors.black
          : Colors.white,
      keepFaces: keepFaces,
      semanticLabel: caption,
    );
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
                  // Looks for faces once it is there, not also on the way
                  flightShuttleBuilder: (_, _, way, _, to) =>
                      way == HeroFlightDirection.push
                      ? picture(keepFaces: false)
                      : (to.widget as Hero).child,
                  child: picture(keepFaces: keepFaces),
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
