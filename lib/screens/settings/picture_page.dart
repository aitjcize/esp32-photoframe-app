import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/device.dart';
import '../../models/server.dart';
import '../../providers/device_provider.dart';
import '../../providers/server_provider.dart';
import '../../services/epaper/calibration.dart';
import '../../services/epaper/image_processor.dart' show ScaleMode;
import '../../services/epaper/panel.dart';
import '../../services/epaper/processing_settings.dart';
import '../../services/server_client.dart';
import '../../widgets/processing_controls.dart';
import '../../widgets/settings_group.dart';
import '../picture_style_screen.dart';
import '../schedule_editing.dart';
import 'calibration_page.dart';
import 'processing_page.dart';
import 'settings_page.dart';

/// How pictures look on the frame.
class PicturePage extends StatelessWidget {
  const PicturePage({super.key});

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'Picture',
    children: (context, provider, config) => [
      _Look(provider.processingSettings, provider.displayType),
      SettingsGroup(
        title: 'Mounting',
        children: [
          SettingRow(
            'Orientation',
            config.displayOrientation == 'portrait' ? 'Portrait' : 'Landscape',
            onTap: () => pickSetting(
              context,
              provider,
              'Orientation',
              'display_orientation',
              {'landscape': 'Landscape', 'portrait': 'Portrait'},
            ),
          ),
          // Turned by a quarter is Orientation's: the panel's data can only
          // be flipped
          SwitchListTile(
            title: const Text('Upside down'),
            subtitle: const Text('For a frame hung the other way up'),
            value: isUpsideDown(config.displayRotationDeg, provider.board),
            onChanged: provider.board.isEmpty
                ? null
                : (v) => saveSettings(context, provider, {
                    'display_rotation_deg': v
                        ? 180 - usualRotationOf(provider.board)
                        : usualRotationOf(provider.board),
                  }),
          ),
        ],
      ),
    ],
  );
}

/// How pictures are processed, and what the server adds to them if it has the
/// open frame.
class _Look extends StatefulWidget {
  const _Look(this.processing, this.displayType);

  final Map<String, dynamic>? processing;
  final String displayType;

  @override
  State<_Look> createState() => _LookState();
}

class _LookState extends State<_Look> {
  ServerFrame? _frame;

  @override
  void initState() {
    super.initState();
    _find();
  }

  Future<void> _find() async {
    final server = context.read<ServerProvider?>();
    final provider = context.read<DeviceProvider>();
    if (server == null || !server.isConnected) return;
    try {
      final frame = matchServerFrame(
        await server.frames(),
        number: provider.stored?.frameAt(server.address)?.id,
        frameId: provider.systemInfo?.deviceId ?? provider.device?.id ?? '',
        host: provider.device?.address ?? '',
      );
      if (mounted) setState(() => _frame = frame);
    } on ServerException catch (e) {
      debugPrint('The frame on the server: $e');
    }
  }

  @override
  Widget build(BuildContext context) => SettingsGroup(
    title: 'Look',
    children: [
      SettingRow(
        'Image processing',
        _summary,
        onTap: () => openSettingsPage(context, const ProcessingPage()),
      ),
      if (canCalibrate(widget.displayType))
        SettingRow(
          'Calibration',
          grayLevelsOf(widget.displayType) == null
              ? 'What the colors look like on the panel'
              : 'How bright black and white are on the panel',
          onTap: () => openSettingsPage(context, const CalibrationPage()),
        ),
      if (_frame case final frame? when frame.hasStyle)
        SettingRow(
          'Picture style',
          frame.hasPages
              ? 'Date, weather and events'
              : 'Collage, date, weather and events',
          onTap: () =>
              openSettingsPage(context, PictureStyleScreen(frame: frame)),
        ),
    ],
  );

  String get _summary {
    final json = widget.processing;
    if (json == null) return 'Colors, contrast and fit';
    final settings = ProcessingSettings.fromJson(json);
    final preset = presetName(presetOf(settings.params));
    return settings.scaleMode == ScaleMode.fit
        ? '$preset, shows all of a photo'
        : '$preset, fills the frame';
  }
}
