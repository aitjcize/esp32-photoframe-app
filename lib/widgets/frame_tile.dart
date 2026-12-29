import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/device.dart';
import 'battery_label.dart';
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

/// Shown for a frame whose picture this phone hasn't seen.
const noPictureYet = 'No picture yet';

/// Ties a frame's picture in the list to the one on its own screen.
String framePictureTag(Device device) =>
    'frame-picture:${device.onlineKey}:${device.port}';

/// A frame on the wall, with its label below as in a museum. As wide as it is
/// given, and as high as its picture needs.
class FrameTile extends StatelessWidget {
  const FrameTile({
    super.key,
    required this.name,
    required this.status,
    this.picture,
    this.shape,
    this.battery,
    this.heroTag,
    this.onTap,
    this.onOptions,
  });

  final String name;
  final FrameStatus status;
  final Uint8List? picture;

  /// Of its panel; see [FramePicture.shape]
  final double? shape;

  /// As it last said
  final FrameBattery? battery;
  final String? heroTag;
  final VoidCallback? onTap;
  final VoidCallback? onOptions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    // An upright one hangs taller, up to a point
    final framed = LayoutBuilder(
      builder: (context, box) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: math.min(box.maxWidth * 1.35, 380),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 14),
          child: FramePicture.bytes(
            picture,
            shape: shape,
            note: status == FrameStatus.starting ? null : noPictureYet,
            shrinkWrap: true,
          ),
        ),
      ),
    );
    return InkWell(
      onTap: onTap,
      onLongPress: onOptions,
      borderRadius: BorderRadius.circular(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          switch (heroTag) {
            null => framed,
            final tag => Hero(tag: tag, child: framed),
          },
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Container(
                  // Room for two lines of name, so that side by side the next
                  // frames hang level
                  constraints: BoxConstraints(minHeight: _labelHeight(context)),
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
                          // As wide as the battery below it
                          SizedBox(
                            width: 14,
                            child: Center(child: _marker(scheme)),
                          ),
                          const SizedBox(width: 5),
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
                      if (battery case final battery? when battery.recent) ...[
                        const SizedBox(height: 2),
                        // Only one that is up can tell that it is charging
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: BatteryLabel(
                            status == FrameStatus.online
                                ? battery
                                : battery.asleep,
                          ),
                        ),
                      ],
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

  static double _labelHeight(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scaler = MediaQuery.textScalerOf(context);
    double line(TextStyle style) =>
        scaler.scale(style.fontSize!) * (style.height ?? 1.2);
    return 2 * line(text.titleMedium!) + 2 + line(text.bodySmall!) + 8;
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
