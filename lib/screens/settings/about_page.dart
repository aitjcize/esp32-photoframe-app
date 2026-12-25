import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/device.dart';
import '../../providers/device_provider.dart';
import '../../services/saved_devices.dart';
import '../../widgets/settings_group.dart';
import '../frame_screen.dart';
import 'panel_dialog.dart';
import 'settings_page.dart';
import 'settings_transfer.dart';
import 'troubleshooting_page.dart';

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
              if (info.panels.length > 1)
                SettingRow(
                  'Panel',
                  info.panels
                          .where((p) => p.id == info.panel)
                          .firstOrNull
                          ?.label ??
                      'Not known',
                  onTap: () => showDialog<void>(
                    context: context,
                    barrierDismissible: false,
                    builder: (_) => PanelDialog(provider),
                  ),
                ),
              _fact('Firmware', info.firmwareVersion),
              _fact('ID', info.deviceId),
            ],
          ],
        ),
        if (info != null) const _Climate(),
        if (TroubleshootingPage.has(provider))
          SettingsGroup(
            children: [
              SettingRow(
                'Troubleshooting',
                info?.lastCrash == null ? 'Debug log' : 'The frame crashed',
                onTap: () =>
                    openSettingsPage(context, const TroubleshootingPage()),
              ),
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

/// How warm and humid it is at the frame, on one that can tell.
class _Climate extends StatefulWidget {
  const _Climate();

  @override
  State<_Climate> createState() => _ClimateState();
}

class _ClimateState extends State<_Climate> {
  SensorInfo? _reading;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final reading = await context
          .read<DeviceProvider>()
          .apiClient
          ?.getSensor();
      if (mounted) setState(() => _reading = reading);
    } catch (_) {
      // As good as none
    }
  }

  @override
  Widget build(BuildContext context) => switch (_reading) {
    final reading? => SettingsGroup(
      children: [
        AboutPage._fact(
          'Temperature and humidity',
          '${reading.temperature.toStringAsFixed(1)} °C \u2022 '
              '${reading.humidity.round()}%',
        ),
      ],
    ),
    null => const SizedBox.shrink(),
  };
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
