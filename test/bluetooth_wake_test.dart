import 'dart:async';

import 'package:esp32_photoframe_app/models/bluetooth_wake.dart';
import 'package:esp32_photoframe_app/models/config.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/screens/devices_screen.dart';
import 'package:esp32_photoframe_app/services/bluetooth_wake.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_ble/universal_ble.dart';

import 'support/fake_discovery.dart';
import 'support/fake_frame.dart';
import 'support/harness.dart';

const _mac = 'AA:BB:CC:DD:EE:FF';
const _uuid = 'f288f69c-11d3-43cb-82c3-1fa55e8ddb22';
const _wake = BluetoothWakeConfig([6, 7], true, 6, _mac);

class _FakeBle extends UniversalBlePlatform {
  final calls = <String>[];
  bool permission = true;
  bool losePress = false;
  bool hangPress = false;
  int releaseErrors = 0;
  var properties = [CharacteristicProperty.write];

  @override
  Future<void> requestPermissions({
    bool withAndroidFineLocation = false,
  }) async {
    calls.add('permissions');
    if (!permission) throw Exception('denied');
  }

  @override
  Future<AvailabilityState> getBluetoothAvailabilityState() async =>
      AvailabilityState.poweredOn;

  @override
  Future<void> startScan({
    ScanFilter? scanFilter,
    PlatformConfig? platformConfig,
  }) async {
    calls.add('scan');
    updateScanResult(BleDevice(deviceId: _uuid, name: 'My module'));
    updateScanResult(BleDevice(deviceId: _uuid, name: 'My module'));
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
    updateConnection(deviceId, true);
  }

  @override
  Future<BleConnectionState> getConnectionState(String deviceId) async =>
      BleConnectionState.connected;

  @override
  Future<void> disconnect(String deviceId) async {
    calls.add('disconnect');
    updateConnection(deviceId, false);
  }

  @override
  Future<List<BleService>> discoverServices(
    String deviceId,
    bool withDescriptors, {
    DiscoverServicesPlatformConfig? platformConfig,
  }) async => [
    BleService('1111', [
      BleCharacteristic('f001', [CharacteristicProperty.write], []),
    ]),
    BleService('f000', [BleCharacteristic('f001', properties, [])]),
  ];

  @override
  Future<void> writeValue(
    String deviceId,
    String service,
    String characteristic,
    Uint8List value,
    BleOutputProperty bleOutputProperty,
  ) async {
    expect(service, '0000f000-0000-1000-8000-00805f9b34fb');
    expect(characteristic, '0000f001-0000-1000-8000-00805f9b34fb');
    calls.add('${bleOutputProperty.name} ${value.single}');
    if (value.single == 1 && hangPress) return Completer<void>().future;
    if ((value.single == 1 && losePress) ||
        (value.single == 0 && releaseErrors-- > 0)) {
      throw Exception('write failed');
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DelayedFrame extends FakeFrame {
  _DelayedFrame(this.path)
    : super(
        config: {
          'bt_wake_pins': [6],
          ..._wake.toPatch(),
        },
      );
  final String path;
  final pending = Completer<void>();
  bool delayed = false;

  @override
  Future<http.Response> handle(http.Request request) async {
    final reply = await super.handle(request);
    if (!delayed && request.url.path == path) {
      delayed = true;
      await pending.future;
    }
    return reply;
  }
}

void main() {
  late _FakeBle ble;

  setUp(() {
    resetStorage();
    UniversalBle.setInstance(ble = _FakeBle());
  });

  test('missing or invalid capability disables the feature', () {
    expect(DeviceConfig.fromJson({}).bluetoothWake, isNull);
    for (final pins in [
      [],
      [-1],
      ['6'],
      false,
    ]) {
      expect(
        DeviceConfig.fromJson({'bt_wake_pins': pins}).bluetoothWake,
        isNull,
      );
    }
    final cfg = DeviceConfig.fromJson({
      'bt_wake_pins': [6, 7],
      'bt_wake_enabled': true,
      'bt_wake_gpio': 9,
    }).bluetoothWake!;
    expect(cfg.enabled, isFalse);
    expect(cfg.gpio, 6);
    for (final mac in ['00:00:00:00:00:00', 'FF:FF:FF:FF:FF:FF', 'abcdef']) {
      expect(BluetoothWakeConfig.validMac(mac), isFalse);
    }
  });

  test(
    'phone associations are per frame, including shared hotspot addresses',
    () async {
      const one = Device(host: kHotspotHost, name: 'one', hotspotSsid: 'One');
      const two = Device(host: kHotspotHost, name: 'two', hotspotSsid: 'Two');
      final prefs = await SharedPreferences.getInstance();
      WakeTarget? saved(Device d) => SavedDevices.wakeTarget(prefs, d);
      await SavedDevices.cacheWakeConfig(one, '1', _wake);
      await SavedDevices.cacheWakeConfig(two, '2', _wake);
      await SavedDevices.rememberModule(one, saved(one)!, _uuid);
      await SavedDevices.cacheWakeConfig(one, '1', _wake);
      expect(saved(one)!.localId, _uuid);
      expect(saved(two)!.localId, isEmpty);
      await SavedDevices.cacheWakeConfig(one, '3', _wake);
      expect(saved(one)!.localId, isEmpty);
      await SavedDevices.rememberModule(one, saved(one)!, _uuid);
      await SavedDevices.cacheWakeConfig(
        one,
        '3',
        const BluetoothWakeConfig([6], true, 6, ''),
      );
      expect(saved(one)!.localId, isEmpty);
      await SavedDevices.cacheWakeConfig(one, '3', null);
      expect(saved(one), isNull);
      await SavedDevices.removeDevice(two);
      expect(saved(two), isNull);
    },
  );

  test('a confirmed disable survives a failed settings readback', () async {
    final frame = FakeFrame(
      config: {
        'bt_wake_pins': [6],
        ..._wake.toPatch(),
      },
    );
    final provider = await connectedProvider(frame);
    addTearDown(provider.dispose);
    final prefs = await SharedPreferences.getInstance();
    expect(SavedDevices.wakeTarget(prefs, frameDevice), isNotNull);
    frame.failures['GET /api/config'] = 500;
    await provider.updateConfig({'bt_wake_enabled': false});
    expect(SavedDevices.wakeTarget(prefs, frameDevice), isNull);
  });

  test(
    'a replacement at a reused host forgets the old module before config loads',
    () async {
      final frame = FakeFrame(
        config: {
          'bt_wake_pins': [6],
          ..._wake.toPatch(),
        },
      );
      final provider = await connectedProvider(frame);
      addTearDown(provider.dispose);
      final prefs = await SharedPreferences.getInstance();
      expect(SavedDevices.wakeTarget(prefs, frameDevice), isNotNull);
      provider.disconnect();
      frame.systemInfo['device_id'] = 'another-frame';
      frame.failures['GET /api/config'] = 500;
      await provider.connectToDevice(frameDevice);
      expect(SavedDevices.wakeTarget(prefs, frameDevice), isNull);
    },
  );

  test('a failed palette read cannot mask disabled wake', () async {
    final frame = FakeFrame(
      config: {
        'bt_wake_pins': [6],
        ..._wake.toPatch(),
      },
    );
    final provider = await connectedProvider(frame);
    addTearDown(provider.dispose);
    final prefs = await SharedPreferences.getInstance();
    expect(SavedDevices.wakeTarget(prefs, frameDevice), isNotNull);
    provider.disconnect();
    frame.config['bt_wake_enabled'] = false;
    frame.failures['GET /api/settings/palette'] = 500;
    await provider.connectToDevice(frameDevice);
    await settle();
    expect(SavedDevices.wakeTarget(prefs, frameDevice), isNull);
  });

  for (final path in ['/api/settings/palette', '/api/config']) {
    test(
      'a background read delayed on $path cannot replace a later config',
      () async {
        final frame = _DelayedFrame(path);
        final provider = await connectedProvider(frame);
        addTearDown(provider.dispose);
        expect(frame.delayed, isTrue);
        frame.config['bt_wake_enabled'] = false;
        await provider.refreshConfig();
        frame.pending.complete();
        await settle();
        final prefs = await SharedPreferences.getInstance();
        expect(SavedDevices.wakeTarget(prefs, frameDevice), isNull);
        expect(provider.config!.bluetoothWake!.enabled, isFalse);
      },
    );
  }

  test(
    'a delayed password check cannot restore a replaced wake target',
    () async {
      final frame = _DelayedFrame('/api/config')..delayed = true;
      final provider = await connectedProvider(frame);
      addTearDown(provider.dispose);
      frame.delayed = false;
      await provider.setPassword('updated');
      await settle();
      expect(frame.delayed, isTrue);
      frame.config['bt_wake_enabled'] = false;
      await provider.refreshConfig();
      frame.failures['GET /api/config'] = 500;
      frame.pending.complete();
      await settle();
      final prefs = await SharedPreferences.getInstance();
      expect(SavedDevices.wakeTarget(prefs, frameDevice), isNull);
      expect(provider.config!.bluetoothWake!.enabled, isFalse);
    },
  );

  for (final action in ['refreshAll', 'refreshConfig', 'updateConfig']) {
    test(
      'a different hotspot cannot replace the saved module on $action',
      () async {
        const device = Device(
          name: 'Booth',
          host: kHotspotHost,
          hotspotSsid: 'PhotoFrame - 15790',
          hotspotPassword: 'password',
        );
        final frame = FakeFrame(
          config: {
            'bt_wake_pins': [6],
            ..._wake.toPatch(),
          },
        );
        frame.systemInfo['device_id'] = '907069115790';
        final provider = await connectedProvider(frame, device: device);
        addTearDown(provider.dispose);
        final prefs = await SharedPreferences.getInstance();
        final saved = SavedDevices.wakeTarget(prefs, device);
        expect(saved?.mac, _mac);
        frame.systemInfo['device_id'] = '907069100001';
        frame.config['bt_wake_mac'] = '11:22:33:44:55:66';
        switch (action) {
          case 'refreshAll':
            await provider.refreshAll();
          case 'refreshConfig':
            await provider.refreshConfig();
          case 'updateConfig':
            await provider.updateConfig({'bt_wake_enabled': false});
        }
        expect(frame.patches, isEmpty);
        expect(provider.systemInfo!.deviceId, '907069115790');
        expect(SavedDevices.wakeTarget(prefs, device), saved);
        expect(provider.config!.bluetoothWake!.mac, _mac);
      },
    );
  }

  testWidgets('release follows the press by 100 milliseconds', (tester) async {
    final writes = <int>[];
    final done = BluetoothWake.pulse((value) async => writes.add(value));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 99));
    expect(writes, [1]);
    await tester.pump(const Duration(milliseconds: 1));
    await done;
    expect(writes, [1, 0]);
  });

  test('denied permissions never reach the module', () async {
    ble.permission = false;
    await expectLater(BluetoothWake.wake(_mac), throwsA(isA<WakeException>()));
    expect(ble.calls, ['permissions']);
  });

  test('no write to the wrong characteristic or a read-only output', () async {
    ble.properties = [CharacteristicProperty.read];
    await expectLater(BluetoothWake.wake(_mac), throwsA(isA<WakeException>()));
    expect(ble.calls, ['permissions', 'connect $_mac', 'disconnect']);
  });

  test(
    'releases after a lost press acknowledgement and retries a failed release',
    () async {
      ble.losePress = true;
      ble.releaseErrors = 1;
      await expectLater(BluetoothWake.wake(_mac), throwsException);
      expect(ble.calls.skip(2), [
        'withResponse 1',
        'withResponse 0',
        'withResponse 0',
        'disconnect',
      ]);
    },
  );

  test(
    'times out a missing press acknowledgement and still releases',
    () async {
      ble.hangPress = true;
      await expectLater(BluetoothWake.wake(_mac), throwsA(anything));
      expect(ble.calls.skip(2), [
        'withResponse 1',
        'withResponse 0',
        'disconnect',
      ]);
    },
  );

  test('reports release failure for write-only modules', () async {
    ble.properties = [CharacteristicProperty.writeWithoutResponse];
    ble.releaseErrors = 2;
    await expectLater(BluetoothWake.wake(_mac), throwsA(isA<WakeException>()));
    expect(ble.calls.skip(2), [
      'withoutResponse 1',
      'withoutResponse 0',
      'withoutResponse 0',
      'disconnect',
    ]);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('explicit offline wake on ${platform.name}', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final frame = FakeFrame(
        config: {
          'bt_wake_pins': [6],
          ..._wake.toPatch(),
        },
      );
      final provider = await connectedProvider(frame);
      await SavedDevices.addDevice(frameDevice);
      provider.disconnect();
      frame.unreachable = true;
      await pumpScreen(
        tester,
        provider,
        DevicesScreen(createDiscovery: () => FakeDiscovery()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Wake via Bluetooth'));
      await tester.pumpAndSettle();
      expect(ble.calls, isEmpty);
      final ios = platform == TargetPlatform.iOS;
      if (ios) {
        expect(find.textContaining(_mac), findsNothing);
        await tester.tap(find.text('Scan nearby'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 5));
        // Let the platform stream finish cancelling outside the fake clock.
        await tester.runAsync(() async {});
        await tester.pump();
        expect(ble.calls, ['permissions', 'scan', 'stop']);
        await tester.pumpAndSettle();
        await tester.tap(find.text('My module'));
        await tester.pumpAndSettle();
        expect(ble.calls.last, 'stop');
      }
      final id = ios ? _uuid : _mac;
      expect(find.text('Module: $id'), findsOneWidget);
      await tester.tap(find.text('Wake'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(
        ble.calls,
        containsAllInOrder([
          'connect $id',
          'withResponse 1',
          'withResponse 0',
          'disconnect',
        ]),
      );
      expect(find.textContaining('Wake pulse sent'), findsOneWidget);
      expect(provider.device, isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(SavedDevices.wakeTarget(prefs, frameDevice)!.localId, id);
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
