import 'dart:async';

import 'package:esp32_photoframe_app/models/bluetooth_wake.dart';
import 'package:esp32_photoframe_app/models/config.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/screens/devices_screen.dart';
import 'package:esp32_photoframe_app/services/api_client.dart';
import 'package:esp32_photoframe_app/services/wifi_binding.dart';
import 'package:esp32_photoframe_app/services/bluetooth_wake.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_ble/universal_ble.dart';

import 'support/fake_ble.dart';
import 'support/fake_discovery.dart';
import 'support/fake_frame.dart';
import 'support/harness.dart';

const _mac = 'AA:BB:CC:DD:EE:FF';
const _uuid = fakeModuleId;
const _wake = BluetoothWakeConfig([6, 7], true, 6, _mac);
const WakeRadio _radio = (mac: _mac, name: '', mode: WakeMode.pulse);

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

class _SleepsAfterPatch extends FakeFrame {
  _SleepsAfterPatch()
    : super(
        config: {
          'bt_wake_pins': [6],
          ..._wake.toPatch(),
          'bt_wake_mode': 'pulse',
        },
      );

  @override
  Future<http.Response> handle(http.Request request) async {
    final reply = await super.handle(request);
    if (request.method == 'PATCH') unreachable = true;
    return reply;
  }
}

void main() {
  late FakeBle ble;

  setUp(() {
    resetStorage();
    UniversalBle.setInstance(ble = FakeBle());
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

  test('only an absent mode defaults to pulse', () {
    final json = {
      'bt_wake_pins': [6],
      ..._wake.toPatch(),
    };
    final legacy = BluetoothWakeConfig.parse(json)!;
    expect(legacy.effectiveMode, WakeMode.pulse);
    expect(legacy.toPatch(), isNot(contains('bt_wake_mode')));
    for (final value in [null, '', 'future', 0, false]) {
      expect(
        BluetoothWakeConfig.parse({...json, 'bt_wake_mode': value}),
        isNull,
      );
    }
    for (final mode in WakeMode.values) {
      final config = BluetoothWakeConfig.parse({
        ...json,
        'bt_wake_mode': mode.name,
      })!;
      expect(config.mode, mode);
      expect(config.toPatch()['bt_wake_mode'], mode.name);
    }
  });

  test('old phone associations work until the wake mode changes', () async {
    final prefs = await SharedPreferences.getInstance();
    const key = 'bluetooth_wake:frame:80';
    await prefs.setStringList(key, ['a', _mac, _uuid]);
    WakeTarget? saved() => SavedDevices.wakeTarget(prefs, frameDevice);
    final original = saved()!;
    expect(original.mode, WakeMode.pulse);
    await SavedDevices.cacheWakeRadio(frameDevice, 'a', _radio);
    expect(saved(), original);
    await SavedDevices.cacheWakeRadio(frameDevice, 'a', (
      mac: _mac,
      name: '',
      mode: WakeMode.link,
    ));
    await SavedDevices.rememberModule(frameDevice, original, 'old');
    expect(saved()!.mode, WakeMode.link);
    expect(saved()!.localId, isEmpty);
    await SavedDevices.rememberModule(frameDevice, saved()!, _uuid);
    expect(saved()!.localId, _uuid);
    expect(saved()!.mode, WakeMode.link);
    await prefs.setStringList(key, ['a', _mac, _uuid, 'unsupported']);
    expect(saved(), isNull);
  });

  test('a radio heard fills in only what the frame has not told', () async {
    const hall = Device(name: 'Hall', host: 'hall', id: 'aabbccd1a2b3');
    final prefs = await SharedPreferences.getInstance();
    WakeTarget? saved() => SavedDevices.wakeTarget(prefs, hall);
    Future<WakeTarget?> hear() =>
        SavedDevices.learnWakeRadio(hall, name: 'Frame 1A2B3', localId: _uuid);
    // Removed while it was heard, it leaves nothing behind
    expect(await hear(), isNull);
    expect(saved(), isNull);
    await SavedDevices.addDevice(hall);
    expect(await hear(), saved());
    expect(
      (saved()!.frameId, saved()!.name, saved()!.localId),
      (hall.id, 'Frame 1A2B3', _uuid),
    );
    // Dropped after a change of its settings, until the frame tells the new one
    await SavedDevices.invalidateWakeTarget(hall, hall.id);
    expect(await hear(), isNull);
    expect(saved(), isNull);
    // A module wired to it
    await SavedDevices.checkWakeIdentity(hall, 'other');
    await SavedDevices.cacheWakeRadio(hall, hall.id, (
      mac: _mac,
      name: '',
      mode: WakeMode.link,
    ));
    final told = saved();
    expect(await hear(), told);
    expect(saved(), told);
  });

  test('an unknown reported mode drops a previously valid target', () async {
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
    frame.config['bt_wake_mode'] = 'future';
    await provider.refreshConfig();
    expect(SavedDevices.wakeTarget(prefs, frameDevice), isNull);
  });

  test(
    'a mode change invalidates the old target even if the frame sleeps',
    () async {
      final provider = await connectedProvider(_SleepsAfterPatch());
      addTearDown(provider.dispose);
      final prefs = await SharedPreferences.getInstance();
      expect(SavedDevices.wakeTarget(prefs, frameDevice)?.mode, WakeMode.pulse);
      await provider.updateConfig({'bt_wake_mode': 'link'});
      expect(SavedDevices.wakeTarget(prefs, frameDevice), isNull);
    },
  );

  test(
    'phone associations are per frame, including shared hotspot addresses',
    () async {
      const one = Device(host: kHotspotHost, name: 'one', hotspotSsid: 'One');
      const two = Device(host: kHotspotHost, name: 'two', hotspotSsid: 'Two');
      final prefs = await SharedPreferences.getInstance();
      WakeTarget? saved(Device d) => SavedDevices.wakeTarget(prefs, d);
      await SavedDevices.cacheWakeRadio(one, '1', _radio);
      await SavedDevices.cacheWakeRadio(two, '2', _radio);
      await SavedDevices.rememberModule(one, saved(one)!, _uuid);
      await SavedDevices.cacheWakeRadio(one, '1', _radio);
      expect(saved(one)!.localId, _uuid);
      expect(saved(two)!.localId, isEmpty);
      await SavedDevices.cacheWakeRadio(one, '3', _radio);
      expect(saved(one)!.localId, isEmpty);
      await SavedDevices.rememberModule(one, saved(one)!, _uuid);
      await SavedDevices.cacheWakeRadio(one, '3', (
        mac: '',
        name: '',
        mode: WakeMode.pulse,
      ));
      expect(saved(one)!.localId, isEmpty);
      await SavedDevices.cacheWakeRadio(one, '3', null);
      expect(saved(one), isNull);
      await SavedDevices.removeDevice(two);
      expect(saved(two), isNull);
    },
  );

  test(
    'LAN host reuse cannot route reads or writes to a replacement',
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
      expect(SavedDevices.wakeTarget(prefs, frameDevice)?.mac, _mac);
      frame.systemInfo['device_id'] = 'replacement';
      frame.config['bt_wake_mac'] = '11:22:33:44:55:66';
      await provider.refreshConfig();
      expect(provider.config!.bluetoothWake!.mac, _mac);
      expect(SavedDevices.wakeTarget(prefs, frameDevice), isNull);
      await provider.updateConfig({'bt_wake_enabled': false});
      expect(frame.patches, isEmpty);
    },
  );

  test(
    'changing the wake module or disabling it updates both LAN aliases',
    () async {
      const alias = Device(host: '192.168.1.22', name: 'same');
      final prefs = await SharedPreferences.getInstance();
      for (final device in [frameDevice, alias]) {
        await SavedDevices.cacheWakeRadio(device, 'frame-a', _radio);
      }
      await SavedDevices.rememberModule(
        alias,
        SavedDevices.wakeTarget(prefs, alias)!,
        _uuid,
      );
      const WakeRadio other = (
        mac: '11:22:33:44:55:66',
        name: '',
        mode: WakeMode.link,
      );
      await SavedDevices.cacheWakeRadio(frameDevice, 'frame-a', other);
      expect(SavedDevices.wakeTarget(prefs, alias)?.mode, WakeMode.link);
      expect(SavedDevices.wakeTarget(prefs, alias)?.localId, isEmpty);
      await SavedDevices.cacheWakeRadio(frameDevice, 'frame-a', null);
      expect(SavedDevices.wakeTarget(prefs, alias), isNull);
    },
  );

  test(
    'forgetting a shortcut preserves other aliases, resetting clears them',
    () async {
      const alias = Device(host: '192.168.1.22', name: 'same');
      final prefs = await SharedPreferences.getInstance();
      for (final device in [frameDevice, alias]) {
        await SavedDevices.cacheWakeRadio(device, 'frame-a', _radio);
      }
      await SavedDevices.removeDevice(alias);
      expect(SavedDevices.wakeTarget(prefs, frameDevice), isNotNull);
      await SavedDevices.cacheWakeRadio(alias, 'frame-a', _radio);
      await SavedDevices.clearWakeTarget(frameDevice);
      expect(SavedDevices.wakeTarget(prefs, alias), isNull);
    },
  );

  test(
    'a settings PATCH refreshes every saved alias after a module replacement',
    () async {
      const alias = Device(host: '192.168.1.22', name: 'alias');
      final frame = FakeFrame(
        config: {
          'bt_wake_pins': [6],
          ..._wake.toPatch(),
          'bt_wake_mode': 'pulse',
        },
      );
      final provider = await connectedProvider(frame);
      addTearDown(provider.dispose);
      final prefs = await SharedPreferences.getInstance();
      await SavedDevices.cacheWakeRadio(
        alias,
        provider.systemInfo!.deviceId,
        _radio,
      );
      await provider.updateConfig({
        'bt_wake_mode': 'link',
        'bt_wake_mac': '11:22:33:44:55:66',
      });
      for (final device in [alias, frameDevice]) {
        expect(SavedDevices.wakeTarget(prefs, device)?.mode, WakeMode.link);
        expect(
          SavedDevices.wakeTarget(prefs, device)?.mac,
          '11:22:33:44:55:66',
        );
      }
    },
  );

  test(
    'a different frame cannot move a wake association into hotspot mode',
    () async {
      final frame = FakeFrame(
        config: {
          'bt_wake_pins': [6],
          ..._wake.toPatch(),
        },
      );
      final provider = await connectedProvider(frame);
      addTearDown(provider.dispose);
      frame.systemInfo['device_id'] = 'replacement';
      await expectLater(provider.switchWifiMode('hotspot'), throwsStateError);
      expect(frame.requestsTo('POST', '/api/wifi/mode'), isEmpty);
    },
  );

  test(
    'a different frame without wake cannot erase valid aliases during initial refresh',
    () async {
      const alias = Device(host: '192.168.1.22', name: 'alias');
      final frame = _DelayedFrame('/api/config')
        ..config.removeWhere((k, _) => k.startsWith('bt_wake_'))
        ..systemInfo['bt_wake'] = {'mode': 'pulse', 'mac': _mac};
      final prefs = await SharedPreferences.getInstance();
      final id = frame.systemInfo['device_id'] as String;
      await SavedDevices.cacheWakeRadio(alias, id, _radio);
      final provider = await connectedProvider(frame);
      addTearDown(provider.dispose);
      expect(frame.delayed, isTrue);
      frame.systemInfo
        ..['device_id'] = 'replacement'
        ..remove('bt_wake');
      frame.pending.complete();
      await settle();
      expect(SavedDevices.wakeTarget(prefs, alias)?.mac, _mac);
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
      frame.config['bt_wake_enabled'] = false;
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

  test('a late reply is not taken for the frame being connected to', () async {
    final frame = _DelayedFrame('/api/config');
    final gate = Completer<void>();
    final provider = DeviceProvider(
      apiClientFactory: ({required baseUrl, required password}) =>
          ApiClient(baseUrl: baseUrl, password: password, client: frame.client),
      wifiBinding: WifiBinding((_) => gate.future),
      hotspotWifi: FakeHotspotWifi(),
    );
    addTearDown(provider.dispose);
    await provider.connectToDevice(frameDevice);
    await settle();
    expect(frame.delayed, isTrue);
    const booth = Device(
      name: 'Booth',
      host: kHotspotHost,
      hotspotSsid: 'PhotoFrame - BBBBB',
      hotspotPassword: 'password',
    );
    unawaited(provider.connectToDevice(booth).then((_) {}, onError: (_) {}));
    await settle();
    frame.pending.complete();
    await settle();
    final prefs = await SharedPreferences.getInstance();
    expect(SavedDevices.wakeTarget(prefs, booth), isNull);
    expect(provider.config, isNull);
    gate.complete();
    await settle();
  });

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

  test(
    'system info read before a save cannot bring back the old module',
    () async {
      final frame = _DelayedFrame('/api/system-info')..delayed = true;
      final provider = await connectedProvider(frame);
      addTearDown(provider.dispose);
      frame.delayed = false;
      final stale = provider.refreshAll();
      await settle();
      expect(frame.delayed, isTrue);
      await provider.updateConfig({'bt_wake_mac': '11:22:33:44:55:66'});
      frame.unreachable = true; // so nothing after it can put it right
      frame.pending.complete();
      await stale;
      final prefs = await SharedPreferences.getInstance();
      expect(
        SavedDevices.wakeTarget(prefs, frameDevice)!.mac,
        '11:22:33:44:55:66',
      );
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

  testWidgets('LINK holds 200 ms without service discovery or writes', (
    tester,
  ) async {
    final done = BluetoothWake.wake(_mac, mode: WakeMode.link);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 199));
    expect(ble.calls, ['permissions', 'connect $_mac']);
    await tester.pump(const Duration(milliseconds: 1));
    await done;
    expect(ble.calls, ['permissions', 'connect $_mac', 'disconnect']);
    expect(ble.discoveries, 0);
  });

  testWidgets('a stuck LINK reports a release failure', (tester) async {
    ble.stuck = true;
    final done = expectLater(
      BluetoothWake.wake(_mac, mode: WakeMode.link),
      throwsA(
        isA<WakeException>().having(
          (e) => e.message,
          'message',
          contains('disconnection'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(seconds: 3));
    await done;
    expect(ble.calls, ['permissions', 'connect $_mac', 'disconnect']);
  });

  for (final mode in WakeMode.values) {
    test(
      'an ID that leads nowhere is told apart in ${mode.name} mode',
      () async {
        ble.gone = {'old'};
        await expectLater(
          BluetoothWake.wake('old', mode: mode),
          throwsA(isA<WrongRadioException>()),
        );
      },
    );
  }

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

  test('how to wake a frame comes from its system info', () {
    WakeRadio? radio(Object? wake) =>
        SystemInfo.fromJson({'bt_wake': wake}).wakeRadio;
    const name = 'Frame DAFC8';
    expect(radio({'mode': 'pulse', 'mac': _mac.toLowerCase(), 'name': name}), (
      mac: _mac,
      name: name,
      mode: WakeMode.pulse,
    ));
    // Not read this time is not the same as none entered
    expect(radio({}), (mac: null, name: '', mode: WakeMode.pulse));
    expect(radio({'mac': ''})!.mac, '');
    expect(radio({'mac': 'nonsense'})!.mac, isNull);
    expect(radio({'mode': 'link'})!.mode, WakeMode.link);
    for (final wake in [
      {'mode': 'future'},
      {'mode': null},
      null,
      true,
      <Object>[],
    ]) {
      expect(radio(wake), isNull, reason: '$wake');
    }
    expect(SystemInfo.fromJson({'bt_wake_mac': _mac}).wakeRadio, isNull);
  });

  test('the wake settings of a built-in radio', () {
    // Without pins there is nothing to configure
    const wired = {
      'bt_wake_builtin': true,
      'bt_wake_enabled': true,
      'bt_wake_mode': 'pulse',
      'bt_wake_mac': _mac,
      'bt_wake_pins': [3],
      'bt_wake_gpio': 3,
    };
    final config = BluetoothWakeConfig.parse(wired)!;
    expect(config.builtin, isTrue);
    // How it wakes is the hardware's: not sent back
    expect(config.toPatch(), isNot(contains('bt_wake_mode')));
    expect(
      BluetoothWakeConfig.parse({...wired}..remove('bt_wake_mode'))!.enabled,
      isTrue,
    );
    expect(
      BluetoothWakeConfig.parse({...wired}..remove('bt_wake_pins')),
      isNull,
    );
  });

  test('a radio name matches exactly, in setup too', () {
    const name = 'Frame DAFC8';
    expect(isRadioName(name, name), isTrue);
    expect(isRadioName('PF-DAFC8', name), isTrue);
    for (final other in ['PF-DAFC9', 'Frame DAFC', 'PhotoFrame', '']) {
      expect(isRadioName(other, name), isFalse, reason: other);
    }
    expect(isRadioName('', ''), isFalse);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final mode in WakeMode.values) {
      testWidgets('tapping a sleeping frame on ${platform.name} wakes it by '
          '${mode.name} and opens it', (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final row = await _sleeping(tester, mode: mode);
        expect(find.byIcon(Icons.bluetooth), findsOneWidget);
        expect(find.textContaining('tap to wake'), findsOneWidget);
        row.discovery.reachable = [false, false, true];
        await tester.tap(find.text(frameDevice.name));
        await tester.pump();
        await tester.pump();
        final ios = platform == TargetPlatform.iOS;
        final id = ios ? _uuid : _mac;
        if (ios) {
          expect(ble.calls, isEmpty);
          expect(find.textContaining(_mac), findsNothing);
          await tester.tap(find.text('Scan nearby'));
          await tester.pump();
          await tester.pump(const Duration(seconds: 5));
          // Let the platform stream finish cancelling outside the fake clock.
          await tester.runAsync(() async {});
          await tester.pumpAndSettle();
          expect(ble.calls, ['permissions', 'scan', 'stop']);
          await tester.tap(find.text('My module'));
          await tester.pumpAndSettle();
          expect(ble.calls.last, 'stop');
          await tester.tap(find.text('Wake'));
          await tester.pump();
        }
        row.frame.unreachable = false;
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump();
        expect(find.text('Waiting for it to start…'), findsOneWidget);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(ble.calls.skipWhile((call) => !call.startsWith('connect')), [
          'connect $id',
          if (mode == WakeMode.pulse) ...['withResponse 1', 'withResponse 0'],
          'disconnect',
        ]);
        expect(find.text(routeMarker('/frame')), findsOneWidget);
        expect(row.provider.isConnected, isTrue);
        final prefs = await SharedPreferences.getInstance();
        final saved = SavedDevices.wakeTarget(prefs, frameDevice)!;
        expect(saved.localId, ios ? _uuid : isEmpty);
        expect(saved.mode, mode);
        debugDefaultTargetPlatformOverride = null;
      });
    }
  }

  group('a built-in radio on a phone that hides addresses', () {
    const name = 'Frame DAFC8';

    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    Future<WakeTarget> saved() async => SavedDevices.wakeTarget(
      await SharedPreferences.getInstance(),
      frameDevice,
    )!;

    Future<void> remember(String id) async =>
        SavedDevices.rememberModule(frameDevice, await saved(), id);

    /// Pumps until [done]; the scan's stream only cancels in real time.
    Future<void> until(WidgetTester tester, bool Function() done) async {
      for (var i = 0; i < 80 && !done(); i++) {
        await tester.runAsync(() async {});
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Scan nearby'), findsNothing);
      }
      expect(done(), isTrue, reason: 'timed out waiting');
    }

    Future<
      ({FakeFrame frame, FakeDiscovery discovery, DeviceProvider provider})
    >
    tap(WidgetTester tester, {String? remembered}) async {
      final row = await _sleeping(tester, radio: true);
      if (remembered != null) {
        await remember(remembered);
        // As the device list loads it
        await tester.pumpWidget(const SizedBox());
      }
      final opened = remembered == null
          ? row
          : await _sleeping(tester, radio: true);
      opened.discovery.reachable = [false];
      ble.onPress = (_) {
        opened.frame.unreachable = false;
        opened.discovery.reachable = [true];
      };
      ble.calls.clear();
      await tester.tap(find.text(frameDevice.name));
      await tester.pump();
      return opened;
    }

    bool inGallery() => find.text(routeMarker('/frame')).evaluate().isNotEmpty;

    for (final advertised in [name, 'PF-DAFC8']) {
      testWidgets('is found by its name, $advertised, among others', (
        tester,
      ) async {
        ble.named = {
          'other': 'Frame 12345',
          'other-setup': 'PF-12345',
          'own-setup': advertised,
          'mine': advertised,
        };
        ble.setup = {'own-setup'};
        await tap(tester);
        await until(tester, inGallery);
        expect(ble.calls, [
          'permissions',
          'scan',
          'stop',
          'permissions',
          'connect mine',
          'withResponse 1',
          'withResponse 0',
          'disconnect',
        ]);
        expect((await saved()).localId, 'mine');
        debugDefaultTargetPlatformOverride = null;
      });
    }

    testWidgets('is woken by its remembered ID without a scan', (tester) async {
      await tap(tester, remembered: 'mine');
      await until(tester, inGallery);
      expect(ble.calls, isNot(contains('scan')));
      expect(ble.calls, contains('connect mine'));
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('is looked for again when its remembered ID is stale', (
      tester,
    ) async {
      ble.gone = {'old'};
      ble.named = {'new': name};
      await tap(tester, remembered: 'old');
      await until(tester, inGallery);
      expect(ble.calls.where((c) => c.startsWith('connect') || c == 'scan'), [
        'connect old',
        'scan',
        'connect new',
      ]);
      expect((await saved()).localId, 'new');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('that is out of range can be tried again', (tester) async {
      ble.named = {'other': 'Frame 12345'};
      await tap(tester);
      await tester.pump();
      expect(find.text('Waking the frame…'), findsOneWidget);
      await until(
        tester,
        () => find.textContaining('Move closer').evaluate().isNotEmpty,
      );
      expect(ble.calls.where((c) => c.startsWith('connect')), isEmpty);
      ble.named['mine'] = name;
      await tester.pumpAndSettle();
      await tester.tap(find.text('Try again'));
      await until(tester, inGallery);
      expect(ble.calls, contains('connect mine'));
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('stops being looked for on Cancel, and is not woken', (
      tester,
    ) async {
      await tap(tester);
      await tester.pump();
      await tester.tap(find.text('Cancel'));
      await tester.runAsync(() async {});
      await tester.pumpAndSettle();
      await tester.runAsync(() async {});
      ble.named = {'mine': name};
      await tester.pump(const Duration(seconds: 1));
      expect(ble.calls, ['permissions', 'scan', 'stop']);
      expect(find.byType(DevicesScreen), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('without a reported name is picked from the list', (
      tester,
    ) async {
      final row = await _sleeping(tester, radio: true, named: false);
      row.discovery.reachable = [false];
      await tester.tap(find.text(frameDevice.name));
      await tester.pumpAndSettle();
      expect(find.text('Scan nearby'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  testWidgets('a frame that is awake after all opens without Bluetooth', (
    tester,
  ) async {
    final row = await _sleeping(tester);
    row.frame.unreachable = false;
    row.discovery.reachable = [true];
    await tester.tap(find.text(frameDevice.name));
    await tester.pumpAndSettle();
    expect(ble.calls, isEmpty);
    expect(find.text(routeMarker('/frame')), findsOneWidget);
  });

  testWidgets('typing the address of a sleeping frame wakes it too', (
    tester,
  ) async {
    final row = await _sleeping(tester);
    row.discovery.reachable = [false];
    ble.on = false;
    await tester.tap(find.text('Enter an address'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), frameDevice.host);
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(find.text('Turn on Bluetooth and try again.'), findsOneWidget);
  });

  testWidgets('a frame online is shown as such', (tester) async {
    await _sleeping(tester, online: true);
    expect(find.text('Online'), findsOneWidget);
    expect(find.textContaining('tap to wake'), findsNothing);
  });

  testWidgets('a failed wake says why and can be tried again', (tester) async {
    final row = await _sleeping(tester);
    ble.permission = false;
    row.discovery.reachable = [false];
    await tester.tap(find.text(frameDevice.name));
    await tester.pumpAndSettle();
    expect(find.textContaining('Allow Bluetooth access'), findsOneWidget);
    expect(ble.calls, ['permissions']);
    ble.permission = true;
    row.frame.unreachable = false;
    row.discovery.reachable = [true];
    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text(routeMarker('/frame')), findsOneWidget);
  });

  testWidgets('a frame that never comes online stops the wait and offers '
      'another radio', (tester) async {
    final row = await _sleeping(tester);
    row.discovery.reachable = [false];
    await tester.tap(find.text(frameDevice.name));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    for (var i = 0; i < 46; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pumpAndSettle();
    expect(find.textContaining('did not come online'), findsOneWidget);
    expect(find.text('Scan nearby'), findsOneWidget);
    // One wake per tap
    expect(ble.calls.where((c) => c.startsWith('connect')), hasLength(1));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(row.provider.device, isNull);
  });

  testWidgets('a second pick replaces the wrong radio it remembered', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final row = await _sleeping(tester);
    row.discovery.reachable = [false];
    await tester.tap(find.text(frameDevice.name));
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    for (final id in ['wrong', 'right']) {
      ble.nearby = id;
      await tester.tap(find.text('Scan nearby'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      await tester.runAsync(() async {});
      await tester.pumpAndSettle();
      await tester.tap(find.text('My module'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FilledButton));
      await tester.pump();
      for (var i = 0; i < 47; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pumpAndSettle();
      expect(SavedDevices.wakeTarget(prefs, frameDevice)!.localId, id);
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('one spinner stays up from the wake until the frame opens, '
      'through requests a starting frame misses', (tester) async {
    final row = await _sleeping(tester);
    row.discovery.reachable = [false, true];
    await tester.tap(find.text(frameDevice.name));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    // It answered the check, but not the first two requests
    for (var i = 0; i < 2; i++) {
      await tester.pump(const Duration(milliseconds: 900));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.text('Connecting…'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    }
    row.frame.unreachable = false;
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text(routeMarker('/frame')), findsOneWidget);
    expect(row.provider.isConnected, isTrue);
    expect(ble.calls.where((c) => c.startsWith('connect')), hasLength(1));
  });

  testWidgets('a woken frame that never answers can be tried again, without '
      'a second wake signal', (tester) async {
    final row = await _sleeping(tester);
    row.discovery.reachable = [false, true];
    await tester.tap(find.text(frameDevice.name));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pumpAndSettle();
    expect(find.textContaining('awake but did not answer'), findsOneWidget);
    expect(row.provider.device, isNull);
    row.frame.unreachable = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text(routeMarker('/frame')), findsOneWidget);
    expect(ble.calls.where((c) => c.startsWith('connect')), hasLength(1));
  });

  testWidgets('connecting to a woken frame can be cancelled', (tester) async {
    final row = await _sleeping(tester);
    row.discovery.reachable = [true];
    await tester.tap(find.text(frameDevice.name));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Connecting…'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    final sent = row.frame.requests.length;
    await tester.pump(const Duration(seconds: 40));
    expect(row.frame.requests, hasLength(sent));
    expect(find.byType(DevicesScreen), findsOneWidget);
    expect(row.provider.device, isNull);
  });

  testWidgets('an answer while the dialog closes neither closes the screen '
      'below nor wakes the frame', (tester) async {
    final row = await _sleeping(tester);
    final answer = Completer<void>();
    row.frame
      ..unreachable = false
      ..gate = answer.future;
    row.discovery.reachable = [true];
    await tester.tap(find.text(frameDevice.name));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Connecting…'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    answer.complete();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byType(DevicesScreen), findsOneWidget);
    expect(find.text(routeMarker('/frame')), findsNothing);
    expect(row.provider.device, isNull);
    expect(ble.calls, isEmpty);
  });

  testWidgets('a frame this phone cannot check is not signalled again before '
      'another try to connect', (tester) async {
    final row = await _sleeping(tester);
    row.discovery.reachable = [null];
    await tester.tap(find.text(frameDevice.name));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    for (var i = 0; i < 18; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pumpAndSettle();
    int wakes() => ble.calls.where((c) => c.startsWith('connect')).length;
    expect(find.textContaining('did not answer'), findsOneWidget);
    expect(wakes(), 1);
    await tester.tap(find.text('Try again'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pumpAndSettle();
    expect(find.textContaining('did not answer'), findsOneWidget);
    expect(wakes(), 1);
    // It may have gone back to sleep by now
    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(wakes(), 2);
    await tester.tap(find.text('Cancel'));
    await tester.pump(const Duration(seconds: 12));
    await tester.pumpAndSettle();
  });

  testWidgets('waiting for the frame can be cancelled', (tester) async {
    final row = await _sleeping(tester);
    row.discovery.reachable = [false];
    await tester.tap(find.text(frameDevice.name));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(DevicesScreen), findsOneWidget);
    expect(row.provider.device, isNull);
  });

  testWidgets('a frame this phone cannot check is opened after a fixed wait', (
    tester,
  ) async {
    final row = await _sleeping(tester);
    row.discovery.reachable = [null];
    row.frame.unreachable = false;
    await tester.tap(find.text(frameDevice.name));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Waiting for it to start…'), findsOneWidget);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pumpAndSettle();
    expect(find.text(routeMarker('/frame')), findsOneWidget);
  });
}

/// The devices screen with a saved frame that reported Bluetooth wake.
Future<({FakeFrame frame, FakeDiscovery discovery, DeviceProvider provider})>
_sleeping(
  WidgetTester tester, {
  WakeMode mode = WakeMode.pulse,
  bool online = false,
  bool radio = false,
  bool named = true,
}) async {
  final frame = FakeFrame(
    config: {
      if (!radio) ...{
        'bt_wake_pins': [6],
        ..._wake.toPatch(),
        if (mode == WakeMode.link) 'bt_wake_mode': mode.name,
      },
    },
  );
  if (radio) frame.systemInfo.addAll(fakeRadioInfo);
  if (!named) {
    frame.systemInfo['bt_wake'] = {'mac': fakeRadioMac};
  }
  final provider = await connectedProvider(frame);
  await SavedDevices.addDevice(frameDevice);
  provider.disconnect();
  frame.unreachable = !online;
  final discovery = FakeDiscovery(online: online ? {frameDevice.host} : null);
  await pumpScreen(
    tester,
    provider,
    DevicesScreen(createDiscovery: () => discovery),
  );
  await tester.pumpAndSettle();
  return (frame: frame, discovery: discovery, provider: provider);
}
