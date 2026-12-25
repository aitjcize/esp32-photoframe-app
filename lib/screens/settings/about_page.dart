import 'package:flutter/material.dart';

import '../../providers/device_provider.dart';
import '../../services/saved_devices.dart';
import '../../widgets/settings_group.dart';
import '../frame_screen.dart';
import 'settings_page.dart';
import 'settings_transfer.dart';

/// What the frame is, and what concerns all of it.
class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'About this frame',
    children: (context, provider, config) {
      final info = provider.systemInfo;
      final red = Theme.of(context).colorScheme.error;
      return [
        SettingsGroup(
          children: [
            SettingRow(
              'Frame name',
              config.deviceName,
              onTap: () => editText(
                context,
                provider,
                'Frame name',
                config.deviceName,
                'device_name',
              ),
            ),
            if (info != null) ...[
              _fact('Model', info.board),
              _fact(
                'Display',
                '${info.displayWidth}\u00D7${info.displayHeight}',
              ),
              _fact('Firmware', info.firmwareVersion),
              _fact('ID', info.deviceId),
            ],
          ],
        ),
        SettingsGroup(
          title: 'Settings',
          children: [
            ListTile(
              title: const Text('Export settings'),
              subtitle: const Text('Copy them, to keep or for another frame'),
              leading: const Icon(Icons.upload),
              onTap: () => exportSettings(context),
            ),
            ListTile(
              title: const Text('Import settings'),
              leading: const Icon(Icons.download),
              onTap: () => importSettings(context),
            ),
            ListTile(
              title: Text('Factory reset', style: TextStyle(color: red)),
              leading: Icon(Icons.restore, color: red),
              onTap: () => _factoryReset(context, provider),
            ),
          ],
        ),
      ];
    },
  );

  static Widget _fact(String name, String value) =>
      ListTile(title: Text(name), subtitle: SelectableText(value));
}

void _factoryReset(BuildContext context, DeviceProvider provider) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Factory reset'),
      content: const Text(
        'This will erase all settings and WiFi credentials. '
        'The frame restarts to be set up again.\n\n'
        'This cannot be undone.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Reset'),
        ),
      ],
    ),
  );

  if (confirmed != true) return;

  try {
    final device = provider.device!;
    final frameId = provider.systemInfo?.deviceId;
    await provider.apiClient!.factoryReset();
    provider.disconnect();
    await SavedDevices.clearWakeTarget(device, frameId: frameId);
    // It has to be set up again, which saves it anew
    await SavedDevices.removeDevice(device);
    if (context.mounted) {
      leaveFrame(context);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('The frame was reset. Set it up again to use it.'),
        ),
      );
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Failed: $e')));
    }
  }
}
