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
      child: FramePicture.bytes(provider.picture, note: noPictureYet),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 16, 8),
      child: Row(
        children: [
          SizedBox(
            width: 132,
            height: 96,
            child: device == null
                ? picture
                : Hero(tag: framePictureTag(device), child: picture),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  onNext == null
                      ? 'Asleep or offline'
                      : provider.asleep
                      ? 'Asleep, showing'
                      : 'On the frame now',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (onNext != null) const SizedBox(height: 8),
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
          ),
        ],
      ),
    );
  }
}
