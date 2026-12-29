import 'dart:async';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/models/bluetooth_wake.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/services/api_client.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_frame.dart';
import 'support/harness.dart';

class _SlowHotspotWifi extends FakeHotspotWifi {
  Future<void>? gate;

  /// The hotspot the phone was left on
  String? on;

  @override
  Future<bool> join(String ssid, String password) async {
    final joined = await super.join(ssid, password);
    await gate;
    on = ssid;
    return joined;
  }

  @override
  Future<void> leave(String? ssid) async {
    await super.leave(ssid);
    if (on == ssid) on = null;
  }
}

void main() {
  late FakeFrame frame;
  late int wakes;

  setUp(() {
    resetStorage();
    frame = FakeFrame(password: 'pw')..systemInfo.addAll(fakeRadioInfo);
    wakes = 0;
  });

  /// Connected with every start-up request done. Waking works unless [woken]
  /// says otherwise.
  Future<DeviceProvider> connect({
    FutureOr<bool> Function()? woken,
    Device device = const Device(name: 'Study', host: 'frame', password: 'pw'),
  }) async {
    final provider = await connectedProvider(frame, device: device);
    provider.wakePrompt =
        ({
          required device,
          required target,
          required isReachable,
          required onWoken,
        }) async {
          wakes++;
          if (woken != null) return woken();
          frame.unreachable = false;
          return true;
        };
    addTearDown(provider.dispose);
    return provider;
  }

  final image = Uint8List.fromList([1, 2, 3]);
  final actions = <String, Future<void> Function(ApiClient)>{
    'POST /api/display-image': (api) => api.displayImage(image, 'a.epdgz'),
    'POST /api/upload': (api) => api.uploadImage('Trips', image, 'a.epdgz'),
    'POST /api/display': (api) => api.displayByPath('Default/b.epdgz'),
    'POST /api/rotate': (api) => api.rotate(),
    'POST /api/delete': (api) => api.deleteImage('Default/a.epdgz'),
    'POST /api/move': (api) => api.moveImage('Default/a.epdgz', 'Trips'),
    'POST /api/albums': (api) => api.createAlbum('New'),
    'DELETE /api/albums': (api) => api.deleteAlbum('Trips'),
    'PUT /api/albums/enabled': (api) => api.setAlbumEnabled('Trips', false),
    'GET /api/images': (api) => api.getImages('Trips', wake: true),
    'PATCH /api/config': (api) => api.updateConfig({'timezone': 'UTC1'}),
    'POST /api/config': (api) => api.setRawConfig({'timezone': 'UTC1'}),
    'GET /api/config': (api) => api.getRawConfig(),
    'GET /api/wifi/scan': (api) => api.scanWifi(),
    'POST /api/wifi/mode': (api) => api.setWifiMode('hotspot'),
    'PUT /api/ota/channel': (api) => api.setOtaChannel('dev'),
    'POST /api/ota/check': (api) => api.checkOtaUpdate(),
    'POST /api/ota/update': (api) => api.startOtaUpdate(),
    'POST /api/factory-reset': (api) => api.factoryReset(),
  };

  actions.forEach((route, action) {
    final [method, path] = route.split(' ');

    test('$route wakes a sleeping frame once, then runs', () async {
      final provider = await connect();
      frame.unreachable = true;
      frame.requests.clear();
      await action(provider.apiClient!);
      expect(wakes, 1);
      // The one that could not connect, and the one after the wake
      expect(frame.requestsTo(method, path), hasLength(2));
    });

    test('$route goes straight to a frame that is awake', () async {
      final provider = await connect();
      frame.requests.clear();
      await action(provider.apiClient!);
      expect(wakes, 0);
      expect(frame.requests, hasLength(1));
    });

    test('$route is not repeated when only its reply was lost', () async {
      final provider = await connect();
      frame.lostReplies.add(route);
      frame.requests.clear();
      await expectLater(action(provider.apiClient!), throwsException);
      expect(wakes, 0);
      expect(frame.requests, hasLength(1));
    });

    test('$route refused by the frame wakes nothing', () async {
      final provider = await connect();
      frame.failures[route] = 503;
      frame.requests.clear();
      await expectLater(
        action(provider.apiClient!),
        throwsA(isA<ApiException>()),
      );
      expect(wakes, 0);
      expect(frame.requests, hasLength(1));
    });
  });

  test('the image sent after a wake is the whole image', () async {
    final provider = await connect();
    frame.unreachable = true;
    await provider.apiClient!.displayImage(image, 'a.epdgz');
    expect(frame.uploads.single.part('image').bytes, image);
  });

  test('actions at the same time share one wake', () async {
    final answered = Completer<void>();
    final provider = await connect(
      woken: () async {
        await answered.future;
        frame.unreachable = false;
        return true;
      },
    );
    frame.unreachable = true;
    final both = Future.wait([
      provider.apiClient!.rotate(),
      provider.apiClient!.deleteImage('Default/a.epdgz'),
    ]);
    await settle();
    expect(wakes, 1);
    answered.complete();
    await both;
    expect(wakes, 1);
    expect(frame.albums['Default'], ['b.epdgz']);
  });

  test('giving up sends nothing, and the next action asks again', () async {
    final provider = await connect(woken: () => false);
    frame.unreachable = true;
    for (var i = 1; i <= 2; i++) {
      await expectLater(
        provider.apiClient!.displayImage(image, 'a.epdgz'),
        throwsA(isA<FrameAsleepException>()),
      );
      expect(wakes, i);
    }
    expect(frame.uploads, isEmpty);
  });

  test('a frame that falls asleep again is not woken in a loop', () async {
    final provider = await connect(woken: () => true);
    frame.unreachable = true;
    await expectLater(provider.apiClient!.rotate(), throwsException);
    expect(wakes, 1);
  });

  test('a frame without a radio fails as before', () async {
    frame.systemInfo.remove('bt_wake');
    final provider = await connect();
    frame.unreachable = true;
    frame.requests.clear();
    await expectLater(provider.apiClient!.rotate(), throwsException);
    expect(wakes, 0);
    expect(frame.requests, hasLength(1));
  });

  test('nothing is sent to another frame at the woken address', () async {
    final id = frame.systemInfo['device_id'];
    final provider = await connect();
    frame.systemInfo['device_id'] = '001122099999';
    frame.unreachable = true;
    await expectLater(
      provider.apiClient!.displayImage(image, 'a.epdgz'),
      throwsA(isA<FrameAsleepException>()),
    );
    // Nor when the user tries again, though something answers there
    await expectLater(
      provider.apiClient!.displayImage(image, 'a.epdgz'),
      throwsA(isA<FrameAsleepException>()),
    );
    expect(frame.uploads, isEmpty);
    frame.systemInfo['device_id'] = id;
    await provider.apiClient!.displayImage(image, 'a.epdgz');
    expect(frame.uploads, hasLength(1));
  });

  for (final disposed in [true, false]) {
    test('a change given up by ${disposed ? 'closing' : 'leaving'} the frame '
        'touches nothing', () async {
      final wake = Completer<bool>();
      final provider = await connect(woken: () => wake.future);
      frame.unreachable = true;
      final changes = [
        provider.updateConfig({'timezone': 'UTC1'}),
        provider.refreshConfig(wake: true),
        provider
            .setAlbumEnabled('Trips', false)
            .then<Object?>((_) => null, onError: (Object e) => e),
      ];
      await settle();
      expect(wakes, 1);
      frame.unreachable = false;
      if (disposed) {
        provider.disconnect();
      } else {
        await provider.connectToDevice(
          const Device(name: 'Hall', host: 'hall', password: 'pw'),
        );
        await settle();
      }
      var notified = 0;
      provider.addListener(() => notified++);
      wake.complete(true);
      final results = await Future.wait(changes);
      expect(results.first, isA<FrameAsleepException>());
      expect(provider.error, isNull);
      expect(notified, 0);
    });
  }

  for (final (answer, prepare) in <(String, void Function(FakeFrame))>[
    ('is another', (f) => f.systemInfo['device_id'] = '001122099999'),
    ('says nothing', (f) => f.lostReplies.add('GET /api/system-info')),
    ('refuses the password', (f) => f.password = 'changed'),
  ]) {
    test('the address goes back when who answers there $answer', () async {
      late DeviceProvider provider;
      provider = await connect(
        woken: () {
          frame.unreachable = false;
          provider.apiClient!.baseUrl = 'http://elsewhere';
          return true;
        },
      );
      final before = provider.apiClient!.baseUrl;
      prepare(frame);
      frame.unreachable = true;
      await expectLater(provider.apiClient!.rotate(), throwsException);
      expect(provider.apiClient!.baseUrl, before);
    });
  }

  for (final cancelled in [true, false]) {
    test(
      'a new address is ${cancelled ? 'dropped by cancelling' : 'used after'}'
      ' the wake',
      () async {
        final provider = await connect();
        final client = provider.apiClient!;
        final found = client.baseUrl;
        client.baseUrl = 'http://before';
        frame.unreachable = true;
        provider.wakePrompt =
            ({
              required device,
              required target,
              required isReachable,
              required onWoken,
            }) async {
              frame.unreachable = false;
              expect(await isReachable(), isTrue);
              expect(client.baseUrl, 'http://before');
              return !cancelled;
            };
        if (cancelled) {
          await expectLater(
            client.rotate(),
            throwsA(isA<FrameAsleepException>()),
          );
        } else {
          await client.rotate();
        }
        expect(client.baseUrl, cancelled ? 'http://before' : found);
      },
    );
  }

  test('a change read back after leaving the frame notifies nobody', () async {
    final provider = await connect();
    final (patch, readBack) = (Completer<void>(), Completer<void>());
    frame.gate = patch.future;
    final change = provider.updateConfig({'timezone': 'UTC1'});
    await settle();
    frame.gate = readBack.future;
    patch.complete();
    await settle();
    provider.disconnect();
    var notified = 0;
    provider.addListener(() => notified++);
    readBack.complete();
    expect(await change, isNull);
    expect(frame.config['timezone'], 'UTC1');
    expect(notified, 0);
  });

  test('nothing is sent while the woken frame cannot be told', () async {
    final provider = await connect();
    frame.unreachable = true;
    frame.lostReplies.add('GET /api/system-info');
    await expectLater(
      provider.apiClient!.displayImage(image, 'a.epdgz'),
      throwsA(isA<FrameAsleepException>()),
    );
    expect(frame.uploads, isEmpty);
    frame.lostReplies.clear();
    // Its password changed, or it is another frame: a 401 as any other
    frame
      ..unreachable = true
      ..password = 'changed';
    frame.requests.clear();
    await expectLater(
      provider.apiClient!.displayImage(image, 'a.epdgz'),
      throwsA(isA<ApiException>()),
    );
    // It has not said who it is since the last wake
    expect(frame.requestsTo('POST', '/api/display-image'), isEmpty);
  });

  test('a wake is not shared with the frame opened after it', () async {
    final first = Completer<bool>();
    final provider = await connect(
      woken: () {
        if (wakes == 1) return first.future;
        frame.unreachable = false;
        return true;
      },
    );
    frame.unreachable = true;
    final old = expectLater(
      provider.apiClient!.rotate(),
      throwsA(isA<FrameAsleepException>()),
    );
    await settle();
    frame.unreachable = false;
    await provider.connectToDevice(
      const Device(name: 'Hall', host: 'hall', password: 'pw'),
    );
    await settle();
    frame.unreachable = true;
    await provider.apiClient!.rotate();
    expect(wakes, 2);
    first.complete(true);
    await old;
  });

  for (final joining in [false, true]) {
    test('another frame opened while ${joining ? 'joining' : 'checking'} a '
        "hotspot leaves the phone off the old frame's", () async {
      const booth = Device(
        name: 'Booth',
        host: kHotspotHost,
        password: 'pw',
        hotspotSsid: 'PhotoFrame - DAFC8',
        hotspotPassword: 'password',
      );
      final wifi = _SlowHotspotWifi();
      final bindings = <bool>[];
      final provider = providerFor(
        frame,
        hotspotWifi: wifi,
        wifiBindings: bindings,
      );
      addTearDown(provider.dispose);
      await provider.connectToDevice(booth);
      await settle();
      final gate = Completer<void>();
      provider.wakePrompt =
          ({
            required device,
            required target,
            required isReachable,
            required onWoken,
          }) async {
            if (joining) {
              wifi.gate = gate.future;
            } else {
              frame.gate = gate.future;
            }
            return true;
          };
      frame.unreachable = true;
      final old = expectLater(
        provider.apiClient!.rotate(),
        throwsA(isA<FrameAsleepException>()),
      );
      await settle();
      wifi.calls.clear();
      frame
        ..gate = null
        ..unreachable = false;
      await provider.connectToDevice(
        const Device(name: 'Hall', host: 'hall', password: 'pw'),
      );
      if (!joining) frame.unreachable = true; // so the old probe fails
      gate.complete();
      await old;
      expect(wifi.calls, isNot(contains(startsWith('join'))));
      expect(wifi.on, isNull);
      expect(bindings.last, isFalse);
    });
  }

  test('polling and refreshes let a frame sleep', () {
    fakeAsync((async) {
      late DeviceProvider provider;
      connect().then((p) => provider = p);
      async.flushMicrotasks();
      frame.unreachable = true;
      async.elapse(const Duration(minutes: 20));
      provider.refreshAll();
      provider.refreshAlbums();
      provider.refreshConfig();
      provider.apiClient!.getOtaStatus().ignore();
      provider.apiClient!.getImages('Trips').ignore();
      async.elapse(const Duration(minutes: 1));
      expect(wakes, 0);
      expect(provider.asleep, isTrue);
      // It comes back by itself
      frame.unreachable = false;
      async.elapse(const Duration(seconds: 31));
      expect(provider.asleep, isFalse);
      provider.disconnect();
    });
  });

  test('a frame that fell asleep no longer shows as charging', () {
    fakeAsync((async) {
      frame.battery!['charging'] = true;
      late DeviceProvider provider;
      connect().then((p) => provider = p..refreshAll());
      async.flushMicrotasks();
      expect(provider.battery?.charging, isTrue);
      frame.unreachable = true;
      async.elapse(const Duration(minutes: 20));
      expect(provider.asleep, isTrue);
      expect(provider.battery?.charging, isFalse);
      expect(provider.battery?.level, 80);
      provider.disconnect();
    });
  });

  test('a password change waits for the wake, not for its timeout', () {
    fakeAsync((async) {
      late DeviceProvider provider;
      connect(
        woken: () async {
          await Future<void>.delayed(const Duration(seconds: 40));
          frame.unreachable = false;
          return true;
        },
      ).then((p) => provider = p);
      async.flushMicrotasks();
      frame.unreachable = true;
      Object? error;
      var done = false;
      provider
          .changeFramePassword('new')
          .then(
            (_) => done = true,
            onError: (Object e) {
              error = e;
            },
          );
      async.elapse(const Duration(seconds: 20));
      expect((done, error), (false, null));
      async.elapse(const Duration(seconds: 25));
      expect((done, error), (true, null));
      expect(frame.password, 'new');
      expect(provider.device!.password, 'new');
      provider.disconnect();
    });
  });

  test(
    'a password change is confirmed at the address the frame woke at',
    () async {
      late DeviceProvider provider;
      provider = await connect(
        woken: () {
          frame.unreachable = false;
          provider.apiClient!.baseUrl = 'http://moved';
          return true;
        },
      );
      frame.unreachable = true;
      frame.lostReplies.add('PATCH /api/config');
      frame.requests.clear();
      await provider.changeFramePassword('new').catchError((_) {});
      final asked = frame.requests.where(
        (r) =>
            r.headers['authorization'] == frameAuthHeaders('new').values.first,
      );
      expect(asked, isNotEmpty);
      expect(asked.first.url.host, 'moved');
    },
  );

  test('a password change that wakes nothing says it was not made', () async {
    final provider = await connect(woken: () => false);
    frame.unreachable = true;
    await expectLater(
      provider.changeFramePassword('new'),
      throwsA(
        isA<FramePasswordException>().having(
          (e) => e.message,
          'message',
          contains('was not changed'),
        ),
      ),
    );
    expect(provider.device!.password, 'pw');
    expect(frame.password, 'pw');
  });

  test('a skipped rotation is not taken for done', () async {
    final provider = await connect(woken: () => false);
    frame.unreachable = true;
    await expectLater(
      provider.rotateImage(),
      throwsA(isA<FrameAsleepException>()),
    );
  });

  group('the built-in radio', () {
    const device = Device(name: 'Study', host: 'frame', password: 'pw');

    Future<WakeTarget?> saved() async =>
        SavedDevices.wakeTarget(await SharedPreferences.getInstance(), device);

    test(
      'is saved from system info and outlives a config without it',
      () async {
        final provider = await connect();
        await provider.refreshConfig();
        expect(await saved(), (
          frameId: '0011220dafc8',
          mac: fakeRadioMac,
          localId: '',
          mode: WakeMode.pulse,
          name: 'Frame DAFC8',
        ));
      },
    );

    void report(Map<String, Object?> wake) =>
        frame.systemInfo['bt_wake'] = wake;

    test('wakes the way system info says, or not at all', () async {
      report({'mode': 'link', 'mac': fakeRadioMac});
      final provider = await connect();
      expect((await saved())!.mode, WakeMode.link);
      report({'mode': 'future', 'mac': fakeRadioMac});
      await provider.refreshConfig();
      expect(await saved(), isNull);
    });

    test('is not taken from the config', () async {
      // Answers without bt_wake, whatever the config says
      frame.systemInfo['bt_wake'] = null;
      frame.config.addAll({
        'bt_wake_enabled': true,
        'bt_wake_pins': [3],
        'bt_wake_gpio': 3,
        'bt_wake_mode': 'pulse',
        'bt_wake_mac': fakeRadioMac,
      });
      final provider = await connect();
      await provider.refreshConfig();
      expect(provider.config!.bluetoothWake!.enabled, isTrue);
      expect(await saved(), isNull);
    });

    test('keeps what a later reply leaves out', () async {
      final provider = await connect();
      await SavedDevices.rememberModule(device, (await saved())!, 'uuid');
      final before = await saved();
      report({'mode': 'pulse'});
      await provider.refreshAll();
      expect(before!.localId, 'uuid');
      expect(before.name, 'Frame DAFC8');
      expect(await saved(), before);
      // An empty address is an answer
      report({'mode': 'pulse', 'mac': ''});
      await provider.refreshAll();
      expect((await saved())!.mac, isEmpty);
      expect((await saved())!.localId, isEmpty);
    });

    test('is forgotten once the frame no longer supports it', () async {
      final provider = await connect();
      frame.systemInfo.remove('bt_wake');
      await provider.refreshConfig();
      expect(await saved(), isNull);
      frame.unreachable = true;
      await expectLater(provider.apiClient!.rotate(), throwsException);
      expect(wakes, 0);
    });

    test('takes the ID setup knew it by, only on the same frame', () async {
      await SavedDevices.rememberSetupRadio('PhotoFrame - 99999', 'other');
      await SavedDevices.rememberSetupRadio('PhotoFrame - DAFC8', 'n32');
      final provider = await connect();
      expect((await saved())!.localId, 'n32');
      await provider.refreshAll();
      expect((await saved())!.localId, 'n32');
    });
  });

  group('a wired module', () {
    const device = Device(name: 'Study', host: 'frame', password: 'pw');
    const other = '11:22:33:44:55:66';

    Future<WakeTarget?> saved() async =>
        SavedDevices.wakeTarget(await SharedPreferences.getInstance(), device);

    setUp(() {
      frame.systemInfo.remove('bt_wake');
      frame.config.addAll({
        'bt_wake_enabled': false,
        'bt_wake_pins': [6],
        'bt_wake_gpio': 6,
        'bt_wake_mode': 'pulse',
        'bt_wake_mac': fakeRadioMac,
      });
    });

    test('follows the settings the app saves, through system info', () async {
      final provider = await connect();
      expect(await saved(), isNull);
      // Even when the settings can't be read back
      frame.failures['GET /api/config'] = 500;
      await provider.updateConfig({'bt_wake_enabled': true});
      expect((await saved())!.mac, fakeRadioMac);
      await provider.updateConfig({
        'bt_wake_mode': 'link',
        'bt_wake_mac': other,
      });
      expect(
        ((await saved())!.mac, (await saved())!.mode),
        (other, WakeMode.link),
      );
      await provider.updateConfig({'bt_wake_enabled': false});
      expect(await saved(), isNull);
    });
  });
}
