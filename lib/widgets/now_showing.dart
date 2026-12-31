import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/firmware_update.dart';
import '../providers/device_provider.dart';
import '../providers/server_provider.dart';
import '../screens/photo_view.dart';
import 'frame_picture.dart';
import 'frame_tile.dart';

/// What the open frame shows now, larger when tapped, and the button for the
/// next picture.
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
    final device = provider.device, update = provider.firmwareUpdate;
    final picture = Padding(
      padding: const EdgeInsets.all(6),
      child: FramePicture.bytes(
        provider.picture,
        shape: provider.shape,
        note: noPictureYet,
        semanticLabel: 'The picture on the frame',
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
                : GestureDetector(
                    onTap: provider.picture == null
                        ? null
                        : () => _enlarge(context, provider),
                    child: Hero(tag: framePictureTag(device), child: picture),
                  ),
          ),
          Wrap(
            spacing: 16,
            runSpacing: 4,
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                update != null
                    ? _describe(update)
                    : onNext == null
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
              // The frame takes no picture meanwhile
              if (onNext != null && update == null)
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
          if (update != null)
            LinearProgressIndicator(
              value: update.restarting || update.percent == 0
                  ? null
                  : update.percent / 100,
              borderRadius: BorderRadius.circular(2),
            ),
        ],
      ),
    );
  }

  static void _enlarge(BuildContext context, DeviceProvider provider) {
    final device = provider.device, picture = provider.picture;
    if (device == null || picture == null) return;
    final large = context.read<ServerProvider?>()?.largePicture(
      // One added by its address doesn't have it yet
      device.id.isEmpty
          ? device.copyWith(id: provider.systemInfo?.deviceId)
          : device,
      picture,
    );
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => PhotoView<void>(
          heroTag: framePictureTag(device),
          image: MemoryImage(picture),
          large: large?.then(
            (bytes) => bytes == null ? null : MemoryImage(bytes),
          ),
          enlarge: false,
        ),
      ),
    );
  }

  static String _describe(FirmwareUpdate update) => update.restarting
      ? 'Restarting with the new firmware…'
      : 'Updating the firmware'
            '${update.percent == 0 ? '…' : ', ${update.percent}%'}';
}
