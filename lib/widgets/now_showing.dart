import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/device_provider.dart';
import 'frame_picture.dart';
import 'frame_tile.dart';

/// What the open frame shows now, and the button for the next picture.
class NowShowing extends StatelessWidget {
  const NowShowing({super.key, required this.onNext, required this.busy});

  /// Null for a frame that doesn't answer
  final VoidCallback? onNext;

  /// The panel is being redrawn, which takes it up to half a minute
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final provider = context.watch<DeviceProvider>();
    final device = provider.device;
    final picture = Padding(
      padding: const EdgeInsets.all(6),
      child: FramePicture.bytes(
        provider.picture,
        shape: provider.shape,
        note: noPictureYet,
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Column(
        spacing: 8,
        children: [
          SizedBox(
            width: double.infinity,
            height: 208,
            child: device == null
                ? picture
                : Hero(tag: framePictureTag(device), child: picture),
          ),
          Wrap(
            spacing: 16,
            runSpacing: 4,
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                onNext == null
                    ? 'Asleep or offline'
                    : provider.asleep
                    ? 'Asleep, showing this'
                    : provider.throughServer
                    ? 'On the frame now, through your server'
                    : 'On the frame now',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (onNext != null)
                OutlinedButton.icon(
                  onPressed: busy ? null : onNext,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  icon: busy
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.skip_next, size: 20),
                  label: Text(busy ? 'Updating…' : 'Next picture'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
