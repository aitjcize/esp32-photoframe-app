import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../models/device.dart';
import '../providers/device_provider.dart';
import '../services/api_client.dart';
import '../services/device_discovery.dart';
import '../services/saved_devices.dart';
import 'provisioning_screen.dart';

class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key, this.createDiscovery});

  /// Makes the mDNS discovery this screen runs. Tests swap in a fake.
  final DeviceDiscovery Function()? createDiscovery;

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  late final DeviceDiscovery _discovery =
      widget.createDiscovery?.call() ?? DeviceDiscovery();
  List<Device> _discoveredDevices = [];
  List<Device> _savedDevices = [];
  Set<String> _onlineHosts = {};
  StreamSubscription<List<Device>>? _sub;
  StreamSubscription<Set<String>>? _onlineSub;

  @override
  void initState() {
    super.initState();
    _loadSavedDevices();
    _sub = _discovery.devices.listen((devices) {
      setState(() => _discoveredDevices = devices);
    });
    _onlineSub = _discovery.onlineHosts.listen((hosts) {
      setState(() => _onlineHosts = hosts);
    });
    _startScan();
  }

  Future<void> _loadSavedDevices() async {
    final devices = await SavedDevices.load();
    if (mounted) {
      setState(() => _savedDevices = devices);
      _discovery.startOnlineCheck(devices);
    }
  }

  Future<void> _startScan() async {
    try {
      await _discovery.startDiscovery();
    } catch (e) {
      debugPrint('Discovery error: $e');
    }
  }

  Future<void> _connectToDevice(Device device) async {
    // A frame may require a password on its own HTTP API
    // (esp32-photoframe #130). We only learn that from the 401, so connect,
    // and ask for the password when the frame demands one -- also when a
    // saved frame has had a password set (or changed) since it was added.
    var candidate = device;
    while (true) {
      if (!mounted) return;
      _showConnectingDialog();

      final provider = context.read<DeviceProvider>();
      // Resolves the host and sends one request with the password. The
      // provider sends nothing else until that is answered, so a wrong
      // password costs one refusal, and the frame's lockout (after five of
      // them) is not spent on a single typo.
      SystemInfo sysInfo;
      try {
        sysInfo = await provider.connectToDevice(candidate);
      } catch (e) {
        if (!mounted) return;
        Navigator.pop(context); // dismiss spinner
        if (e is ApiException && e.isUnauthorized) {
          final password = await _promptForPassword(
            candidate,
            rejected: candidate.password.isNotEmpty,
          );
          if (password == null || password.isEmpty) {
            provider.disconnect();
            return;
          }
          candidate = candidate.copyWith(password: password);
          continue;
        }
        // Nothing to hold on to: with no screen watching it, a connection
        // kept here would only keep the frame awake. Tapping again retries.
        provider.disconnect();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              // A lockout is the frame refusing this phone for a while after
              // wrong passwords. It is up; "offline" would send the owner
              // chasing the network instead of waiting.
              e is ApiException && e.isRateLimited
                  ? '${describeLockout(e.retryAfter)} Wait, then try again.'
                  : 'Device is offline or unreachable',
            ),
          ),
        );
        return;
      }

      if (!mounted) return;
      Navigator.pop(context); // dismiss spinner
      // Save with original host (mDNS name), not resolved IP
      await SavedDevices.addDevice(
        Device(
          name: sysInfo.deviceName.isNotEmpty
              ? sysInfo.deviceName
              : candidate.name,
          host: candidate.host,
          port: candidate.port,
          password: candidate.password,
        ),
      );
      if (!mounted) return;
      context.go('/gallery');
      return;
    }
  }

  void _showConnectingDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: Center(
          child: Card(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('Connecting...'),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Asks for the frame's HTTP API password. Returns null when cancelled. The
  /// field is write-only: the frame never reports the password back, so there
  /// is nothing to prefill even when one is already stored. [rejected] says
  /// the frame refused the one just sent, saved or typed.
  Future<String?> _promptForPassword(Device device, {required bool rejected}) {
    // No controller: nothing to prefill, and the field's own state lasts
    // exactly as long as the dialog. A controller made here would have to be
    // disposed after showDialog returns, while the dialog is still animating
    // out and may rebuild the field with it.
    var password = '';
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Password Required'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              rejected
                  ? '${device.name} rejected the password. Enter the '
                        "password set on the frame's own web interface."
                  : '${device.name} is password-protected. Enter the password '
                        "set on the frame's own web interface.",
            ),
            const SizedBox(height: 16),
            TextField(
              autofocus: true,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Frame password',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => password = v,
              onSubmitted: (v) => Navigator.pop(context, v),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, password),
            child: const Text('Connect'),
          ),
        ],
      ),
    );
  }

  void _connectManual(String host) {
    if (host.isEmpty) return;
    // Reuse the password already saved for this host, so reaching a known
    // frame by typing its address does not mean typing its password too.
    final saved = _savedDevices.indexWhere((d) => d.host == host);
    _connectToDevice(
      Device(
        name: host,
        host: host,
        password: saved >= 0 ? _savedDevices[saved].password : '',
      ),
    );
  }

  void _showManualConnectDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Manual Connection'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'IP address or hostname',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) {
            Navigator.pop(context);
            _connectManual(v.trim());
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(context);
              _connectManual(controller.text.trim());
            },
            child: const Text('Connect'),
          ),
        ],
      ),
    );
  }

  Future<void> _removeSavedDevice(Device device) async {
    await SavedDevices.removeDevice(device);
    await _loadSavedDevices();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _onlineSub?.cancel();
    _discovery.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('ESP32 PhotoFrame'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add_circle_outline),
            tooltip: 'Set up new device',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ProvisioningScreen()),
            ),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Saved devices
            if (_savedDevices.isNotEmpty) ...[
              Text('Devices', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              ...List.generate(_savedDevices.length, (index) {
                final device = _savedDevices[index];
                final isOnline = _onlineHosts.contains(device.host);
                return ListTile(
                  leading: Icon(
                    isOnline ? Icons.wifi : Icons.wifi_off,
                    color: isOnline ? Colors.green : null,
                  ),
                  title: Text(device.name),
                  subtitle: Text(device.host),
                  trailing: IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => _removeSavedDevice(device),
                    tooltip: 'Remove',
                  ),
                  onTap: () => _connectToDevice(device),
                );
              }),
              const Divider(),
              const SizedBox(height: 8),
            ],

            // Discovered devices
            Text(
              'Discovered Devices',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Expanded(
              child: () {
                // Filter out devices already in saved list
                final savedHosts = _savedDevices.map((d) => d.host).toSet();
                final filtered = _discoveredDevices
                    .where((d) => !savedHosts.contains(d.host))
                    .toList();
                return filtered.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'No new devices found.',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                            ),
                            const SizedBox(height: 8),
                            TextButton(
                              onPressed: _showManualConnectDialog,
                              child: const Text('Enter IP address manually'),
                            ),
                          ],
                        ),
                      )
                    : ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final device = filtered[index];
                          return ListTile(
                            leading: const Icon(Icons.image),
                            title: Text(device.name),
                            subtitle: Text('${device.host}:${device.port}'),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _connectToDevice(device),
                          );
                        },
                      );
              }(),
            ),
          ],
        ),
      ),
    );
  }
}
