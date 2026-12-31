import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/server.dart';
import '../../providers/device_provider.dart';
import '../../services/api_client.dart';
import '../../services/stored_settings.dart';
import '../../widgets/settings_group.dart';
import '../schedule_editing.dart';
import 'settings_page.dart';

/// The frame's firmware and its updates.
class FirmwarePage extends StatelessWidget {
  const FirmwarePage({super.key});

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'Firmware',
    someNeedFrame: true,
    children: (context, provider, config) => [
      if (config.isHotspot)
        SettingsGroup(
          children: [
            ListTile(
              title: Text(provider.systemInfo?.firmwareVersion ?? 'Firmware'),
              subtitle: const Text(
                'The frame is on its own hotspot, where it finds no updates. '
                'Put it on a WiFi network to look for them.',
              ),
            ),
          ],
        )
      else
        SettingsGroup(
          children: [
            if (provider.stored case final stored?) ...[
              ListTile(
                title: const Text('Current version'),
                subtitle: Text(
                  stored.frame.firmware.isEmpty
                      ? notKnownAsleep
                      : stored.frame.firmware,
                ),
              ),
              _StoredChannel(key: ObjectKey(stored), stored: stored),
              const SettingRow(
                'Look for updates',
                'And install them',
                onTap: null,
              ),
            ] else if (provider.verifiedApiClient case final api?)
              _OtaSection(key: ObjectKey(api), api: api),
            // Only firmware that has the setting reports it.
            if (config.autoUpdate case final on?)
              SwitchListTile(
                title: const Text('Update firmware automatically'),
                subtitle: const Text(
                  'The frame looks for new firmware once a day and installs it',
                ),
                value: on,
                onChanged: (v) =>
                    saveSettings(context, provider, {'auto_update': v}),
              ),
          ],
        ),
    ],
  );
}

const _channels = {'stable': 'Stable', 'dev': 'Dev'};

/// Null if left as it is.
Future<String?> _askChannel(
  BuildContext context,
  String? now,
) => showDialog<String>(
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
          trailing: entry.key == now ? const Icon(Icons.check) : null,
          onTap: () => Navigator.pop(context, entry.key),
        ),
    ],
  ),
);

/// The channel of a frame that doesn't answer. The server knows it, and keeps a
/// change until the frame next fetches a picture.
class _StoredChannel extends StatefulWidget {
  const _StoredChannel({super.key, required this.stored});

  final StoredSettings stored;

  @override
  State<_StoredChannel> createState() => _StoredChannelState();
}

class _StoredChannelState extends State<_StoredChannel> {
  ServerChannel? _known;
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    widget.stored.channel().then(
      _show,
      // An older server, or it can't be reached: only the frame can tell
      onError: (Object e) {
        debugPrint('Release channel: $e');
        if (mounted) setState(() => _busy = false);
      },
    );
  }

  void _show(ServerChannel channel) {
    if (!mounted) return;
    setState(() {
      _known = channel;
      _busy = false;
    });
  }

  Future<void> _change() async {
    final known = _known!, pending = known.pending;
    final now = pending.isEmpty ? known.channel : pending;
    // One that no longer fetches here can only have its change dropped
    final to = widget.stored.delivers
        ? await _askChannel(context, now)
        : known.channel;
    if (to == null || to == now || !mounted) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    String? problem;
    try {
      final back = to == known.channel;
      final channel = await widget.stored.channel(
        known: known,
        to: back ? null : to,
        notTo: back ? pending : null,
      );
      _show(channel);
      problem = switch (channel.state) {
        'auth' => 'Your server needs the password of this frame first.',
        'changed' => 'Another frame answered at this address.',
        'unsupported' => "The frame's firmware has no release channels.",
        'error' => 'The frame refused the change.',
        _ => null,
      };
    } catch (e) {
      problem = 'Not changed: $e';
      if (mounted) setState(() => _busy = false);
    }
    if (problem == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(problem)));
  }

  @override
  Widget build(BuildContext context) {
    final known = _known;
    if (known == null || known.channel.isEmpty) {
      return SettingRow(
        'Release channel',
        _busy ? 'Asking your server…' : notKnownAsleep,
        onTap: null,
      );
    }
    String named(String channel) => _channels[channel] ?? channel;
    return SettingRow(
      'Release channel',
      known.pending.isEmpty
          ? named(known.channel)
          : '${named(known.channel)}. Changes to ${named(known.pending)} when '
                '${widget.stored.delivers ? 'the frame next fetches a picture.' : 'the frame fetches a picture from your server. Tap to cancel.'}',
      // The server checks that it is still the same frame
      onTap:
          _busy ||
              known.deviceId.isEmpty ||
              !widget.stored.delivers && known.pending.isEmpty
          ? null
          : _change,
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
  String? _channel;
  String _state = 'idle';
  String _currentVersion = '';
  String _latestVersion = '';
  int _progress = 0;
  String _errorMessage = '';
  String? _notice;
  Timer? _poll;
  bool _pending = false;

  /// Checked from here: a frame that then found nothing reports idle, as one
  /// that never looked
  bool _checked = false;

  /// Versions the frame went back from and won't install by itself again
  List<String> _rolledBack = const [];

  /// Why the last update it tried by itself didn't go through
  String _autoError = '';

  static const _active = {'checking', 'downloading', 'installing'};
  bool get _busy => _pending || _active.contains(_state);

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  bool _updating = false;

  /// The update ended while a request from before was still waiting
  bool _reload = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final updating = context.watch<DeviceProvider>().firmwareUpdate != null;
    // Over: show the version it left
    if (_updating && !updating) {
      _reload = _pending;
      if (!_pending) {
        _poll?.cancel();
        _loadStatus();
      }
    }
    _updating = updating;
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
      context.read<DeviceProvider>().noteFirmwareStatus(widget.api, data);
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
      _reload = false;
      setState(() {
        _pending = false;
        _state = state;
        _currentVersion = data['current_version'] as String? ?? '';
        _latestVersion = data['latest_version'] as String? ?? '';
        _progress = (data['progress_percent'] as num?)?.toInt() ?? 0;
        _notice = refusal;
        _errorMessage = data['error_message'] as String? ?? '';
        _autoError = data['auto_update_error'] as String? ?? '';
        _rolledBack = [
          for (final key in const [
            'rolled_back_version',
            'other_rolled_back_version',
          ])
            if (data[key] case final String version when version.isNotEmpty)
              version,
        ];
      });
      if (_busy) {
        _poll = Timer(
          const Duration(seconds: 1),
          () => _loadStatus(refusal: refusal),
        );
      }
    } catch (e) {
      if (_reload && mounted) {
        _reload = false;
        return _loadStatus(refusal: refusal);
      }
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
      _checked = false;
      _state = action == 'check' ? 'checking' : 'idle';
      _errorMessage = '';
      _latestVersion = '';
    });
    try {
      await send();
      _checked = action == 'check';
      if (mounted) await _loadStatus();
    } catch (e) {
      if (!mounted) return;
      final message = e.toString();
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
    final selected = await _askChannel(context, _channel);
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
      case 'idle' when _checked:
        return 'The frame has the latest version.';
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
        for (final version in _rolledBack)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text(
              "Firmware $version didn't start properly, so the frame went "
              "back to the one before. It won't install it by itself again, "
              'but you can.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (_autoError.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text(
              "The last automatic update didn't go through: $_autoError. "
              'The frame will try again.',
              style: Theme.of(context).textTheme.bodySmall,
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
