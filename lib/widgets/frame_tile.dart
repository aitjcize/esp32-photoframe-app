import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/device.dart';
import 'frame_picture.dart';

/// How a saved frame can be reached, as its label says
enum FrameStatus {
  online('Online'),
  canWake('Asleep, tap to wake'),
  away('Asleep or offline'),
  starting('Joining your WiFi…');

  const FrameStatus(this.label);
  final String label;
}

/// Ties a frame's picture in the list to the one on its own screen.
String framePictureTag(Device device) =>
    'frame-picture:${device.onlineKey}:${device.port}';

/// A frame on the wall, with its label below as in a museum.
class FrameTile extends StatelessWidget {
  const FrameTile({
    super.key,
    required this.name,
    required this.status,
    this.picture,
    this.heroTag,
    this.onTap,
    this.onOptions,
  });

  final String name;
  final FrameStatus status;
  final Uint8List? picture;
  final String? heroTag;
  final VoidCallback? onTap;
  final VoidCallback? onOptions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final framed = Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 14),
      child: FramePicture.bytes(picture),
    );
    return InkWell(
      onTap: onTap,
      onLongPress: onOptions,
      borderRadius: BorderRadius.circular(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: SizedBox(
              width: double.infinity,
              child: switch (heroTag) {
                null => framed,
                final tag => Hero(tag: tag, child: framed),
              },
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 8, bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          _marker(scheme),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              status.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (onOptions != null)
                IconButton(
                  onPressed: onOptions,
                  tooltip: 'Options for $name',
                  icon: Icon(Icons.more_vert, color: scheme.onSurfaceVariant),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _marker(ColorScheme scheme) => switch (status) {
    FrameStatus.online => const Icon(
      Icons.circle,
      size: 8,
      color: Color(0xFF2E9E5B),
    ),
    FrameStatus.canWake => Icon(
      Icons.bluetooth,
      size: 13,
      color: scheme.primary,
    ),
    FrameStatus.away => Icon(
      Icons.circle_outlined,
      size: 8,
      color: scheme.outline,
    ),
    FrameStatus.starting => const SizedBox.square(
      dimension: 10,
      child: CircularProgressIndicator(strokeWidth: 2),
    ),
  };
}
