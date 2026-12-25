import 'package:flutter/material.dart';

import '../../models/config.dart';
import '../../providers/device_provider.dart';
import '../../widgets/settings_group.dart';
import '../schedule_editing.dart';
import '../tailscale_screen.dart';
import 'ip_address_dialog.dart';
import 'password_dialogs.dart';
import 'settings_page.dart';
import 'wifi_dialogs.dart';

/// How the frame is reached, and what it reaches.
class NetworkPage extends StatelessWidget {
  const NetworkPage({super.key});

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'Network',
    children: (context, provider, config) {
      final here = provider.stored == null;
      return [
        if (here)
          SettingsGroup(
            title: 'WiFi',
            children: [
              if (config.isHotspot)
                SettingRow(
                  'WiFi: Hotspot',
                  'Tap to put the frame on your WiFi',
                  onTap: () => switchToHomeWifi(context, provider),
                )
              else ...[
                SettingRow(
                  'WiFi network',
                  config.wifiSsid.isEmpty ? 'Not set' : config.wifiSsid,
                  onTap: () => editWifi(context, provider),
                ),
                if (config.supportsWifiMode)
                  SettingRow(
                    'Hotspot',
                    'For a place without WiFi: the frame makes its own',
                    onTap: () => switchToHotspot(context, provider),
                  ),
              ],
              // Only firmware that has the settings reports them (#43)
              if (config.supportsStaticIp && !config.isHotspot) ...[
                SettingRow(
                  'IP address',
                  config.ipMode == 'static' ? config.staticIp : 'Automatic',
                  onTap: () => _editAddress(context, provider, config),
                ),
                SettingRow(
                  'DNS server',
                  config.dnsServer.isNotEmpty
                      ? config.dnsServer
                      : config.ipMode == 'static'
                      ? 'Same as the gateway'
                      : 'Automatic',
                  onTap: () => editText(
                    context,
                    provider,
                    'DNS server',
                    config.dnsServer,
                    'dns_server',
                  ),
                ),
              ],
              if (!config.isHotspot)
                SettingRow(
                  'Time server (NTP)',
                  config.ntpServer.isEmpty ? 'Not set' : config.ntpServer,
                  onTap: () => editText(
                    context,
                    provider,
                    'Time server (NTP)',
                    config.ntpServer,
                    'ntp_server',
                  ),
                ),
            ],
          ),
        SettingsGroup(
          title: 'Access',
          children: [
            // Only firmware that has the setting reports it
            if (config.httpAuthEnabled case final on? when here)
              SettingRow(
                'Password protection',
                '${on ? 'On' : 'Off'} \u2022 '
                    '${provider.hasPassword ? 'password saved in this app' : 'no password saved in this app'}',
                onTap: () => passwordProtection(context, provider, on),
              ),
            // From its own hotspot the frame reaches neither
            if (provider.systemInfo?.tailscaleSupported == true &&
                !config.isHotspot)
              SettingRow(
                'Tailscale',
                'Reach the frame from anywhere (experimental)',
                onTap: () => openSettingsPage(context, const TailscaleScreen()),
              ),
            if (!config.isHotspot)
              SettingRow(
                'Home Assistant URL',
                config.haUrl.isEmpty ? 'Not set' : config.haUrl,
                onTap: () => editText(
                  context,
                  provider,
                  'Home Assistant URL',
                  config.haUrl,
                  'ha_url',
                ),
              ),
          ],
        ),
      ];
    },
  );
}

Future<void> _editAddress(
  BuildContext context,
  DeviceProvider provider,
  DeviceConfig config,
) async {
  final updates = await showDialog<Map<String, dynamic>>(
    context: context,
    builder: (_) => IpAddressDialog(
      config: config,
      current: Uri.parse(provider.apiClient?.baseUrl ?? '').host,
    ),
  );
  if (updates == null || !context.mounted) return;
  await saveSettings(context, provider, updates);
}
