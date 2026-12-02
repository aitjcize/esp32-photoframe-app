import 'dart:async';
import 'dart:convert';

import 'package:esp32_photoframe_app/models/album.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/services/api_client.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_frame.dart';
import 'support/harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeFrame frame;
  late DeviceProvider provider;

  setUp(() {
    resetStorage();
    frame = FakeFrame();
  });

  group('connectToDevice', () {
    tearDown(() => provider.dispose());

    test('reads system info and is connected', () async {
      provider = providerFor(frame);
      final notified = <bool>[];
      provider.addListener(() => notified.add(provider.isConnected));
      final info = await provider.connectToDevice(frameDevice);
      expect(info.deviceName, 'Study');
      expect(provider.systemInfo, same(info));
      expect(provider.isConnected, isTrue);
      expect(provider.device, frameDevice);
      expect(provider.apiClient!.baseUrl, 'http://frame:80');
      // Not connected while the request is out, connected once answered.
      expect(notified, [false, true]);
    });

    test('the first settings refresh fills processing and palette', () async {
      frame.paletteSettings = {'black_y': 0.02, 'white_y': 0.6, 'gamma': 1.3};
      provider = await connectedProvider(frame);
      expect(provider.processingSettings!['toneMode'], 'contrast');
      expect(provider.grayBlackY, 0.02);
      expect(provider.grayWhiteY, 0.6);
      expect(provider.grayGamma, 1.3);
      expect(provider.config!.deviceName, 'Study');
    });

    test('a color panel reports no gray calibration', () async {
      frame.paletteSettings = {
        'grays': [
          [0, 0, 0],
        ],
      };
      provider = await connectedProvider(frame);
      expect(provider.grayBlackY, isNull);
      expect(provider.grayWhiteY, isNull);
      expect(provider.grayGamma, isNull);
    });

    test('an unreachable frame throws, and is offline after a retry', () {
      fakeAsync((async) {
        frame.unreachable = true;
        provider = providerFor(frame);
        Object? error;
        provider
            .connectToDevice(frameDevice)
            .then<void>(
              (_) {},
              onError: (Object e) {
                error = e;
              },
            );
        async.flushMicrotasks();
        expect(error, isA<http.ClientException>());
        expect(provider.deviceOffline, isFalse);
        expect(provider.isConnected, isFalse);

        // The first request is sent again at the keep-alive's pace.
        async.elapse(const Duration(seconds: 30));
        expect(frame.requestsTo('GET', '/api/system-info'), hasLength(2));
        expect(provider.deviceOffline, isTrue);

        // Back: the retry is answered and the frame is online again.
        frame.unreachable = false;
        async.elapse(const Duration(seconds: 30));
        expect(provider.deviceOffline, isFalse);
        expect(provider.isConnected, isTrue);
        provider.dispose();
        async.flushTimers(flushPeriodicTimers: false);
      });
      provider = providerFor(frame); // for tearDown
    });

    test('a frame that never answers times out after five seconds', () {
      fakeAsync((async) {
        provider = DeviceProvider(
          apiClientFactory: ({required baseUrl, required password}) =>
              ApiClient(baseUrl: baseUrl, client: _NeverClient()),
        );
        Object? error;
        provider
            .connectToDevice(frameDevice)
            .then<void>(
              (_) {},
              onError: (Object e) {
                error = e;
              },
            );
        async.elapse(const Duration(seconds: 4));
        expect(error, isNull);
        async.elapse(const Duration(seconds: 2));
        expect(error, isA<TimeoutException>());
        provider.dispose();
      });
      provider = providerFor(frame);
    });

    test('switching frames drops the config of the previous one', () async {
      provider = await connectedProvider(frame);
      expect(provider.config, isNotNull);
      final other = FakeFrame(deviceName: 'Hall');
      // Same factory, other frame: route by host.
      provider.dispose();
      provider = DeviceProvider(
        apiClientFactory: ({required baseUrl, required password}) => ApiClient(
          baseUrl: baseUrl,
          client: baseUrl.contains('hall') ? other.client : frame.client,
        ),
      );
      await provider.connectToDevice(frameDevice);
      await pumpEventQueue();
      expect(provider.config!.deviceName, 'Study');
      final pending = provider.connectToDevice(
        const Device(name: 'Hall', host: 'hall'),
      );
      expect(provider.config, isNull);
      expect((await pending).deviceName, 'Hall');
    });
  });

  group('keep-alive', () {
    test('two missed keep-alives call the frame offline, one answer clears '
        'it', () {
      fakeAsync((async) {
        provider = providerFor(frame);
        provider.connectToDevice(frameDevice).ignore();
        async.flushMicrotasks();
        expect(async.periodicTimerCount, 2);

        frame.unreachable = true;
        async.elapse(const Duration(seconds: 30));
        expect(provider.deviceOffline, isFalse); // one miss is not enough
        async.elapse(const Duration(seconds: 30));
        expect(provider.deviceOffline, isTrue);

        frame.unreachable = false;
        async.elapse(const Duration(seconds: 30));
        expect(provider.deviceOffline, isFalse);
        provider.dispose();
        expect(async.periodicTimerCount, 0);
      });
    });

    test('settings are refreshed every five minutes', () {
      fakeAsync((async) {
        provider = providerFor(frame);
        provider.connectToDevice(frameDevice).ignore();
        async.flushMicrotasks();
        final before = frame.requestsTo('GET', '/api/settings/processing');
        expect(before, hasLength(1));
        frame.processingSettings = {'toneMode': 'scurve'};
        async.elapse(const Duration(minutes: 5));
        expect(
          frame.requestsTo('GET', '/api/settings/processing'),
          hasLength(2),
        );
        expect(provider.processingSettings, {'toneMode': 'scurve'});
        provider.dispose();
      });
    });

    test('a failed settings refresh keeps the cached values', () {
      fakeAsync((async) {
        provider = providerFor(frame);
        provider.connectToDevice(frameDevice).ignore();
        async.flushMicrotasks();
        final cached = provider.processingSettings;
        frame.failures['GET /api/settings/palette'] = 500;
        async.elapse(const Duration(minutes: 5));
        expect(provider.processingSettings, same(cached));
        expect(provider.needsPassword, isFalse);
        expect(provider.lockedOut, isFalse);
        provider.dispose();
      });
    });
  });

  group('refreshAll', () {
    tearDown(() => provider.dispose());

    test('loads battery, config, albums and the current image', () async {
      provider = await connectedProvider(frame);
      await provider.refreshAll();
      expect(provider.loading, isFalse);
      expect(provider.error, isNull);
      expect(provider.batteryInfo!.level, 80);
      expect(provider.config!.wifiSsid, 'HomeNet');
      expect(provider.albums.map((a) => a.name), ['Default', 'Trips']);
      expect(provider.currentImage, 'Default/a.epdgz');
    });

    test('renames the device after the frame, keeping its password', () async {
      frame = FakeFrame(deviceName: 'Living room', password: 'pw');
      provider = await connectedProvider(
        frame,
        device: const Device(name: 'frame', host: 'frame', password: 'pw'),
      );
      await provider.refreshAll();
      expect(provider.device!.name, 'Living room');
      expect(provider.device!.password, 'pw');
    });

    test('a frame without a name is named after its host', () async {
      frame.systemInfo['device_name'] = '';
      provider = await connectedProvider(frame);
      await provider.refreshAll();
      expect(provider.device!.name, 'frame');
    });

    test('a board without a battery is not an error', () async {
      frame.battery = null;
      provider = await connectedProvider(frame);
      await provider.refreshAll();
      expect(provider.batteryInfo, isNull);
      expect(provider.error, isNull);
    });

    test('a failure is reported in error and loading ends', () async {
      provider = await connectedProvider(frame);
      frame.failures['GET /api/albums'] = 500;
      final loading = <bool>[];
      provider.addListener(() => loading.add(provider.loading));
      await provider.refreshAll();
      expect(provider.error, contains('ApiException(500)'));
      expect(loading.first, isTrue);
      expect(loading.last, isFalse);
    });

    test('a 401 raises needsPassword', () async {
      provider = await connectedProvider(frame);
      frame.password = 'set-elsewhere';
      await provider.refreshAll();
      expect(provider.needsPassword, isTrue);
      expect(provider.deviceOffline, isTrue);
    });

    test('a 429 raises lockedOut with the wait', () async {
      provider = await connectedProvider(frame);
      frame.failures['GET /api/system-info'] = 429;
      await provider.refreshAll();
      expect(provider.lockedOut, isTrue);
      expect(provider.needsPassword, isFalse);
    });

    test(
      'albums cached for this frame show before the frame answers',
      () async {
        SharedPreferences.setMockInitialValues({
          'device_frame_albums': [
            jsonEncode({'name': 'Cached', 'enabled': false}),
          ],
        });
        provider = await connectedProvider(frame);
        final seen = <List<String>>[];
        provider.addListener(
          () => seen.add([for (final a in provider.albums) a.name]),
        );
        await provider.refreshAll();
        expect(seen, anyElement(equals(['Cached'])));
        expect(provider.albums.map((a) => a.name), ['Default', 'Trips']);
        // And the fresh list is cached in its place.
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getStringList('device_frame_albums'), hasLength(2));
      },
    );

    test('does nothing while disconnected', () async {
      provider = providerFor(frame);
      await provider.refreshAll();
      await provider.refreshBattery();
      await provider.refreshConfig();
      await provider.refreshAlbums();
      await provider.updateConfig({'a': 1});
      await provider.rotateImage();
      await provider.setAlbumEnabled('Default', false);
      expect(frame.requests, isEmpty);
      expect(provider.loading, isFalse);
    });
  });

  group('changes', () {
    tearDown(() => provider.dispose());

    test('updateConfig patches the frame and reads the config back', () async {
      provider = await connectedProvider(frame);
      await provider.updateConfig({'timezone': 'CET-1CEST'});
      expect(frame.patches.last, {'timezone': 'CET-1CEST'});
      expect(provider.config!.timezone, 'CET-1CEST');
      expect(provider.error, isNull);
    });

    test('a refused updateConfig sets error and keeps the config', () async {
      provider = await connectedProvider(frame);
      frame.failures['PATCH /api/config'] = 400;
      await provider.updateConfig({'timezone': 'bad'});
      expect(provider.error, contains('400'));
      expect(provider.config!.timezone, 'UTC0');
    });

    test('rotateImage advances the current image', () async {
      provider = await connectedProvider(frame);
      await provider.rotateImage();
      expect(provider.currentImage, 'Default/b.epdgz');
      frame.failures['POST /api/rotate'] = 503;
      await provider.rotateImage();
      expect(provider.error, contains('503'));
      expect(provider.currentImage, 'Default/b.epdgz');
    });

    test('setAlbumEnabled shows the change at once and keeps it', () async {
      provider = await connectedProvider(frame);
      await provider.refreshAlbums();
      final during = <bool>[];
      provider.addListener(() => during.add(provider.albums[1].enabled));
      await provider.setAlbumEnabled('Trips', false);
      expect(during.first, isFalse);
      expect(frame.albumEnabled['Trips'], isFalse);
      expect(provider.albums[1].enabled, isFalse);
    });

    test('a refused setAlbumEnabled rolls back and rethrows', () async {
      provider = await connectedProvider(frame);
      await provider.refreshAlbums();
      frame.failures['PUT /api/albums/enabled'] = 500;
      await expectLater(
        provider.setAlbumEnabled('Trips', false),
        throwsA(isA<ApiException>()),
      );
      expect(provider.albums[1].enabled, isTrue);
      expect(provider.error, contains('500'));
    });

    test('setAlbumEnabled on an unknown album sends nothing', () async {
      provider = await connectedProvider(frame);
      await provider.refreshAlbums();
      final sent = frame.requests.length;
      await provider.setAlbumEnabled('Nope', false);
      expect(frame.requests, hasLength(sent));
    });

    test(
      'refreshBattery, refreshConfig and refreshAlbums report errors',
      () async {
        provider = await connectedProvider(frame);
        frame.failures['GET /api/config'] = 500;
        await provider.refreshConfig();
        expect(provider.error, contains('500'));
        frame.failures['GET /api/albums'] = 502;
        await provider.refreshAlbums();
        expect(provider.error, contains('502'));
        // The battery is optional: its failure is swallowed.
        frame.failures['GET /api/battery'] = 500;
        await provider.refreshBattery();
        expect(provider.error, contains('502'));
        frame.failures.clear();
        frame.battery!['battery_level'] = 12;
        await provider.refreshBattery();
        expect(provider.batteryInfo!.level, 12);
      },
    );

    test('setPassword stores the password with the saved device', () async {
      frame.password = 'pw';
      provider = providerFor(frame);
      await expectLater(
        provider.connectToDevice(frameDevice),
        throwsA(isA<ApiException>()),
      );
      expect(provider.needsPassword, isTrue);
      await provider.setPassword('pw');
      await pumpEventQueue();
      expect(provider.needsPassword, isFalse);
      expect(provider.hasPassword, isTrue);
      expect((await SavedDevices.load()).single.password, 'pw');
    });
  });

  group('image cache', () {
    tearDown(() => provider.dispose());

    test('images are cached per frame and album', () async {
      provider = await connectedProvider(frame);
      const images = [
        PhotoInfo(filename: 'a.epdgz', album: 'Trips', thumbnail: 'a.jpg'),
        PhotoInfo(filename: 'b.epdgz', album: 'Trips'),
      ];
      await provider.saveCachedImages('Trips', images);
      final back = await provider.loadCachedImages('Trips');
      expect(back.map((i) => (i.filepath, i.thumbnail)), [
        ('Trips/a.epdgz', 'a.jpg'),
        ('Trips/b.epdgz', null),
      ]);
      expect(await provider.loadCachedImages('Default'), isEmpty);
    });

    test('a corrupt cache entry reads as empty', () async {
      SharedPreferences.setMockInitialValues({
        'device_frame_images_Trips': ['not json'],
      });
      provider = await connectedProvider(frame);
      expect(await provider.loadCachedImages('Trips'), isEmpty);
    });
  });

  test('disconnect forgets everything about the frame', () async {
    provider = await connectedProvider(frame);
    await provider.refreshAll();
    provider.disconnect();
    expect(provider.device, isNull);
    expect(provider.apiClient, isNull);
    expect(provider.systemInfo, isNull);
    expect(provider.batteryInfo, isNull);
    expect(provider.sensorInfo, isNull);
    expect(provider.config, isNull);
    expect(provider.albums, isEmpty);
    expect(provider.currentImage, isNull);
    expect(provider.processingSettings, isNull);
    expect(provider.paletteSettings, isNull);
    expect(provider.isConnected, isFalse);
    expect(provider.hasPassword, isFalse);
    provider.dispose();
    expect(provider.mounted, isFalse);
  });

  group('describeWait', () {
    for (final (wait, text) in [
      (null, 'a while'),
      (const Duration(seconds: 1), '1 second'),
      (const Duration(seconds: 30), '30 seconds'),
      (const Duration(seconds: 89), '89 seconds'),
      (const Duration(seconds: 90), '2 minutes'),
      (const Duration(minutes: 10), '10 minutes'),
      (const Duration(seconds: 601), '11 minutes'),
    ]) {
      test('$wait reads "$text"', () => expect(describeWait(wait), text));
    }

    test('describeLockout says why and for how long', () {
      expect(
        describeLockout(const Duration(seconds: 30)),
        'The frame is refusing requests for 30 seconds after wrong passwords.',
      );
    });
  });
}

/// A client whose requests are never answered.
class _NeverClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      Completer<http.StreamedResponse>().future;
}
