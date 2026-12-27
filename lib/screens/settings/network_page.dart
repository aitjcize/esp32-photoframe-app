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
    someNeedFrame: true,
    children: (context, provider, config) {
      final here = provider.stored == null;
      // Not among what the server keeps, once it was saved there
      final unset = here ? 'Not set' : notKnownAsleep;
      return [
        SettingsGroup(
          title: 'WiFi',
          children: [
            if (config.isHotspot)
              SettingRow(
                'WiFi: Hotspot',
                here
                    ? 'Tap to put the frame on your WiFi'
                    : 'The frame makes its own',
                onTap: here ? () => switchToHomeWifi(context, provider) : null,
              )
            else ...[
              SettingRow(
                'WiFi network',
                config.wifiSsid.isEmpty ? unset : config.wifiSsid,
                onTap: here ? () => editWifi(context, provider) : null,
              ),
              if (config.supportsWifiMode)
                SettingRow(
                  'Hotspot',
                  'For a place without WiFi: the frame makes its own',
                  onTap: here ? () => switchToHotspot(context, provider) : null,
                ),
            ],
            // Only firmware that has the settings reports them (#43)
            if ((config.supportsStaticIp || !here) && !config.isHotspot) ...[
              SettingRow(
                'IP address',
                !config.supportsStaticIp
                    ? notKnownAsleep
                    : config.ipMode == 'static'
                    ? config.staticIp
                    : 'Automatic',
                onTap: here
                    ? () => _editAddress(context, provider, config)
                    : null,
              ),
              SettingRow(
                'DNS server',
                config.dnsServer.isNotEmpty
                    ? config.dnsServer
                    : !config.supportsStaticIp
                    ? notKnownAsleep
                    : config.ipMode == 'static'
                    ? 'Same as the gateway'
                    : 'Automatic',
                onTap: here
                    ? () => editText(
                        context,
                        provider,
                        'DNS server',
                        config.dnsServer,
                        'dns_server',
                      )
                    : null,
              ),
            ],
            if (!config.isHotspot)
              SettingRow(
                'NTP server',
                config.ntpServer.isEmpty ? unset : config.ntpServer,
                onTap: here
                    ? () => editText(
                        context,
                        provider,
                        'NTP server',
                        config.ntpServer,
                        'ntp_server',
                      )
                    : null,
              ),
          ],
        ),
        SettingsGroup(
          title: 'Access',
          children: [
            // Only firmware that has the setting reports it
            if (!here)
              SettingRow(
                'Password protection',
                switch (config.httpAuthEnabled) {
                  true => 'On',
                  false => 'Off',
                  null => notKnownAsleep,
                },
                onTap: null,
              )
            else if (config.httpAuthEnabled case final on?)
              SettingRow(
                'Password protection',
                '${on ? 'On' : 'Off'} \u2022 '
                    '${provider.hasPassword ? 'password saved in this app' : 'no password saved in this app'}',
                onTap: () => passwordProtection(context, provider, on),
              ),
            // From its own hotspot the frame reaches neither
            if (!here && !config.isHotspot)
              const SettingRow(
                'Tailscale',
                'On frames that have it',
                onTap: null,
              )
            else if (provider.systemInfo?.tailscaleSupported == true &&
                !config.isHotspot)
              SettingRow(
                'Tailscale',
                'Reach the frame from anywhere (experimental)',
                onTap: () => openSettingsPage(context, const TailscaleScreen()),
              ),
            if (!config.isHotspot &&
                provider.stored?.config.containsKey('ha_url') != false)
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
            if (config.statusUrl case final url? when !config.isHotspot)
              SettingRow(
                'Status update URL',
                url.isEmpty ? 'Not set' : url,
                onTap: () => editText(
                  context,
                  provider,
                  'Status update URL',
                  url,
                  'status_url',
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
    builder: (_) =>
        IpAddressDialog(config: config, current: provider.frameHost),
  );
  if (updates == null || !context.mounted) return;
  await saveSettings(context, provider, updates);
}
