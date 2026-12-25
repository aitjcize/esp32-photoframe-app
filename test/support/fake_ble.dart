import 'dart:async';

import 'package:esp32_photoframe_app/services/bluetooth_setup.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_ble/universal_ble.dart';

/// The ID of the unnamed module [FakeBle] always has nearby.
const fakeModuleId = 'f288f69c-11d3-43cb-82c3-1fa55e8ddb22';

/// The phone's Bluetooth adapter, recorded in [calls].
class FakeBle extends UniversalBlePlatform {
  final calls = <String>[];
  bool permission = true;

  /// Permission was given in an earlier session, so a search starts by itself
  bool granted = false;
  bool on = true;

  /// Called when a radio takes the wake signal
  void Function(String id)? onPress;
  bool losePress = false;
  bool hangPress = false;
  int releaseErrors = 0;
  int discoveries = 0;
  bool stuck = false;
  String nearby = fakeModuleId;

  /// Radios in range that advertise a name, by their ID
  Map<String, String> named = {};

  /// Radios that advertise the frame's own setup service too
  Set<String> setup = {};

  /// IDs that no longer lead to a radio
  Set<String> gone = {};

  /// IDs of radios this phone knows but that are out of range
  Set<String> far = {};
  bool connected = false;
  var properties = [CharacteristicProperty.write];

  @override
  Future<bool> hasPermissions({bool withAndroidFineLocation = false}) async =>
      granted;

  @override
  Future<void> requestPermissions({
    bool withAndroidFineLocation = false,
  }) async {
    calls.add('permissions');
    if (!permission) throw Exception('denied');
  }

  @override
  Future<AvailabilityState> getBluetoothAvailabilityState() async =>
      on ? AvailabilityState.poweredOn : AvailabilityState.poweredOff;

  @override
  Future<void> startScan({
    ScanFilter? scanFilter,
    PlatformConfig? platformConfig,
  }) async {
    calls.add('scan');
    named.forEach((id, name) {
      if (far.contains(id)) return;
      updateScanResult(
        BleDevice(
          deviceId: id,
          name: name,
          services: [if (setup.contains(id)) BluetoothSetup.service],
        ),
      );
    });
    updateScanResult(BleDevice(deviceId: nearby, name: 'My module'));
    updateScanResult(BleDevice(deviceId: nearby, name: 'My module'));
  }

  @override
  Future<void> stopScan() async => calls.add('stop');

  @override
  Future<void> connect(
    String deviceId, {
    Duration? connectionTimeout,
    bool autoConnect = false,
    ConnectionPlatformConfig? platformConfig,
  }) async {
    calls.add('connect $deviceId');
    if (gone.contains(deviceId)) throw Exception('not found');
    if (far.contains(deviceId)) return Completer<void>().future;
    connected = true;
    updateConnection(deviceId, true);
  }

  @override
  Future<BleConnectionState> getConnectionState(String deviceId) async {
    if (gone.contains(deviceId)) throw Exception('not found');
    return connected
        ? BleConnectionState.connected
        : BleConnectionState.disconnected;
  }

  @override
  Future<void> disconnect(String deviceId) async {
    calls.add('disconnect');
    if (stuck) return;
    connected = false;
    updateConnection(deviceId, false);
  }

  @override
  Future<List<BleService>> discoverServices(
    String deviceId,
    bool withDescriptors, {
    DiscoverServicesPlatformConfig? platformConfig,
  }) async {
    discoveries++;
    if (setup.contains(deviceId)) {
      return [BleService(BluetoothSetup.service, [])];
    }
    return [
      BleService('1111', [
        BleCharacteristic('f001', [CharacteristicProperty.write], []),
      ]),
      BleService('f000', [BleCharacteristic('f001', properties, [])]),
    ];
  }

  @override
  Future<void> writeValue(
    String deviceId,
    String service,
    String characteristic,
    Uint8List value,
    BleOutputProperty bleOutputProperty,
  ) async {
    // expect() refuses to run while a test is in the middle of pump()
    expectSync(service, '0000f000-0000-1000-8000-00805f9b34fb');
    expectSync(characteristic, '0000f001-0000-1000-8000-00805f9b34fb');
    calls.add('${bleOutputProperty.name} ${value.single}');
    if (value.single == 1) onPress?.call(deviceId);
    if (value.single == 1 && hangPress) return Completer<void>().future;
    if ((value.single == 1 && losePress) ||
        (value.single == 0 && releaseErrors-- > 0)) {
      throw Exception('write failed');
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
