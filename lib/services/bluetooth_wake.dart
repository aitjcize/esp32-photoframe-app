import 'dart:async';
import 'dart:typed_data';

import 'package:universal_ble/universal_ble.dart';

import '../models/bluetooth_wake.dart';
import 'bluetooth_setup.dart';

class WakeException implements Exception {
  const WakeException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Nothing was signalled, so the frame can still be woken another way.
class NotSignalledException extends WakeException {
  const NotSignalledException(super.message);
}

/// That ID is out of range, stale or another device's.
class WrongRadioException extends NotSignalledException {
  const WrongRadioException(super.message);
}

/// It didn't answer in the time given, so it is most likely out of range.
class OutOfRangeException extends WrongRadioException {
  const OutOfRangeException(super.message);
}

/// Foreground only. Neither the frame's WiFi nor an automation server is needed.
class BluetoothWake {
  static const _service = '0000f000-0000-1000-8000-00805f9b34fb';
  static const _output = '0000f001-0000-1000-8000-00805f9b34fb';
  static const _timeout = Duration(seconds: 8);
  static const _pulse = Duration(milliseconds: 100);

  static Future<void> _ready() async {
    try {
      // Bounded: the wake dialog can't be closed meanwhile
      await UniversalBle.requestPermissions().timeout(
        const Duration(seconds: 60),
      );
    } catch (_) {
      throw const NotSignalledException(
        'Allow Bluetooth access in system settings. Android 11 and earlier also require location access.',
      );
    }
    final state = await UniversalBle.getBluetoothAvailabilityState().timeout(
      _timeout,
    );
    if (state == AvailabilityState.unauthorized) {
      throw const NotSignalledException(
        'Allow Bluetooth access in system settings.',
      );
    }
    if (state != AvailabilityState.poweredOn) {
      throw const NotSignalledException('Turn on Bluetooth and try again.');
    }
  }

  /// The radio that stays on advertises every 1.5 s, but phones miss some.
  static const _findTime = Duration(seconds: 15);

  /// Without a word for this long a radio is most likely out of range: enough
  /// when something else can wake the frame.
  static const quickTime = Duration(seconds: 4);

  static Future<void> _scan(
    void Function(BleDevice) onFound,
    Future<void> Function() until,
  ) async {
    await _ready();
    final sub = UniversalBle.scanStream.listen((device) {
      if (device.connectable != false) onFound(device);
    }, onError: (Object _) {});
    try {
      await UniversalBle.startScan().timeout(_timeout);
      await until();
    } finally {
      await sub.cancel();
      await UniversalBle.stopScan().timeout(_timeout);
    }
  }

  /// Whether a scan can start without asking the owner for permission.
  static Future<bool> allowed() async {
    try {
      return await UniversalBle.hasPermissions();
    } catch (_) {
      return false;
    }
  }

  /// Reports the built-in radios of frames that are set up, asleep or not, by
  /// their name and this phone's ID, until [cancelled]. Calls [onQuiet] once it
  /// has listened for [quickTime], when those not heard are out of range.
  static Future<void> findFrames(
    void Function(String name, String id) onFound, {
    required Future<void> cancelled,
    void Function()? onQuiet,
  }) => _scan(
    (device) {
      final name = device.rawName ?? '';
      if (setupSsidOfRadio(name) == null ||
          device.services.contains(BluetoothSetup.service)) {
        return;
      }
      onFound(name, device.deviceId);
    },
    () async {
      final timer = Timer(quickTime, () => onQuiet?.call());
      await cancelled.timeout(_findTime, onTimeout: () {});
      timer.cancel();
    },
  );

  static Future<List<BleDevice>> scan() async {
    final found = <String, BleDevice>{};
    await _scan(
      (device) => found[device.deviceId] = device,
      () => Future<void>.delayed(const Duration(seconds: 5)),
    );
    return found.values.toList()
      ..sort((a, b) => (b.rssi ?? -128).compareTo(a.rssi ?? -128));
  }

  /// This phone's ID for the radio called [name] (see [isRadioName]), or null
  /// if it isn't in range. Ends as soon as it is seen, or on [cancelled]. A
  /// [quick] search gives up after [quickTime].
  static Future<String?> find(
    String name, {
    required Future<void> cancelled,
    bool quick = false,
  }) async {
    final seen = Completer<String?>();
    String? id;
    await _scan(
      (device) {
        // rawName is the advertised name, before the one iOS caches. The
        // frame's own setup service shares it but can't wake the frame.
        if (seen.isCompleted ||
            !isRadioName(device.rawName ?? '', name) ||
            device.services.contains(BluetoothSetup.service)) {
          return;
        }
        seen.complete(device.deviceId);
      },
      () async => id = await Future.any([
        seen.future,
        cancelled.then((_) => null),
      ]).timeout(quick ? quickTime : _findTime, onTimeout: () => null),
    );
    return id;
  }

  /// A [quick] one gives up connecting after [quickTime].
  static Future<void> wake(
    String id, {
    WakeMode mode = WakeMode.pulse,
    bool quick = false,
  }) async {
    await _ready();
    var connected = false;
    try {
      try {
        await UniversalBle.connect(id, timeout: quick ? quickTime : _timeout);
        connected = true;
      } on TimeoutException {
        throw const OutOfRangeException(
          'Could not reach the frame. Move closer and try again.',
        );
      } catch (_) {
        throw const WrongRadioException(
          'Bluetooth failed. Check your permissions and move closer to the '
          'frame.',
        );
      }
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
      throw const WrongRadioException(
        'This Bluetooth device cannot wake the frame. Pick another one.',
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
      if (mode == WakeMode.link && connected && !disconnected) {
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
