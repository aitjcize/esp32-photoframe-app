import 'dart:async';
import 'dart:typed_data';

import 'package:universal_ble/universal_ble.dart';

import '../models/bluetooth_wake.dart';

class WakeException implements Exception {
  const WakeException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Foreground only. Neither the frame's WiFi nor an automation server is needed.
class BluetoothWake {
  static const _service = '0000f000-0000-1000-8000-00805f9b34fb';
  static const _output = '0000f001-0000-1000-8000-00805f9b34fb';
  static const _timeout = Duration(seconds: 8);
  static const _pulse = Duration(milliseconds: 100);

  static Future<void> _ready() async {
    try {
      await UniversalBle.requestPermissions();
    } catch (_) {
      throw const WakeException(
        'Allow Bluetooth access in system settings. Android 11 and earlier also require location access.',
      );
    }
    if (await UniversalBle.getBluetoothAvailabilityState() !=
        AvailabilityState.poweredOn) {
      throw const WakeException('Turn on Bluetooth and try again.');
    }
  }

  static Future<List<BleDevice>> scan() async {
    await _ready();
    final found = <String, BleDevice>{};
    final sub = UniversalBle.scanStream.listen((device) {
      if (device.connectable != false) found[device.deviceId] = device;
    });
    try {
      await UniversalBle.startScan().timeout(_timeout);
      await Future<void>.delayed(const Duration(seconds: 5));
    } finally {
      await sub.cancel();
      await UniversalBle.stopScan().timeout(_timeout);
    }
    return found.values.toList()
      ..sort((a, b) => (b.rssi ?? -128).compareTo(a.rssi ?? -128));
  }

  static Future<void> wake(String id, {WakeMode mode = WakeMode.pulse}) async {
    await _ready();
    try {
      await UniversalBle.connect(id, timeout: _timeout);
      if (mode == WakeMode.link) {
        // LINK is asserted by the connection itself, without a GATT write.
        await Future<void>.delayed(const Duration(milliseconds: 200));
        return;
      }
      final services = await UniversalBle.discoverServices(
        id,
        timeout: _timeout,
      );
      for (final service in services) {
        if (service.uuid != _service) continue;
        for (final characteristic in service.characteristics) {
          if (characteristic.uuid != _output) continue;
          final props = characteristic.properties;
          final ack = props.contains(CharacteristicProperty.write);
          if (!ack &&
              !props.contains(CharacteristicProperty.writeWithoutResponse)) {
            continue;
          }
          await pulse(
            (value) => UniversalBle.write(
              id,
              _service,
              _output,
              Uint8List.fromList([value]),
              withoutResponse: !ack,
              timeout: const Duration(milliseconds: 400),
            ),
            waitForSend: !ack,
          );
          return;
        }
      }
      throw const WakeException(
        'No writable XY-MBO26A output found. Check your module selection.',
      );
    } finally {
      var disconnected = false;
      try {
        const timeout = Duration(seconds: 2);
        await UniversalBle.disconnect(id, timeout: timeout).timeout(timeout);
        // The plugin can log a teardown error without throwing.
        if (mode == WakeMode.link) {
          disconnected =
              await UniversalBle.getConnectionState(id, timeout: timeout) ==
              BleConnectionState.disconnected;
        }
      } catch (_) {
        // Preserve the original write error when IO1 is used.
      }
      if (mode == WakeMode.link && !disconnected) {
        throw const WakeException(
          'Could not confirm disconnection. Check the module and its LINK output.',
        );
      }
    }
  }

  static Future<void> pulse(
    Future<void> Function(int) write, {
    bool waitForSend = false,
  }) async {
    try {
      await write(1);
      await Future<void>.delayed(_pulse);
    } finally {
      // A lost acknowledgement doesn't mean the module missed the press.
      try {
        await write(0);
      } catch (_) {
        await Future<void>.delayed(_pulse);
        try {
          await write(0);
        } catch (_) {
          throw const WakeException(
            'Could not release the module. Check its output immediately.',
          );
        }
      }
      // Let a queued write without response leave before disconnecting.
      if (waitForSend) await Future<void>.delayed(_pulse);
    }
  }
}
