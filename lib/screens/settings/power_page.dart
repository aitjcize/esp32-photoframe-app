import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../models/bluetooth_wake.dart';
import '../../models/device.dart';
import '../../providers/device_provider.dart';
import '../../services/server_client.dart';
import '../../services/stored_settings.dart';
import '../../services/api_client.dart';
import '../../widgets/battery_label.dart';
import '../../widgets/settings_group.dart';
import '../bluetooth_wake_dialog.dart';
import '../frame_screen.dart';
import '../schedule_editing.dart';
import 'settings_page.dart';

/// The battery, and when the frame sleeps.
class PowerPage extends StatelessWidget {
  const PowerPage({super.key});

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'Power',
    someNeedFrame: true,
    children: (context, provider, config) {
      final here = provider.stored == null;
      final battery = provider.batteryInfo;
      return [
        if (here && battery != null && battery.batteryConnected)
          SettingsGroup(children: [_BatteryTile(battery)]),
        if (config.lowBatteryBadge case final on?)
          SettingsGroup(
            title: 'Low battery',
            children: [
              SwitchListTile(
                title: const Text('Low battery badge'),
                subtitle: const Text(
                  'On the picture when the battery needs charging',
                ),
                value: on,
                onChanged: (v) => saveSettings(context, provider, {
                  'low_battery_indicator': v,
                }),
              ),
              if (config.lowBatteryThreshold case final percent? when on)
                SettingRow(
                  'Low battery threshold',
                  '$percent% or less',
                  onTap: () => pickSetting(
                    context,
                    provider,
                    'Low battery threshold',
                    'low_battery_threshold',
                    {for (var p = 5; p <= 50; p += 5) p: '$p% or less'},
                  ),
                ),
            ],
          ),
        SettingsGroup(
          title: 'Sleep',
          children: [
            SwitchListTile(
              title: const Text('Deep sleep'),
              subtitle: Text(
                config.deepSleepEnabled
                    ? 'Sleep between rotations to save battery'
                    : 'Off: the frame is always on, which empties a battery '
                          'fast. Only for one on USB power.',
              ),
              value: config.deepSleepEnabled,
              onChanged: (v) =>
                  saveSettings(context, provider, {'deep_sleep_enabled': v}),
            ),
            if (config.bluetoothWake case final wake? when here)
              ListTile(
                title: const Text('Bluetooth wake'),
                subtitle: Text(
                  !wake.enabled
                      ? 'Off'
                      : wake.builtin
                      ? 'Built-in radio'
                      : '${wake.effectiveMode.module} \u00B7 GPIO ${wake.gpio}',
                ),
                trailing: const Icon(Icons.bluetooth),
                onTap: () => _editBluetoothWake(context, provider, wake),
              ),
            if (provider.stored?.config['bt_wake_enabled']
                case final bool on) ...[
              SwitchListTile(
                title: const Text('Bluetooth wake'),
                subtitle: const Text(
                  'Lets this app, your server and Home Assistant wake the '
                  'frame while it sleeps',
                ),
                value: on,
                onChanged: (v) =>
                    saveSettings(context, provider, {'bt_wake_enabled': v}),
              ),
              const SettingRow(
                'Bluetooth module',
                'Its kind, pin and address, if you added one',
                onTap: null,
              ),
            ],
            if (here)
              ListTile(
                title: const Text('Put the frame to sleep'),
                subtitle: const Text('Now, until its next picture'),
                trailing: const Icon(Icons.bedtime_outlined),
                onTap: () => _sleep(context, provider),
              ),
          ],
        ),
      ];
    },
  );
}

class _BatteryTile extends StatelessWidget {
  const _BatteryTile(this.battery);

  final BatteryInfo battery;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(
      batteryIcon(battery.level, charging: battery.charging),
      color: battery.level <= 20 ? Theme.of(context).colorScheme.error : null,
    ),
    title: Text('Battery ${battery.level}%'),
    subtitle: Text(
      '${(battery.voltage / 1000).toStringAsFixed(2)}V'
      '${battery.charging ? ' \u2022 Charging' : ''}'
      '${battery.usbConnected ? ' \u2022 USB' : ''}',
    ),
  );
}

Future<void> _editBluetoothWake(
  BuildContext context,
  DeviceProvider provider,
  BluetoothWakeConfig wake,
) async {
  final result = await showDialog<BluetoothWakeConfig>(
    context: context,
    builder: (_) => BluetoothWakeSettings(config: wake),
  );
  if (result == null || !context.mounted) return;
  final error = await provider.updateConfig(result.toPatch());
  if (!context.mounted ||
      error is! KeptOnServerException &&
          mapEquals(
            provider.config?.bluetoothWake?.toPatch(),
            result.toPatch(),
          )) {
    return;
  }
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        error is ApiException ||
                error is ServerException ||
                error is KeptOnServerException
            ? describeNotSaved(error!)
            : 'Could not confirm Bluetooth Wake settings.',
      ),
    ),
  );
}

void _sleep(BuildContext context, DeviceProvider provider) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Sleep'),
      content: const Text(
        'Put the frame to sleep? It can\'t be reached until it wakes up.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Sleep'),
        ),
      ],
    ),
  );

  if (confirmed != true) return;

  try {
    await provider.apiClient!.sleep();
    provider.disconnect();
    if (context.mounted) {
      leaveFrame(context);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('The frame goes to sleep')));
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Failed: $e')));
    }
  }
}
