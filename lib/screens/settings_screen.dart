import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/bluetooth_wake.dart';
import '../models/config.dart';
import '../models/device.dart';
import '../models/wifi_network.dart';
import '../providers/device_provider.dart';
import '../providers/server_provider.dart';
import '../services/api_client.dart';
import '../services/cron.dart';
import '../services/hostname.dart';
import '../services/saved_devices.dart';
import '../services/server_client.dart';
import '../services/server_schedules.dart';
import '../services/stored_settings.dart';
import '../services/timezone_label.dart';
import '../widgets/settings_group.dart';
import 'bluetooth_wake_dialog.dart';
import 'frame_screen.dart';
import 'hotspot_join_dialog.dart';
import 'rotation_schedule_screen.dart';
import 'tailscale_screen.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, this.bottomBar});

  final Widget? bottomBar;

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DeviceProvider>();
    final config = provider.config;
    final sysInfo = provider.systemInfo;
    final battery = provider.batteryInfo;
    // From the server, while the frame doesn't answer: without what only the
    // frame can do or say
    final stored = provider.stored;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        bottom: provider.needsPassword
            ? _FrameBanner(
                icon: Icons.lock_outline,
                message:
                    'The frame wants a password. Changes here fail until it '
                    'is entered.',
                action: TextButton(
                  onPressed: () => _editFramePassword(context, provider),
                  child: const Text('Enter'),
                ),
              )
            : provider.lockedOut
            ? _FrameBanner(
                icon: Icons.hourglass_top,
                message:
                    '${describeLockout(provider.lockoutWait)} Changes here '
                    'fail until then.',
              )
            : null,
      ),
      body: config == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.only(top: 8),
              children: [
                if (stored != null) _StoredNote(stored),
                SettingsGroup(
                  title: 'General',
                  children: [
                    // Changes its address too
                    if (stored == null)
                      ListTile(
                        title: const Text('Frame name'),
                        subtitle: Text(config.deviceName),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _editText(
                          context,
                          provider,
                          'Frame name',
                          config.deviceName,
                          'device_name',
                        ),
                      ),
                    ListTile(
                      title: const Text('Orientation'),
                      subtitle: Text(
                        config.displayOrientation == 'portrait'
                            ? 'Portrait'
                            : 'Landscape',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _showPicker(
                        context,
                        provider,
                        'Orientation',
                        'display_orientation',
                        {'landscape': 'Landscape', 'portrait': 'Portrait'},
                      ),
                    ),
                    ListTile(
                      title: const Text('Display rotation'),
                      subtitle: Text('${config.displayRotationDeg}\u00B0'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _showPicker(
                        context,
                        provider,
                        'Display rotation',
                        'display_rotation_deg',
                        {
                          0: '0\u00B0',
                          90: '90\u00B0',
                          180: '180\u00B0',
                          270: '270\u00B0',
                        },
                      ),
                    ),
                    ListTile(
                      title: const Text('Timezone'),
                      subtitle: Text(
                        config.timezone.isEmpty
                            ? 'Not set'
                            : timezoneLabel(config.timezone) ?? config.timezone,
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _editText(
                        context,
                        provider,
                        'Timezone',
                        config.timezone,
                        'timezone',
                      ),
                    ),
                  ],
                ),
                if (stored == null || stored.config.containsKey('ha_url'))
                  SettingsGroup(
                    title: 'Network',
                    children: [
                      if (stored != null)
                        ...[]
                      else if (config.isHotspot)
                        ListTile(
                          title: const Text('WiFi: Hotspot'),
                          subtitle: const Text(
                            'Tap to put the frame on your WiFi',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _switchToHomeWifi(context, provider),
                        )
                      else ...[
                        ListTile(
                          title: const Text('WiFi network'),
                          subtitle: Text(
                            config.wifiSsid.isEmpty
                                ? 'Not set'
                                : config.wifiSsid,
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _editWifi(context, provider),
                        ),
                        if (config.supportsWifiMode)
                          ListTile(
                            title: const Text('Hotspot'),
                            subtitle: const Text(
                              'For a place without WiFi: the frame makes its own',
                            ),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _switchToHotspot(context, provider),
                          ),
                      ],
                      // Static IP and DNS (#43) render only when the firmware reports ip_mode.
                      if (stored == null && config.supportsStaticIp) ...[
                        ListTile(
                          title: const Text('IP configuration'),
                          subtitle: Text(
                            config.ipMode == 'static'
                                ? 'Static IP'
                                : 'Automatic (DHCP)',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _showPicker(
                            context,
                            provider,
                            'IP configuration',
                            'ip_mode',
                            {'dhcp': 'Automatic (DHCP)', 'static': 'Static IP'},
                          ),
                        ),
                        if (config.ipMode == 'static') ...[
                          ListTile(
                            title: const Text('IP address'),
                            subtitle: Text(
                              config.staticIp.isEmpty
                                  ? 'Not set'
                                  : config.staticIp,
                            ),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _editText(
                              context,
                              provider,
                              'IP address',
                              config.staticIp,
                              'static_ip',
                            ),
                          ),
                          ListTile(
                            title: const Text('Netmask'),
                            subtitle: Text(config.staticNetmask),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _editText(
                              context,
                              provider,
                              'Netmask',
                              config.staticNetmask,
                              'static_netmask',
                            ),
                          ),
                          ListTile(
                            title: const Text('Gateway'),
                            subtitle: Text(
                              config.staticGateway.isEmpty
                                  ? 'Not set'
                                  : config.staticGateway,
                            ),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _editText(
                              context,
                              provider,
                              'Gateway',
                              config.staticGateway,
                              'static_gateway',
                            ),
                          ),
                        ],
                        ListTile(
                          title: const Text('DNS server'),
                          subtitle: Text(
                            config.dnsServer.isEmpty
                                ? (config.ipMode == 'static'
                                      ? 'Gateway (default)'
                                      : 'Automatic (DHCP)')
                                : config.dnsServer,
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _editText(
                            context,
                            provider,
                            'DNS server',
                            config.dnsServer,
                            'dns_server',
                          ),
                        ),
                      ],
                      if (stored == null)
                        ListTile(
                          title: const Text('Time server (NTP)'),
                          subtitle: Text(
                            config.ntpServer.isEmpty
                                ? 'Not set'
                                : config.ntpServer,
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _editText(
                            context,
                            provider,
                            'Time server (NTP)',
                            config.ntpServer,
                            'ntp_server',
                          ),
                        ),
                      // Only firmware that has the setting reports it.
                      if (stored == null && config.httpAuthEnabled != null)
                        ListTile(
                          title: const Text('Password protection'),
                          subtitle: Text(
                            '${config.httpAuthEnabled! ? 'On' : 'Off'} \u2022 '
                            '${provider.hasPassword ? 'password saved in this app' : 'no password saved in this app'}',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _passwordProtection(
                            context,
                            provider,
                            config.httpAuthEnabled!,
                          ),
                        ),
                      if (sysInfo?.tailscaleSupported == true)
                        ListTile(
                          title: const Text('Tailscale'),
                          subtitle: const Text(
                            'Reach the frame from anywhere (experimental)',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => const TailscaleScreen(),
                            ),
                          ),
                        ),
                      ListTile(
                        title: const Text('Home Assistant URL'),
                        subtitle: Text(
                          config.haUrl.isEmpty ? 'Not set' : config.haUrl,
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _editText(
                          context,
                          provider,
                          'Home Assistant URL',
                          config.haUrl,
                          'ha_url',
                        ),
                      ),
                    ],
                  ),
                SettingsGroup(
                  title: 'Auto rotate',
                  children: [
                    SwitchListTile(
                      title: const Text('Auto rotate'),
                      subtitle: const Text(
                        'Automatically cycle through images',
                      ),
                      value: config.autoRotate,
                      onChanged: (v) =>
                          _save(context, provider, {'auto_rotate': v}),
                    ),
                    if (config.rotateSchedules != null)
                      // Every source setting is a schedule's (#180)
                      ListTile(
                        title: const Text('Rotation schedule'),
                        subtitle: Text(
                          cardsFromSchedules(
                            config.rotateSchedules!,
                          ).map(describeSchedule).join('\n'),
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _editSchedules(context, provider, config),
                      )
                    else ...[
                      ListTile(
                        title: const Text('Rotation schedule'),
                        subtitle: Text(summarizeSchedule(config.rotateCron)),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _editSchedule(context, provider, config),
                      ),
                      ListTile(
                        title: const Text('Source'),
                        subtitle: Text(
                          config.rotationMode == 'url' ? 'URL' : 'Storage',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _showPicker(
                          context,
                          provider,
                          'Rotation source',
                          'rotation_mode',
                          {'storage': 'Storage', 'url': 'URL'},
                        ),
                      ),
                      if (config.rotationMode == 'storage')
                        ListTile(
                          title: const Text('Storage rotation order'),
                          subtitle: Text(
                            config.sdRotationMode == 'random'
                                ? 'Random'
                                : 'Sequential',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _showPicker(
                            context,
                            provider,
                            'Storage rotation order',
                            'sd_rotation_mode',
                            {'sequential': 'Sequential', 'random': 'Random'},
                          ),
                        ),
                      if (config.rotationMode == 'url') ...[
                        ListTile(
                          title: const Text('Image URL'),
                          subtitle: Text(
                            config.imageUrl.isEmpty
                                ? 'Not set'
                                : config.imageUrl,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _editText(
                            context,
                            provider,
                            'Image URL',
                            config.imageUrl,
                            'image_url',
                          ),
                        ),
                        SwitchListTile(
                          title: const Text('Save downloaded images'),
                          value: config.saveDownloadedImages,
                          onChanged: (v) => _save(context, provider, {
                            'save_downloaded_images': v,
                          }),
                        ),
                        ListTile(
                          title: const Text('Access token'),
                          subtitle: Text(
                            config.accessToken.isEmpty
                                ? 'Not set'
                                : '\u2022' * 8,
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _editText(
                            context,
                            provider,
                            'Access token',
                            config.accessToken,
                            'access_token',
                          ),
                        ),
                        ListTile(
                          title: const Text('Custom header'),
                          subtitle: Text(
                            config.httpHeaderKey.isEmpty
                                ? 'Not set'
                                : '${config.httpHeaderKey}: ${config.httpHeaderValue}',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _editHeader(context, provider),
                        ),
                      ],
                    ],
                  ],
                ),

                // Quiet hours of firmware before cron schedules, which bound
                // the active hours themselves
                if (!config.supportsCron && config.rotateSchedules == null)
                  SettingsGroup(
                    title: 'Sleep schedule',
                    children: [
                      SwitchListTile(
                        title: const Text('Sleep schedule'),
                        subtitle: config.sleepScheduleEnabled
                            ? Text(
                                '${_formatMinutes(config.sleepScheduleStart)} \u2013 ${_formatMinutes(config.sleepScheduleEnd)}',
                              )
                            : const Text('Disabled'),
                        value: config.sleepScheduleEnabled,
                        onChanged: (v) => _save(context, provider, {
                          'sleep_schedule_enabled': v,
                        }),
                      ),
                      if (config.sleepScheduleEnabled) ...[
                        ListTile(
                          title: const Text('Sleep from'),
                          subtitle: Text(
                            _formatMinutes(config.sleepScheduleStart),
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _pickTime(
                            context,
                            provider,
                            'sleep_schedule_start',
                            config.sleepScheduleStart,
                          ),
                        ),
                        ListTile(
                          title: const Text('Sleep until'),
                          subtitle: Text(
                            _formatMinutes(config.sleepScheduleEnd),
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _pickTime(
                            context,
                            provider,
                            'sleep_schedule_end',
                            config.sleepScheduleEnd,
                          ),
                        ),
                      ],
                    ],
                  ),

                SettingsGroup(
                  title: 'Power',
                  children: [
                    SwitchListTile(
                      title: const Text('Deep sleep'),
                      subtitle: const Text(
                        'Sleep between rotations to save battery',
                      ),
                      value: config.deepSleepEnabled,
                      onChanged: (v) =>
                          _save(context, provider, {'deep_sleep_enabled': v}),
                    ),

                    if (config.bluetoothWake case final wake?
                        when stored == null)
                      ListTile(
                        title: const Text('Bluetooth wake'),
                        subtitle: Text(
                          !wake.enabled
                              ? 'Off'
                              : wake.builtin
                              ? 'Built-in radio'
                              : '${wake.effectiveMode.module} · GPIO ${wake.gpio}',
                        ),
                        trailing: const Icon(Icons.bluetooth),
                        onTap: () async {
                          final result = await showDialog<BluetoothWakeConfig>(
                            context: context,
                            builder: (_) => BluetoothWakeSettings(config: wake),
                          );
                          if (result == null || !context.mounted) return;
                          await provider.updateConfig(result.toPatch());
                          if (context.mounted &&
                              !mapEquals(
                                provider.config?.bluetoothWake?.toPatch(),
                                result.toPatch(),
                              )) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Could not confirm Bluetooth Wake settings.',
                                ),
                              ),
                            );
                          }
                        },
                      ),
                  ],
                ),
                SettingsGroup(
                  title: 'AI image generation',
                  children: [
                    ListTile(
                      title: const Text('OpenAI API key'),
                      subtitle: Text(
                        config.openaiApiKey.isEmpty ? 'Not set' : '\u2022' * 8,
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _editText(
                        context,
                        provider,
                        'OpenAI API key',
                        config.openaiApiKey,
                        'openai_api_key',
                      ),
                    ),
                    ListTile(
                      title: const Text('Google Gemini API key'),
                      subtitle: Text(
                        config.googleApiKey.isEmpty ? 'Not set' : '\u2022' * 8,
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _editText(
                        context,
                        provider,
                        'Google Gemini API key',
                        config.googleApiKey,
                        'google_api_key',
                      ),
                    ),
                  ],
                ),
                if (stored == null || config.autoUpdate != null)
                  SettingsGroup(
                    title: 'Firmware',
                    children: [
                      if (provider.verifiedApiClient case final api?)
                        _OtaSection(key: ObjectKey(api), api: api),
                      // Only firmware that has the setting reports it.
                      if (config.autoUpdate != null)
                        SwitchListTile(
                          title: const Text('Update firmware automatically'),
                          subtitle: const Text(
                            'Checks daily and installs eligible firmware updates automatically.',
                          ),
                          value: config.autoUpdate!,
                          onChanged: (v) =>
                              _save(context, provider, {'auto_update': v}),
                        ),
                    ],
                  ),
                if (stored == null)
                  SettingsGroup(
                    title: 'This frame',
                    children: [
                      if (battery != null && battery.batteryConnected)
                        ListTile(
                          leading: Icon(
                            battery.charging
                                ? Icons.battery_charging_full
                                : battery.level > 75
                                ? Icons.battery_full
                                : battery.level > 50
                                ? Icons.battery_5_bar
                                : battery.level > 25
                                ? Icons.battery_3_bar
                                : Icons.battery_1_bar,
                            color: battery.level <= 20
                                ? Theme.of(context).colorScheme.error
                                : null,
                          ),
                          title: Text('Battery ${battery.level}%'),
                          subtitle: Text(
                            '${(battery.voltage / 1000).toStringAsFixed(2)}V'
                            '${battery.charging ? ' \u2022 Charging' : ''}'
                            '${battery.usbConnected ? ' \u2022 USB' : ''}',
                          ),
                        ),
                      if (sysInfo != null)
                        ListTile(
                          leading: const Icon(Icons.info_outline),
                          title: Text(sysInfo.board),
                          subtitle: Text(
                            'Firmware: ${sysInfo.firmwareVersion}\n'
                            'Display: ${sysInfo.displayWidth}\u00D7${sysInfo.displayHeight}\n'
                            'ID: ${sysInfo.deviceId}',
                          ),
                        ),
                      ListTile(
                        title: const Text('Export settings'),
                        leading: const Icon(Icons.download),
                        onTap: () => _exportConfig(context, provider),
                      ),
                      ListTile(
                        title: const Text('Import settings'),
                        leading: const Icon(Icons.upload),
                        onTap: () => _importConfig(context, provider),
                      ),
                      ListTile(
                        title: const Text('Put the frame to sleep'),
                        leading: const Icon(Icons.bedtime),
                        onTap: () => _sleepDevice(context, provider),
                      ),
                      ListTile(
                        title: Text(
                          'Factory reset',
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                        leading: Icon(
                          Icons.restore,
                          color: Theme.of(context).colorScheme.error,
                        ),
                        onTap: () => _factoryReset(context, provider),
                      ),
                    ],
                  ),
              ],
            ),
      bottomNavigationBar: bottomBar,
    );
  }

  Future<void> _editSchedule(
    BuildContext context,
    DeviceProvider provider,
    DeviceConfig config,
  ) async {
    // Quiet hours only apply on pre-cron firmware; cron schedules bound their
    // own active hours, so the preview isn't masked for them.
    final sleep = !config.supportsCron && config.sleepScheduleEnabled
        ? QuietHours(true, config.sleepScheduleStart, config.sleepScheduleEnd)
        : null;
    final result = await Navigator.of(context).push<Object>(
      MaterialPageRoute(
        builder: (_) => RotationScheduleScreen(
          initial: config.rotateCron,
          sleep: sleep,
          supportsCron: config.supportsCron,
        ),
      ),
    );
    if (result is! List<String>) return;

    final legacyInterval = cronToInterval(result);
    // Old firmware predates rotate_cron: it only understands rotate_interval
    // and silently ignores a cron schedule. If the new schedule can't be
    // expressed as a simple every-day interval, saving it would do nothing on
    // the device — refuse instead of silently dropping the edit.
    if (!config.supportsCron && legacyInterval == null) {
      if (context.mounted) {
        showDialog(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Schedule not supported'),
            content: const Text(
              "This frame's firmware only supports a simple repeating "
              'interval. Update the firmware to use day-of-week or '
              'specific-time schedules.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      }
      return;
    }

    // A frame ignores the one its firmware doesn't know, but a server would
    // store both, and then take the frame for a newer one.
    final stored = provider.stored != null;
    final updates = <String, dynamic>{
      if (config.supportsCron || !stored) 'rotate_cron': result,
      if (legacyInterval != null && !(config.supportsCron && stored))
        'rotate_interval': legacyInterval,
    };
    if (!context.mounted) return;
    _save(context, provider, updates);
  }

  Future<void> _editSchedules(
    BuildContext context,
    DeviceProvider provider,
    DeviceConfig config,
  ) async {
    final server = context.read<ServerProvider?>();
    final device = provider.device;
    final address = server?.address;
    final schedules = config.rotateSchedules ?? const [];
    final stored = provider.stored;
    final result = await Navigator.of(context).push<Object>(
      MaterialPageRoute(
        builder: (_) => RotationScheduleScreen(
          schedules: config.rotateSchedules,
          // From its own hotspot the frame reaches no server
          loadServer: address == null || device == null || device.isHotspot
              ? null
              : () => server!.use(
                  (client) => ServerSchedules.load(
                    client,
                    number: stored?.frameAt(address)?.id,
                    frameId:
                        stored?.frame.frameId ??
                        provider.systemInfo?.deviceId ??
                        '',
                    host: stored?.frame.host ?? device.host,
                    schedules: schedules,
                  ),
                ),
        ),
      ),
    );
    if (!context.mounted) return;
    if (result is List<Map<String, dynamic>>) {
      _save(context, provider, {'rotate_schedules': result});
    } else if (result is ServerScheduleEdit) {
      await _saveServerSchedules(context, provider, server!, address!, result);
    }
  }

  /// Saves schedules that show the server's photos: a token for them, then the
  /// frame, then the server.
  Future<void> _saveServerSchedules(
    BuildContext context,
    DeviceProvider provider,
    ServerProvider server,
    Uri address,
    ServerScheduleEdit edit,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final device = provider.device;
    // The offer outlives this screen, but is never for another frame
    void offer(String text, Future<void> Function() again) {
      if (!messenger.mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(text),
          action: provider.device == device
              ? SnackBarAction(label: 'Try again', onPressed: again)
              : null,
        ),
      );
    }

    Future<void> store({required bool onServer}) async {
      try {
        await server.use(
          at: address,
          (client) => edit.server.store(client, edit.cards, hasThem: onServer),
        );
      } on ServerException catch (e) {
        offer(
          '${onServer ? 'The schedules are saved' : 'The frame has the schedules'}, '
          'but your server does not know which photos they show: '
          '${e.message}',
          () => store(onServer: onServer),
        );
      }
    }

    Future<void> send() async {
      if (provider.device != device) return;
      try {
        await server.use(
          at: address,
          (client) => edit.server.prepare(client, edit.cards),
        );
      } on ServerException catch (e) {
        return offer('Not saved: ${e.message}', send);
      }
      if (provider.device != device) return;
      // By now the frame may have been opened itself
      final onServer = provider.stored != null;
      final error = await provider.updateConfig({
        'rotate_schedules': schedulesFromCards(edit.cards),
      });
      if (onServer) {
        // Which may take the server a while: also once the page is closed
        return error == null
            ? store(onServer: true)
            : offer(_notStored(error), send);
      }
      if (provider.device != device) return;
      if (error is FrameAsleepException) {
        return offer('Not saved: $error', send);
      }
      // It may have them all the same. Sending them again does no harm
      if (error != null) {
        return offer('The frame did not confirm the schedules: $error', send);
      }
      await store(onServer: false);
    }

    await send();
  }

  String _formatMinutes(int minutesFromMidnight) {
    final h = minutesFromMidnight ~/ 60;
    final m = minutesFromMidnight % 60;
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
  }

  /// Without an answer the server may have it all the same
  static String _notStored(Object error) =>
      error is ServerException && error.status == null
      ? 'Your server did not confirm the change: ${error.message}'
      : 'Not saved: $error';

  /// Offers again what a frame that stayed asleep didn't get
  Future<void> _save(
    BuildContext context,
    DeviceProvider provider,
    Map<String, dynamic> updates,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final device = provider.device;
    Future<void> send() async {
      // The offer outlives this screen: never for another frame
      if (provider.device != device) return;
      final stored = provider.stored != null;
      final error = await provider.updateConfig(updates);
      if (error == null || !messenger.mounted) return;
      if (!stored && error is! FrameAsleepException) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(stored ? _notStored(error) : 'Not saved: $error'),
          action: provider.device == device
              ? SnackBarAction(label: 'Try again', onPressed: send)
              : null,
        ),
      );
    }

    await send();
  }

  // Generic text editor dialog
  void _editText(
    BuildContext context,
    DeviceProvider provider,
    String title,
    String current,
    String key,
  ) {
    final controller = TextEditingController(text: current);
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(border: OutlineInputBorder()),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              _save(context, provider, {key: controller.text.trim()});
              Navigator.pop(context);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  /// Password protection on the frame's own HTTP API (esp32-photoframe #130):
  /// turn it on, change or remove the password on the frame, or just tell the
  /// app a password that was set elsewhere.
  void _passwordProtection(
    BuildContext context,
    DeviceProvider provider,
    bool enabled,
  ) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Password protection'),
        children: [
          ListTile(
            leading: const Icon(Icons.lock_outline),
            title: Text(enabled ? 'Change password' : 'Turn on'),
            subtitle: const Text(
              'Set a new password on the frame. Requests without it are '
              'refused.',
            ),
            onTap: () => Navigator.pop(context, 'set'),
          ),
          if (enabled)
            ListTile(
              leading: const Icon(Icons.lock_open),
              title: const Text('Turn off'),
              subtitle: const Text('Remove the password from the frame.'),
              onTap: () => Navigator.pop(context, 'off'),
            ),
          ListTile(
            leading: const Icon(Icons.key),
            title: const Text("I already know the frame's password"),
            subtitle: const Text(
              'Save it in this app only. The frame is not changed.',
            ),
            onTap: () => Navigator.pop(context, 'known'),
          ),
        ],
      ),
    );
    if (choice == null || !context.mounted) return;
    if (choice == 'known') {
      _editFramePassword(context, provider);
      return;
    }

    final turnOff = choice == 'off';
    final result = await showDialog<({String? warning})>(
      context: context,
      barrierDismissible: false,
      builder: (context) =>
          _FramePasswordDialog(provider: provider, turnOff: turnOff),
    );
    if (result == null || !context.mounted) return;

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          result.warning != null
              ? 'Check password protection'
              : turnOff
              ? 'Password protection is off'
              : 'Password protection is on',
        ),
        content: Text(
          [
            if (result.warning != null) result.warning!,
            turnOff
                ? 'The photoframe server and the Home Assistant integration '
                      'no longer need a password for this frame. You can '
                      'clear it in their settings.'
                : 'The photoframe server and the Home Assistant integration '
                      "keep their own copy of this frame's password. Enter "
                      'the new password in their settings too, or they will '
                      'stop syncing with this frame.',
          ].join('\n\n'),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  /// The password this app sends to the frame's own HTTP API
  /// (esp32-photoframe #130), for a frame whose password was set elsewhere.
  /// It is kept with the saved device, not pushed to the frame. The field is
  /// write-only: the frame never reports the password back, so there is
  /// nothing to prefill.
  void _editFramePassword(BuildContext context, DeviceProvider provider) {
    // No controller: nothing to prefill, and the field's own state lasts
    // exactly as long as the dialog. A controller made here would have to be
    // disposed after showDialog returns, while the dialog is still animating
    // out and may rebuild the field with it.
    var password = '';
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("Frame's password"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Enter the password the frame already has, for example one set '
              'on its own web interface. Stored on this phone and sent with '
              'every request to this frame. The frame is not changed.',
            ),
            const SizedBox(height: 16),
            TextField(
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Password',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => password = v,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          if (provider.hasPassword)
            TextButton(
              onPressed: () {
                provider.setPassword('');
                Navigator.pop(context);
              },
              child: const Text('Clear'),
            ),
          FilledButton(
            onPressed: () {
              provider.setPassword(password);
              Navigator.pop(context);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  void _editWifi(BuildContext context, DeviceProvider provider) {
    final ssidCtrl = TextEditingController(
      text: provider.config?.wifiSsid ?? '',
    );
    final passCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('WiFi network'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ssidCtrl,
              decoration: const InputDecoration(
                labelText: 'SSID',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: passCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Password (leave empty to keep current)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final updates = <String, dynamic>{
                'wifi_ssid': ssidCtrl.text.trim(),
              };
              if (passCtrl.text.isNotEmpty) {
                updates['wifi_password'] = passCtrl.text;
              }
              _save(context, provider, updates);
              Navigator.pop(context);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  // Generic picker dialog
  void _showPicker<T>(
    BuildContext context,
    DeviceProvider provider,
    String title,
    String key,
    Map<T, String> options,
  ) {
    showDialog(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(title),
        children: options.entries.map((e) {
          return SimpleDialogOption(
            onPressed: () {
              _save(context, provider, {key: e.key});
              Navigator.pop(context);
            },
            child: Text(e.value),
          );
        }).toList(),
      ),
    );
  }

  void _pickTime(
    BuildContext context,
    DeviceProvider provider,
    String key,
    int currentMinutes,
  ) async {
    final initial = TimeOfDay(
      hour: currentMinutes ~/ 60,
      minute: currentMinutes % 60,
    );
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked != null && context.mounted) {
      _save(context, provider, {key: picked.hour * 60 + picked.minute});
    }
  }

  void _editHeader(BuildContext context, DeviceProvider provider) {
    final keyCtrl = TextEditingController(
      text: provider.config?.httpHeaderKey ?? '',
    );
    final valCtrl = TextEditingController(
      text: provider.config?.httpHeaderValue ?? '',
    );
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Custom header'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: keyCtrl,
              decoration: const InputDecoration(
                labelText: 'Header name',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: valCtrl,
              decoration: const InputDecoration(
                labelText: 'Header value',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              _save(context, provider, {
                'http_header_key': keyCtrl.text.trim(),
                'http_header_value': valCtrl.text.trim(),
              });
              Navigator.pop(context);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  void _sleepDevice(BuildContext context, DeviceProvider provider) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sleep'),
        content: const Text(
          'Put the device to sleep? It will be unreachable until it wakes up.',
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
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Device is going to sleep')),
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

  static const _secretConfigKeys = {
    'access_token',
    'http_header_value',
    'openai_api_key',
    'google_api_key',
    'wifi_password',
  };

  void _exportConfig(BuildContext context, DeviceProvider provider) async {
    try {
      // Without the secrets the frame reports: the clipboard is readable by
      // other apps and synced to other devices. Import leaves keys that are
      // missing as they are, so the target frame keeps its own.
      final config =
          Map<String, dynamic>.of(await provider.apiClient!.getRawConfig())
            ..removeWhere(
              (key, _) =>
                  _secretConfigKeys.contains(key) ||
                  key.toLowerCase().startsWith('bt_wake_'),
            );
      // A schedule's too; import keeps what a schedule leaves out
      if (config['rotate_schedules'] is List) {
        config['rotate_schedules'] = [
          for (final s in config['rotate_schedules'] as List)
            s is Map
                ? (Map<String, dynamic>.of(s.cast<String, dynamic>())
                    ..removeWhere((key, _) => _secretConfigKeys.contains(key)))
                : s,
        ];
      }
      final jsonStr = const JsonEncoder.withIndent('  ').convert(config);
      await Clipboard.setData(ClipboardData(text: jsonStr));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Config copied to clipboard')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Export failed: $e')));
      }
    }
  }

  void _importConfig(BuildContext context, DeviceProvider provider) async {
    final controller = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Import settings'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Paste a previously exported config JSON:'),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              maxLines: 5,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: '{"device_name": "...", ...}',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Import'),
          ),
        ],
      ),
    );

    if (confirmed != true || controller.text.trim().isEmpty) return;

    try {
      final config = jsonDecode(controller.text.trim()) as Map<String, dynamic>;
      // A different frame has its own wiring and module.
      config.removeWhere((key, _) => key.toLowerCase().startsWith('bt_wake_'));
      await provider.apiClient!.setRawConfig(config);
      await provider.refreshConfig();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Config imported successfully')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Import failed: $e')));
      }
    }
  }

  // The frame restarts into its other WiFi mode (esp32-photoframe #90) at
  // [host]: its saved entry moves there, and the app goes back to the list
  // A hotspot frame is saved with its hotspot, which the app joins to reach it
  Future<void> _afterWifiModeSwitch(
    BuildContext context,
    String host,
    String message, {
    String hotspotSsid = '',
    String hotspotPassword = '',
  }) async {
    final provider = context.read<DeviceProvider>();
    final old = provider.device;
    if (old != null) {
      await SavedDevices.moveDevice(
        old,
        Device(
          name: old.name,
          host: host,
          port: old.port,
          password: old.password,
          hotspotSsid: hotspotSsid,
          hotspotPassword: hotspotPassword,
        ),
        provider.systemInfo?.deviceId ?? '',
      );
    }
    if (!context.mounted) return;
    provider.disconnect();
    leaveFrame(context);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  void _switchToHotspot(BuildContext context, DeviceProvider provider) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Switch to hotspot mode?'),
        content: const Text(
          'The frame leaves your WiFi and restarts as its own hotspot. Wake '
          'it with its button and join the hotspot from the QR code on its '
          'screen to manage it. Image URL rotation, Home Assistant and '
          'automatic updates stop until it is back on a WiFi network.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Switch'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final result = await provider.switchWifiMode('hotspot');
      final ssid = result?.hotspotSsid, password = result?.hotspotPassword;
      if (ssid != null && password != null && context.mounted) {
        await showDialog<void>(
          context: context,
          builder: (_) => HotspotJoinDialog(ssid: ssid, password: password),
        );
      }
      if (context.mounted) {
        await _afterWifiModeSwitch(
          context,
          kHotspotHost,
          'The frame is restarting in hotspot mode',
          hotspotSsid: ssid ?? '',
          hotspotPassword: password ?? '',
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

  void _switchToHomeWifi(BuildContext context, DeviceProvider provider) async {
    final ssid = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _HomeWifiDialog(
        savedSsid: provider.config?.wifiSsid ?? '',
        scan: () => provider.apiClient!.scanWifi(),
        join: (ssid, password) =>
            provider.switchWifiMode('sta', ssid: ssid, password: password),
      ),
    );
    if (ssid != null && context.mounted) {
      final name = provider.config?.deviceName ?? provider.device?.name ?? '';
      await _afterWifiModeSwitch(
        context,
        '${mdnsHostname(name)}.local',
        'Joined "$ssid": the frame is restarting onto it and will show a QR '
            'code for its address. Put this phone back on your WiFi to find it.',
      );
    }
  }

  void _factoryReset(BuildContext context, DeviceProvider provider) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Factory reset'),
        content: const Text(
          'This will erase all settings and WiFi credentials. '
          'The device will restart in setup mode.\n\n'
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
          const SnackBar(content: Text('Device has been factory reset')),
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
}

/// Says why a frame's settings come from the server, and where changes are.
class _StoredNote extends StatelessWidget {
  const _StoredNote(this.stored);

  final StoredSettings stored;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final later = stored.delivers
        ? 'when it next fetches a picture.'
        : 'only if your server can reach it when you save, as it fetches no '
              'pictures from there.';
    final (icon, text) = switch (stored.state) {
      StoredState.untouched => (
        Icons.bedtime_outlined,
        'This frame is asleep or offline. You can change the settings on your '
            'server, and the frame gets them $later',
      ),
      StoredState.saving => (Icons.sync, 'Saving…'),
      StoredState.onServer => (
        Icons.cloud_done_outlined,
        'Saved on your server. The frame gets it $later',
      ),
      StoredState.onFrame => (Icons.check, 'Saved on the frame.'),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      child: Row(
        spacing: 12,
        children: [
          Icon(icon, color: theme.colorScheme.onSurfaceVariant),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Puts a hotspot frame on a network: picked from the frame's scan or typed,
/// joined by the frame before it switches. Pops the network on success.
class _HomeWifiDialog extends StatefulWidget {
  const _HomeWifiDialog({
    required this.savedSsid,
    required this.scan,
    required this.join,
  });

  final String savedSsid;
  final Future<List<WifiNetwork>> Function() scan;
  final Future<WifiModeResult?> Function(String ssid, String password) join;

  @override
  State<_HomeWifiDialog> createState() => _HomeWifiDialogState();
}

class _HomeWifiDialogState extends State<_HomeWifiDialog> {
  late final _ssid = TextEditingController(text: widget.savedSsid);
  final _password = TextEditingController();
  List<WifiNetwork> _networks = [];
  bool _joining = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.scan().then((n) {
      if (mounted) setState(() => _networks = n);
    }, onError: (_) {});
    _ssid.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _ssid.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _join() async {
    // As picked: a network's name may start or end with spaces
    final ssid = _ssid.text;
    setState(() {
      _joining = true;
      _error = null;
    });
    try {
      await widget.join(ssid, _password.text);
      if (mounted) Navigator.pop(context, ssid);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _joining = false;
        _error = e is ApiException
            ? _refusal(e)
            : e is TimeoutException
            ? "The frame didn't answer. If it switched, it shows a QR code "
                  'for its address once it is on the network.'
            : 'Failed: $e';
      });
    }
  }

  static String _refusal(ApiException e) {
    try {
      return (jsonDecode(e.body) as Map)['error'] as String;
    } catch (_) {
      return 'The frame refused (HTTP ${e.statusCode})';
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = _ssid.text == widget.savedSsid && widget.savedSsid.isNotEmpty;
    // Not closed while the frame tries the network: the switch goes on
    return PopScope(
      canPop: !_joining,
      child: AlertDialog(
        title: const Text('Switch to home WiFi'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // The frame's scan in a menu that scrolls, or a name typed for
              // a hidden network
              DropdownMenu<String>(
                controller: _ssid,
                enabled: !_joining,
                requestFocusOnTap: true,
                enableFilter: false,
                expandedInsets: EdgeInsets.zero,
                menuHeight: 280,
                label: const Text('WiFi network'),
                dropdownMenuEntries: [
                  for (final n in _networks)
                    DropdownMenuEntry(
                      value: n.ssid,
                      label: n.ssid,
                      leadingIcon: Icon(
                        n.rssi >= -60
                            ? Icons.wifi
                            : n.rssi >= -70
                            ? Icons.wifi_2_bar
                            : Icons.wifi_1_bar,
                      ),
                      trailingIcon: Text('${n.rssi} dBm'),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _password,
                enabled: !_joining,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: 'Password',
                  helperText: saved
                      ? 'Leave empty to use the saved password'
                      : 'Leave empty for an open network',
                  helperMaxLines: 2,
                  border: const OutlineInputBorder(),
                ),
              ),
              if (_joining) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
                const SizedBox(height: 4),
                const Text('The frame is trying the network…'),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _joining ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: _joining || _ssid.text.trim().isEmpty ? null : _join,
            child: const Text('Switch'),
          ),
        ],
      ),
    );
  }
}

class _OtaSection extends StatefulWidget {
  final ApiClient api;
  const _OtaSection({super.key, required this.api});

  @override
  State<_OtaSection> createState() => _OtaSectionState();
}

class _OtaSectionState extends State<_OtaSection> {
  static const _channels = {'stable': 'Stable', 'dev': 'Dev'};
  String? _channel;
  String _state = 'idle';
  String _currentVersion = '';
  String _latestVersion = '';
  int _progress = 0;
  String _errorMessage = '';
  String? _notice;
  Timer? _poll;
  bool _pending = false;

  static const _active = {'checking', 'downloading', 'installing'};
  bool get _busy => _pending || _active.contains(_state);

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _loadStatus({String? refusal, String? requestedChannel}) async {
    _pending = true;
    try {
      final data = await widget.api.getOtaStatus().timeout(
        const Duration(seconds: 10),
      );
      if (!mounted) return;
      final channel = data['channel'];
      if (channel != null && !_channels.containsKey(channel)) {
        throw const FormatException('Unknown release channel');
      }
      _channel = channel as String?;
      if (requestedChannel != null && _channel == requestedChannel) {
        refusal = null;
      }
      // Another client may have switched channels. Keep the refusal visible
      // and require a fresh check before offering another install.
      final state = data['state'] as String? ?? 'idle';
      final completed = state == 'success' || state == 'error';
      if (refusal != null && !_active.contains(state) && !completed) {
        _fail(refusal);
        return;
      }
      setState(() {
        _pending = false;
        _state = state;
        _currentVersion = data['current_version'] as String? ?? '';
        _latestVersion = data['latest_version'] as String? ?? '';
        _progress = (data['progress_percent'] as num?)?.toInt() ?? 0;
        _notice = refusal;
        _errorMessage = data['error_message'] as String? ?? '';
      });
      if (_busy) {
        _poll = Timer(
          const Duration(seconds: 1),
          () => _loadStatus(refusal: refusal),
        );
      }
    } catch (e) {
      _channel = null;
      _fail(refusal ?? 'Failed to load firmware status: $e');
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _pending = false;
      _state = 'error';
      _latestVersion = '';
      _notice = null;
      _errorMessage = message;
    });
  }

  // Serialize writes and status reads so a late poll can't restore an old offer.
  Future<void> _run(
    String action,
    Future<void> Function() send, {
    String? requestedChannel,
  }) async {
    if (!mounted || _busy) return;
    setState(() {
      _pending = true;
      _notice = null;
      _state = action == 'check' ? 'checking' : 'idle';
      _errorMessage = '';
      _latestVersion = '';
    });
    try {
      await send();
      if (mounted) await _loadStatus();
    } catch (e) {
      if (!mounted) return;
      final message = e is ApiException ? e.body : e.toString();
      if (e is FrameAsleepException) {
        _fail('Failed to $action: $message');
        return;
      }
      // A lost PUT reply can mean the frame already saved the new channel.
      if (requestedChannel != null) setState(() => _channel = null);
      if (e is ApiException && (e.isUnauthorized || e.isRateLimited)) {
        _fail('Failed to $action: $message');
      } else if (e is ApiException && e.statusCode == 409) {
        await _loadStatus(
          refusal:
              'Could not $action while a firmware check or install was in progress.',
        );
      } else if (e is! ApiException && requestedChannel == null) {
        // A reboot can drop the connection after the frame accepted the POST.
        await _loadStatus(refusal: 'No confirmation of the $action request.');
      } else if (requestedChannel != null ||
          (e is ApiException && e.statusCode == 200)) {
        await _loadStatus(
          refusal: 'Failed to $action: $message',
          requestedChannel: requestedChannel,
        );
      } else {
        _fail('Failed to $action: $message');
      }
    }
  }

  Future<void> _pickChannel() async {
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Release channel'),
        children: [
          for (final entry in _channels.entries)
            ListTile(
              title: Text(entry.value),
              subtitle: Text(
                entry.key == 'dev'
                    ? 'Development builds may be unstable. Automatic updates will also use Dev.'
                    : 'Published releases. To return from Dev, select Stable and tap Check, then Install.',
              ),
              trailing: entry.key == _channel ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(context, entry.key),
            ),
        ],
      ),
    );
    if (selected == null || selected == _channel) return;
    await _run(
      'change release channel',
      () => widget.api.setOtaChannel(selected),
      requestedChannel: selected,
    );
  }

  Future<void> _installUpdate() async {
    final channel = _channel;
    final version = _latestVersion;
    final label = channel == null
        ? version
        : '$version (${_channels[channel]})';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Install update'),
        content: Text(
          'Install firmware $label? The frame restarts afterwards.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Install'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(
      'install',
      () => widget.api.startOtaUpdate(
        target: channel == null ? null : (channel: channel, version: version),
      ),
    );
  }

  String get _statusMessage {
    switch (_state) {
      case 'checking':
        return 'Checking for updates…';
      case 'update_available':
        return 'Update available: $_latestVersion';
      case 'downloading':
        return 'Downloading firmware…';
      case 'installing':
        return 'Installing firmware…';
      case 'success':
        return 'Installed. The frame restarts now.';
      case 'error':
        return _errorMessage.isNotEmpty ? _errorMessage : 'Update failed';
      case 'up_to_date':
        return 'You\'re running the latest version.';
      default:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final isChecking = _state == 'checking';
    final isInstalling = _state == 'downloading' || _state == 'installing';
    final updateAvailable =
        _state == 'update_available' &&
        _latestVersion.isNotEmpty &&
        _latestVersion != '-';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          title: const Text('Current version'),
          subtitle: Text(
            _currentVersion.isEmpty ? 'Loading…' : _currentVersion,
          ),
        ),
        if (_channel != null)
          ListTile(
            title: const Text('Release channel'),
            subtitle: Text(_channels[_channel]!),
            trailing: const Icon(Icons.chevron_right),
            enabled: !_busy,
            onTap: _pickChannel,
          ),
        if (_latestVersion.isNotEmpty && _latestVersion != '-')
          ListTile(
            title: const Text('Latest version'),
            subtitle: Text(_latestVersion),
            trailing: updateAvailable
                ? const Chip(
                    label: Text('New'),
                    backgroundColor: Colors.green,
                    labelStyle: TextStyle(color: Colors.white, fontSize: 12),
                  )
                : null,
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _run('check', widget.api.checkOtaUpdate),
                icon: isChecking
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
                label: const Text('Check'),
              ),
              if (updateAvailable) ...[
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _busy ? null : _installUpdate,
                  icon: isInstalling
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.download),
                  label: const Text('Install'),
                ),
              ],
            ],
          ),
        ),
        if (isInstalling)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Column(
              children: [
                LinearProgressIndicator(value: _progress / 100),
                const SizedBox(height: 4),
                Text(
                  '$_progress%',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        if (_notice case final notice?)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text(notice, style: Theme.of(context).textTheme.bodySmall),
          ),
        if (_statusMessage.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text(
              _statusMessage,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: _state == 'error'
                    ? Theme.of(context).colorScheme.error
                    : _state == 'success' || updateAvailable
                    ? Colors.green
                    : null,
              ),
            ),
          ),
      ],
    );
  }
}

/// Sets, changes or removes the password on the frame itself, through
/// [DeviceProvider.changeFramePassword]. Stays open on failure so the error
/// can be read and the attempt repeated; pops with a record on success, whose
/// warning is set when the frame took the change but confirming it failed.
class _FramePasswordDialog extends StatefulWidget {
  const _FramePasswordDialog({required this.provider, required this.turnOff});

  final DeviceProvider provider;
  final bool turnOff;

  @override
  State<_FramePasswordDialog> createState() => _FramePasswordDialogState();
}

class _FramePasswordDialogState extends State<_FramePasswordDialog> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  /// Why the typed passwords cannot be used, or null when they can.
  String? _validate() {
    final password = _password.text;
    if (password.isEmpty) return 'Enter a password.';
    if (password.contains('\u0000')) {
      return 'The password cannot contain a NUL character.';
    }
    final bytes = utf8.encode(password).length;
    if (bytes > DeviceProvider.maxFramePasswordBytes) {
      return 'Too long: the frame accepts at most '
          '${DeviceProvider.maxFramePasswordBytes} bytes (this is $bytes).';
    }
    if (password != _confirm.text) return 'The passwords do not match.';
    return null;
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = message;
    });
  }

  Future<void> _submit() async {
    final invalid = widget.turnOff ? null : _validate();
    if (invalid != null) {
      setState(() => _error = invalid);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    String? warning;
    try {
      await widget.provider.changeFramePassword(
        widget.turnOff ? '' : _password.text,
      );
    } on FramePasswordException catch (e) {
      if (!e.applied) {
        _fail(e.message);
        return;
      }
      warning = e.message;
    } catch (e) {
      _fail('Failed: $e');
      return;
    }
    if (mounted) Navigator.pop(context, (warning: warning));
  }

  @override
  Widget build(BuildContext context) {
    final changing = widget.provider.config?.httpAuthEnabled ?? false;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(
          widget.turnOff
              ? 'Turn off password protection?'
              : changing
              ? 'Change password'
              : 'Turn on password protection',
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.turnOff)
                const Text(
                  "Anyone on this network will be able to use the frame's "
                  'web interface and API without a password.',
                )
              else ...[
                const Text(
                  'Requests to the frame without this password will be '
                  'refused. It is also saved in this app.',
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _password,
                  obscureText: true,
                  autofocus: true,
                  enabled: !_busy,
                  decoration: const InputDecoration(
                    labelText: 'New password',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _confirm,
                  obscureText: true,
                  enabled: !_busy,
                  decoration: const InputDecoration(
                    labelText: 'Repeat new password',
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _submit(),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: widget.turnOff
                ? FilledButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.error,
                  )
                : null,
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(widget.turnOff ? 'Turn off' : 'Save'),
          ),
        ],
      ),
    );
  }
}

/// Shown while the frame is refusing our requests: it wants a password we do
/// not have, or it is locked out after wrong ones. Only the gallery navigates
/// away on a 401, and Settings replaces it, so a password changed on the frame
/// while this screen is open has to be surfaced here -- otherwise every edit
/// just fails. Saving a password clears [DeviceProvider.needsPassword], and
/// the lockout clears itself once the frame answers again.
class _FrameBanner extends StatelessWidget implements PreferredSizeWidget {
  const _FrameBanner({required this.icon, required this.message, this.action});

  final IconData icon;
  final String message;
  final Widget? action;

  @override
  Size get preferredSize => const Size.fromHeight(64);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.errorContainer,
      child: SizedBox(
        height: preferredSize.height,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Icon(icon, color: scheme.onErrorContainer),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(color: scheme.onErrorContainer),
                ),
              ),
              ?action,
            ],
          ),
        ),
      ),
    );
  }
}
