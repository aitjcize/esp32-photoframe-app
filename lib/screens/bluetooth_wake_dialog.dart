import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:universal_ble/universal_ble.dart';

import '../models/bluetooth_wake.dart';
import '../models/device.dart';
import '../services/bluetooth_wake.dart';

/// Return the selected local ID only after an explicit, successful wake.
class BluetoothWakeDialog extends StatefulWidget {
  const BluetoothWakeDialog({
    super.key,
    required this.device,
    required this.target,
  });

  final Device device;
  final WakeTarget target;

  @override
  State<BluetoothWakeDialog> createState() => _BluetoothWakeDialogState();
}

class _BluetoothWakeDialogState extends State<BluetoothWakeDialog> {
  bool get _ios => defaultTargetPlatform == TargetPlatform.iOS;
  bool get _useMac => !_ios && widget.target.mac.isNotEmpty;
  late String _id = _useMac ? widget.target.mac : widget.target.localId;
  List<BleDevice> _found = [];
  String? _error;
  String? _busy;

  Future<void> _run({required bool scan}) async {
    if (_busy != null) return;
    setState(() {
      _error = null;
      _found = [];
      _busy = scan ? 'Looking for nearby modules…' : 'Sending wake pulse…';
    });
    try {
      if (scan) {
        final devices = await BluetoothWake.scan();
        if (devices.isEmpty) {
          throw const WakeException('No nearby devices found.');
        }
        _found = devices;
      } else {
        await BluetoothWake.wake(_id);
        if (mounted) Navigator.pop(context, _id);
      }
    } catch (e) {
      _error = e is WakeException
          ? e.message
          : 'Bluetooth failed. Check your permissions and move closer to the module.';
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _busy != null;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text('Wake ${widget.device.name}'),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Only use a Newbit XY-MB026A wired to this frame.'),
            if (_id.isNotEmpty) Text('Module: $_id'),
            if (!_useMac && !busy) ...[
              if (_ios)
                const Text(
                  'iOS hides MAC addresses. Select the module on this phone.',
                ),
              TextButton.icon(
                icon: const Icon(Icons.bluetooth_searching),
                onPressed: () => _run(scan: true),
                label: const Text('Scan nearby'),
              ),
              for (final device in _found)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    device.name?.isNotEmpty == true
                        ? device.name!
                        : 'Unnamed device',
                  ),
                  subtitle: Text(
                    '${device.deviceId}\n${device.rssi ?? "?"} dBm',
                  ),
                  onTap: () => setState(() {
                    _id = device.deviceId;
                    _found = [];
                  }),
                ),
            ],
            if (_busy != null) ...[
              const LinearProgressIndicator(),
              Text(_busy!),
            ],
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: busy || _id.isEmpty || _found.isNotEmpty
                ? null
                : () => _run(scan: false),
            child: const Text('Wake'),
          ),
        ],
      ),
    );
  }
}

class BluetoothWakeSettings extends StatefulWidget {
  const BluetoothWakeSettings({super.key, required this.config});
  final BluetoothWakeConfig config;

  @override
  State<BluetoothWakeSettings> createState() => _BluetoothWakeSettingsState();
}

class _BluetoothWakeSettingsState extends State<BluetoothWakeSettings> {
  late bool _enabled = widget.config.enabled;
  late int _pin = widget.config.gpio;
  late final _mac = TextEditingController(text: widget.config.mac);
  bool _invalid = false;

  @override
  void dispose() {
    _mac.dispose();
    super.dispose();
  }

  void _save() {
    final address = _mac.text.trim().toUpperCase();
    if (address.isNotEmpty && !BluetoothWakeConfig.validMac(address)) {
      setState(() => _invalid = true);
      return;
    }
    Navigator.pop(
      context,
      BluetoothWakeConfig(widget.config.pins, _enabled, _pin, address),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pins = widget.config.pins;
    return AlertDialog(
      title: const Text('Bluetooth Wake'),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Enable XY-MB026A'),
            value: _enabled,
            onChanged: (v) => setState(() => _enabled = v),
          ),
          DropdownButton<int>(
            value: _pin,
            isExpanded: true,
            items: [
              for (final pin in pins)
                DropdownMenuItem(
                  value: pin,
                  child: Text('GPIO $pin${pin == pins.first ? " (Wake)" : ""}'),
                ),
            ],
            onChanged: (pin) => setState(() => _pin = pin!),
          ),
          Text(
            _pin == pins.first
                ? 'Shared Wake requires hardware inversion and a pulse limiter. Holding Wake for 5 seconds can reset WiFi.'
                : 'Use a direct active-high signal on this dedicated input.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _mac,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: 'Module MAC (optional)',
              hintText: 'AA:BB:CC:DD:EE:FF',
              errorText: _invalid ? 'Enter a valid module MAC' : null,
            ),
          ),
          const Text(
            'Wake from the Devices list. On iOS or without a MAC, choose the nearby module there.',
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
