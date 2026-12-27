import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/device.dart';
import '../../providers/device_provider.dart';
import '../../widgets/page_scaffold.dart';
import '../../widgets/settings_group.dart';
import '../schedule_editing.dart';
import 'settings_page.dart';

/// What helps to find out why a frame misbehaves.
class TroubleshootingPage extends StatelessWidget {
  const TroubleshootingPage({super.key});

  /// Whether there is anything on it
  static bool has(DeviceProvider provider) =>
      provider.config?.debugLog != null ||
      provider.systemInfo?.lastCrash != null;

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'Troubleshooting',
    children: (context, provider, config) {
      final keeps = provider.systemInfo?.keepsPictures ?? true;
      return [
        if (provider.systemInfo?.lastCrash case final crash?)
          _lastCrash(context, provider, crash),
        if (config.debugLog case final on?)
          SettingsGroup(
            title: 'Debug log',
            children: [
              SwitchListTile(
                title: const Text('Keep a log'),
                subtitle: Text(
                  keeps
                      ? 'The frame notes what it does in its storage. Turn it '
                            'on, let the problem happen, then look here.'
                      : 'The frame needs storage, such as an SD card, to keep '
                            'one.',
                ),
                value: on,
                onChanged: keeps || on
                    ? (v) => saveSettings(context, provider, {
                        'debug_log_enabled': v,
                      })
                    : null,
              ),
              if (keeps)
                SettingRow(
                  'Show the log',
                  '',
                  onTap: () =>
                      openSettingsPage(context, DebugLogPage(provider)),
                ),
            ],
          ),
      ];
    },
  );

  static Widget _lastCrash(
    BuildContext context,
    DeviceProvider provider,
    CrashReport crash,
  ) {
    final words = MaterialLocalizations.of(context);
    final at = crash.at;
    return SettingsGroup(
      title: 'Last crash',
      children: [
        ListTile(
          title: Text(
            at == null
                ? 'The frame crashed'
                : 'The frame crashed on ${words.formatMediumDate(at)} at '
                      '${words.formatTimeOfDay(TimeOfDay.fromDateTime(at))}',
          ),
          subtitle: Text(
            [
              crash.reason,
              crash.firmware,
            ].where((s) => s.isNotEmpty).join(' \u2022 '),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.copy),
          title: const Text('Copy the report'),
          subtitle: const Text('To add to a bug report'),
          onTap: () => _copy(context, crash.summary, 'The report is copied'),
        ),
        ListTile(
          leading: const Icon(Icons.delete_outline),
          title: const Text('Delete the report'),
          onTap: () async {
            final messenger = ScaffoldMessenger.of(context);
            try {
              await provider.apiClient!.clearCrash();
              await provider.refreshSystemInfo();
            } catch (e) {
              messenger.showSnackBar(
                SnackBar(content: Text('Not deleted: $e')),
              );
            }
          },
        ),
      ],
    );
  }
}

Future<void> _copy(BuildContext context, String text, String done) async {
  final messenger = ScaffoldMessenger.of(context);
  await Clipboard.setData(ClipboardData(text: text));
  messenger.showSnackBar(SnackBar(content: Text(done)));
}

/// What the frame logged, the newest at the bottom, where it opens.
class DebugLogPage extends StatefulWidget {
  const DebugLogPage(this.provider, {super.key});

  final DeviceProvider provider;

  /// Android's clipboard takes about a megabyte, two bytes for a character
  static const copied = 200000;

  @override
  State<DebugLogPage> createState() => _DebugLogPageState();
}

class _DebugLogPageState extends State<DebugLogPage> {
  // Newest first; null until it is read
  List<String>? _lines;
  String? _error;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final log = await widget.provider.apiClient!.getDebugLog();
      if (!mounted) return;
      setState(() {
        _error = null;
        _lines = [
          for (final line in (log ?? '').split('\n').reversed)
            if (line.trim().isNotEmpty) line.trimRight(),
        ];
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not read the log: $e');
    }
  }

  Future<void> _copyLog() async {
    final picked = <String>[];
    var length = 0;
    for (final line in _lines!) {
      length += line.length + 1;
      if (length > DebugLogPage.copied) break;
      picked.add(line);
    }
    await _copy(
      context,
      picked.reversed.join('\n'),
      picked.length == _lines!.length
          ? 'The log is copied'
          : 'The last ${picked.length} lines are copied',
    );
  }

  Future<void> _delete() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete the log?'),
        content: const Text('The frame starts a new one if it still logs.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    try {
      await widget.provider.apiClient!.clearDebugLog();
      await _read();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Not deleted: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final lines = _lines, theme = Theme.of(context);
    final some = lines != null && lines.isNotEmpty;
    return PageScaffold(
      appBar: AppBar(
        title: const Text('Debug log'),
        actions: [
          IconButton(
            icon: const Icon(Icons.copy),
            tooltip: 'Copy the log',
            onPressed: some ? _copyLog : null,
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Delete the log',
            onPressed: some ? _delete : null,
          ),
        ],
      ),
      body: _error != null || (lines != null && lines.isEmpty)
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  _error ?? 'Nothing is logged yet',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : lines == null
          ? const Center(child: CircularProgressIndicator())
          : SelectionArea(
              child: ListView.builder(
                reverse: true,
                padding: EdgeInsets.fromLTRB(
                  16,
                  8,
                  16,
                  16 + MediaQuery.paddingOf(context).bottom,
                ),
                itemCount: lines.length,
                itemBuilder: (context, i) => Text(
                  lines[i],
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    fontFamilyFallback: const ['Menlo', 'Courier'],
                  ),
                ),
              ),
            ),
    );
  }
}
