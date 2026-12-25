import 'package:flutter/material.dart';

import '../models/config.dart';
import '../models/device.dart';
import '../providers/device_provider.dart';
import '../services/cron.dart';
import '../services/data_size.dart';
import '../widgets/settings_group.dart';
import 'settings/about_page.dart';
import 'settings/ai_page.dart';
import 'settings/firmware_page.dart';
import 'settings/network_page.dart';
import 'settings/picture_page.dart';
import 'settings/power_page.dart';
import 'settings/rotation_page.dart';
import 'settings/settings_page.dart';
import 'settings/storage_page.dart';

/// The open frame's settings: what there is and how it is set, a page each.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, this.bottomBar});

  final Widget? bottomBar;

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'Settings',
    bottomBar: bottomBar,
    children: (context, provider, config) {
      final info = provider.systemInfo;
      final stored = provider.stored;
      return [
        SettingsGroup(
          children: [
            for (final (icon, title, summary, page) in [
              (
                Icons.autorenew,
                'Rotation',
                _rotation(config),
                const RotationPage(),
              ),
              (
                Icons.image_outlined,
                'Picture',
                _picture(config),
                const PicturePage(),
              ),
              if (stored == null || stored.config.containsKey('ha_url'))
                (
                  Icons.wifi,
                  'Network',
                  _network(provider, config),
                  const NetworkPage(),
                ),
              (
                Icons.battery_std,
                'Power',
                _power(provider.batteryInfo, config),
                const PowerPage(),
              ),
              (Icons.auto_awesome, 'AI pictures', _ai(config), const AiPage()),
              if (stored == null || config.autoUpdate != null)
                (
                  Icons.system_update_alt,
                  'Firmware',
                  _firmware(info, config),
                  const FirmwarePage(),
                ),
              if (stored == null && info != null)
                (
                  Icons.sd_card_outlined,
                  'Storage',
                  _storage(info),
                  const StoragePage(),
                ),
              if (stored == null)
                (
                  Icons.info_outline,
                  'About this frame',
                  [
                    config.deviceName,
                    if (info != null) info.board,
                  ].where((s) => s.isNotEmpty).join(' \u2022 '),
                  const AboutPage(),
                ),
            ])
              SettingRow(
                title,
                summary,
                icon: icon,
                maxLines: 1,
                onTap: () => openSettingsPage(context, page),
              ),
          ],
        ),
      ];
    },
  );
}

String _rotation(DeviceConfig config) {
  if (!config.autoRotate) return 'Off';
  final schedules = config.rotateSchedules;
  if (schedules == null) return summarizeSchedule(config.rotateCron);
  final cards = cardsFromSchedules(schedules);
  return cards.length == 1
      ? describeCard(cards.single)
      : '${cards.length} schedules';
}

String _picture(DeviceConfig config) =>
    '${config.displayOrientation == 'portrait' ? 'Portrait' : 'Landscape'}'
    '${config.displayRotationDeg == 180 ? ', upside down' : ''}';

String _network(DeviceProvider provider, DeviceConfig config) =>
    provider.stored != null
    ? 'Home Assistant'
    : config.isHotspot
    ? 'Its own hotspot'
    : config.wifiSsid.isEmpty
    ? 'No WiFi network'
    : config.wifiSsid;

String _power(BatteryInfo? battery, DeviceConfig config) => [
  if (battery != null && battery.batteryConnected)
    'Battery ${battery.level}%${battery.charging ? ', charging' : ''}',
  config.deepSleepEnabled ? 'Sleeps between pictures' : 'Always on',
].join(' \u2022 ');

String _ai(DeviceConfig config) => switch ([
  if (config.openaiApiKey.isNotEmpty) 'OpenAI',
  if (config.googleApiKey.isNotEmpty) 'Google Gemini',
]) {
  [] => 'No API key',
  final names => names.join(' and '),
};

String _storage(SystemInfo info) => info.keepsPictures && info.storageTotal > 0
    ? '${dataSize(info.storageTotal - info.storageUsed)} free'
    : storageName(info);

String _firmware(SystemInfo? info, DeviceConfig config) => [
  if (info != null && info.firmwareVersion.isNotEmpty) info.firmwareVersion,
  if (config.autoUpdate case final on? when !config.isHotspot)
    on ? 'Updates automatically' : 'Updates when you say so',
].join(' \u2022 ');
