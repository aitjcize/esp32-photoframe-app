import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/device.dart';
import '../../models/wifi_network.dart';
import '../../providers/device_provider.dart';
import '../../services/api_client.dart';
import '../../services/hostname.dart';
import '../../services/saved_devices.dart';
import '../frame_screen.dart';
import '../hotspot_join_dialog.dart';
import '../schedule_editing.dart';

void editWifi(BuildContext context, DeviceProvider provider) {
  final ssidCtrl = TextEditingController(text: provider.config?.wifiSsid ?? '');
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
            saveSettings(context, provider, updates);
            Navigator.pop(context);
          },
          child: const Text('Save'),
        ),
      ],
    ),
  );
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
        wakeKey: provider.systemInfo?.wakeKey ?? '',
      ),
      provider.systemInfo?.deviceId ?? '',
    );
  }
  if (!context.mounted) return;
  provider.disconnect();
  leaveFrame(context);
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

void switchToHotspot(BuildContext context, DeviceProvider provider) async {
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

void switchToHomeWifi(BuildContext context, DeviceProvider provider) async {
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
            ? e.message
            : e is TimeoutException
            ? "The frame didn't answer. If it switched, it shows a QR code "
                  'for its address once it is on the network.'
            : 'Failed: $e';
      });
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
