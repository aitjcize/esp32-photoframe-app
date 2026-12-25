import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/config.dart';
import '../../providers/device_provider.dart';
import '../../services/cron.dart';
import '../../services/timezone_label.dart';
import '../../widgets/settings_group.dart';
import '../rotation_schedule_screen.dart';
import '../schedule_editing.dart';
import 'settings_page.dart';
import 'timezone_screen.dart';
import 'web_sources.dart';

/// When the frame changes its picture, and to which.
class RotationPage extends StatelessWidget {
  const RotationPage({super.key});

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'Auto rotate',
    someNeedFrame: showsCertificates(context.watch<DeviceProvider>().config),
    children: (context, provider, config) => [
      SettingsGroup(
        children: [
          SwitchListTile(
            title: const Text('Auto rotate'),
            subtitle: const Text('Change the picture by the schedule'),
            value: config.autoRotate,
            onChanged: (v) =>
                saveSettings(context, provider, {'auto_rotate': v}),
          ),
          if (config.rotateSchedules case final schedules?)
            // Every source setting is a schedule's (#180)
            SettingRow(
              'Rotation schedule',
              cardsFromSchedules(schedules).map(describeSchedule).join('\n'),
              onTap: () => editSchedules(context),
            )
          else
            SettingRow(
              'Rotation schedule',
              summarizeSchedule(config.rotateCron),
              onTap: () => _editSchedule(context, provider, config),
            ),
          SettingRow(
            'Time zone',
            config.timezone.isEmpty
                ? 'Not set'
                : timezoneLabel(config.timezone) ?? config.timezone,
            onTap: () => _editTimezone(context, provider, config),
          ),
        ],
      ),
      if (config.rotateSchedules == null) ..._source(context, provider, config),
      // Quiet hours of firmware before cron schedules, which bound the active
      // hours themselves
      if (!config.supportsCron && config.rotateSchedules == null)
        _quietHours(context, provider, config),
      ?webSources(context, provider, config),
    ],
  );
}

/// The one source of every schedule, on firmware before #180.
List<Widget> _source(
  BuildContext context,
  DeviceProvider provider,
  DeviceConfig config,
) => [
  SettingsGroup(
    title: 'Pictures',
    children: [
      SettingRow(
        'Source',
        config.rotationMode == 'url' ? 'URL' : 'Frame storage',
        onTap: () => pickSetting(context, provider, 'Source', 'rotation_mode', {
          if (provider.systemInfo?.keepsPictures ?? true)
            'storage': 'Frame storage',
          'url': 'URL',
        }),
      ),
      if (config.rotationMode == 'storage')
        SettingRow(
          'Order',
          config.sdRotationMode == 'random' ? 'Random' : 'In order',
          onTap: () => pickSetting(
            context,
            provider,
            'Order',
            'sd_rotation_mode',
            {'sequential': 'In order', 'random': 'Random'},
          ),
        ),
      if (config.rotationMode == 'url') ...[
        SettingRow(
          'Image URL',
          config.imageUrl.isEmpty ? 'Not set' : config.imageUrl,
          maxLines: 1,
          onTap: () => editText(
            context,
            provider,
            'Image URL',
            config.imageUrl,
            'image_url',
          ),
        ),
        if (provider.systemInfo?.keepsPictures ?? true)
          SwitchListTile(
            title: const Text('Save downloaded images to Downloads album'),
            value: config.saveDownloadedImages,
            onChanged: (v) =>
                saveSettings(context, provider, {'save_downloaded_images': v}),
          ),
        SettingRow(
          'Access token',
          config.accessToken.isEmpty ? 'Not set' : '\u2022' * 8,
          onTap: () => editText(
            context,
            provider,
            'Access token',
            config.accessToken,
            'access_token',
          ),
        ),
        SettingRow(
          'Custom header',
          config.httpHeaderKey.isEmpty
              ? 'Not set'
              : '${config.httpHeaderKey}: ${config.httpHeaderValue}',
          onTap: () => _editHeader(context, provider),
        ),
      ],
    ],
  ),
];

Widget _quietHours(
  BuildContext context,
  DeviceProvider provider,
  DeviceConfig config,
) => SettingsGroup(
  children: [
    SwitchListTile(
      title: const Text('Sleep schedule'),
      subtitle: Text(
        config.sleepScheduleEnabled
            ? '${_formatMinutes(config.sleepScheduleStart)} \u2013 '
                  '${_formatMinutes(config.sleepScheduleEnd)}'
            : 'Off',
      ),
      value: config.sleepScheduleEnabled,
      onChanged: (v) =>
          saveSettings(context, provider, {'sleep_schedule_enabled': v}),
    ),
    if (config.sleepScheduleEnabled) ...[
      SettingRow(
        'Sleep from',
        _formatMinutes(config.sleepScheduleStart),
        onTap: () => _pickTime(
          context,
          provider,
          'sleep_schedule_start',
          config.sleepScheduleStart,
        ),
      ),
      SettingRow(
        'Sleep until',
        _formatMinutes(config.sleepScheduleEnd),
        onTap: () => _pickTime(
          context,
          provider,
          'sleep_schedule_end',
          config.sleepScheduleEnd,
        ),
      ),
    ],
  ],
);

Future<void> _editTimezone(
  BuildContext context,
  DeviceProvider provider,
  DeviceConfig config,
) async {
  final rule = await Navigator.push<String>(
    context,
    MaterialPageRoute(builder: (_) => TimezoneScreen(current: config.timezone)),
  );
  if (rule == null || rule == config.timezone || !context.mounted) return;
  await saveSettings(context, provider, {'timezone': rule});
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
  saveSettings(context, provider, updates);
}

String _formatMinutes(int minutesFromMidnight) {
  final h = minutesFromMidnight ~/ 60;
  final m = minutesFromMidnight % 60;
  return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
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
    saveSettings(context, provider, {key: picked.hour * 60 + picked.minute});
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
            saveSettings(context, provider, {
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
