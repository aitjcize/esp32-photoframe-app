import 'dart:async';
import 'dart:typed_data';
import 'dart:convert';

import 'package:esp32_photoframe_app/models/album.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/models/firmware_update.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/services/api_client.dart';
import 'package:esp32_photoframe_app/services/frame_pictures.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:esp32_photoframe_app/services/server_client.dart';
import 'package:esp32_photoframe_app/services/stored_settings.dart';
import 'package:esp32_photoframe_app/services/wifi_binding.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_frame.dart';
import 'support/fake_server.dart';
import 'support/harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeFrame frame;
  late DeviceProvider provider;

  setUp(() {
    resetStorage();
    frame = FakeFrame();
  });

  test('the panel of a frame is kept for when it sleeps', () async {
    frame = FakeFrame(width: 40, height: 24);
    frame.config['display_orientation'] = 'portrait';
    frame.systemInfo['display_type'] = 'gc16';
    provider = await connectedProvider(frame);
    addTearDown(provider.dispose);
    await pumpEventQueue();
    final prefs = await SharedPreferences.getInstance();
    Map<String, dynamic>? kept() =>
        SavedDevices.panel(prefs, frameDevice)?.toJson();
    expect(kept(), {
      'width': 40,
      'height': 24,
      'portrait': true,
      'display_type': 'gc16',
    });

    await provider.updateConfig({'display_orientation': 'landscape'});
    await provider.refreshSettings();
    expect(kept(), containsPair('portrait', false));

    // Turned while it sleeps, on the server
    final server = FakeServer()
      ..frameConfig = {'display_orientation': 'landscape'}
      ..frames = [
        {'id': 4, 'name': 'Study', 'host': 'frame', 'width': 40, 'height': 24},
      ];
    final signedIn = ServerProvider(
      client: server.client,
      now: () => server.now,
    );
    addTearDown(signedIn.dispose);
    await signedIn.connect('nas.local', 'admin', 'pw');
    final stored = await StoredSettings.load(signedIn, (f) => f.single);
    provider.openStored(frameDevice, stored!);
    await provider.updateConfig({'display_orientation': 'portrait'});
    expect(kept(), containsPair('portrait', true));
  });

  group('a frame in standalone hotspot mode (esp32-photoframe #90)', () {
    const hotspotFrame = Device(name: 'Booth', host: kHotspotHost);
    final now = DateTime.utc(2026, 12, 11, 12);

    tearDown(() => provider.dispose());

    test('binds the app to WiFi while connected, and lets go after', () async {
      final bindings = <bool>[];
      provider = providerFor(frame, wifiBindings: bindings);
      await provider.connectToDevice(hotspotFrame);
      expect(bindings, [true]);
      await provider.connectToDevice(hotspotFrame);
      expect(bindings, [true]); // already bound
      provider.disconnect();
      expect(bindings, [true, false]);
    });

    test(
      'joins the frame\'s hotspot to reach it, and leaves it after',
      () async {
        final hotspot = FakeHotspotWifi();
        provider = providerFor(frame, hotspotWifi: hotspot);
        const booth = Device(
          name: 'Booth',
          host: kHotspotHost,
          hotspotSsid: 'PhotoFrame - 1A2B',
          hotspotPassword: 'p',
        );
        await provider.connectToDevice(booth);
        await provider.connectToDevice(booth); // a retry: still on it
        expect(hotspot.calls, ['join PhotoFrame - 1A2B p']);
        provider.disconnect();
        await settle();
        expect(hotspot.calls.last, 'leave PhotoFrame - 1A2B');
      },
    );

    test('opening another hotspot frame leaves the first one\'s', () async {
      final hotspot = FakeHotspotWifi();
      provider = providerFor(frame, hotspotWifi: hotspot);
      await provider.connectToDevice(
        const Device(
          name: 'A',
          host: kHotspotHost,
          hotspotSsid: 'PhotoFrame - AAAAA',
          hotspotPassword: 'a',
        ),
      );
      await provider.connectToDevice(
        const Device(
          name: 'B',
          host: kHotspotHost,
          hotspotSsid: 'PhotoFrame - BBBBB',
          hotspotPassword: 'b',
        ),
      );
      expect(hotspot.calls, [
        'join PhotoFrame - AAAAA a',
        'leave PhotoFrame - AAAAA',
        'join PhotoFrame - BBBBB b',
      ]);
    });

    test('another hotspot frame answering is not taken for this one', () async {
      frame.systemInfo['device_id'] = '907069115790'; // PhotoFrame - 15790
      // An iPhone joins by hand: the frame answering is whichever it is on
      provider = providerFor(
        frame,
        hotspotWifi: FakeHotspotWifi()..canJoin = false,
      );
      await expectLater(
        provider.connectToDevice(
          const Device(
            name: 'B',
            host: kHotspotHost,
            hotspotSsid: 'PhotoFrame - BBBBB',
            hotspotPassword: 'b',
          ),
        ),
        throwsA(
          isA<WrongHotspotFrameException>().having(
            (e) => e.reached,
            'reached',
            'PhotoFrame - 15790',
          ),
        ),
      );
      expect(provider.systemInfo, isNull);
    });

    test('a hotspot frame saved without its hotspot learns it, and its '
        'images are cached apart from other hotspot frames\'', () async {
      frame.systemInfo['device_id'] = '907069115790';
      provider = providerFor(frame);
      expect(provider.imageCacheKey('http://192.168.4.1/a.jpg'), isNull);
      await provider.connectToDevice(hotspotFrame);
      expect(provider.device!.hotspotSsid, 'PhotoFrame - 15790');
      expect(
        provider.imageCacheKey('http://192.168.4.1/a.jpg'),
        'hotspot:PhotoFrame - 15790|http://192.168.4.1/a.jpg',
      );
      // A frame on a home network keeps the URL as its key
      await provider.connectToDevice(frameDevice);
      expect(provider.imageCacheKey('http://frame/a.jpg'), isNull);
    });

    test('a hotspot joined by hand is used without its password', () async {
      final hotspot = FakeHotspotWifi()..currentSsid = 'PhotoFrame - 15790';
      frame.systemInfo['device_id'] = '907069115790';
      provider = providerFor(frame, hotspotWifi: hotspot);
      const booth = Device(
        name: 'Booth',
        host: kHotspotHost,
        hotspotSsid: 'PhotoFrame - 15790',
      );
      await provider.connectToDevice(booth);
      expect(provider.hotspotJoinFailed, isFalse);
      expect(hotspot.calls, isEmpty); // nothing to join, nothing to leave

      hotspot.currentSsid = 'HomeNet';
      await expectLater(
        provider.connectToDevice(booth.copyWith(name: 'Again')),
        throwsA(isA<HotspotJoinFailedException>()),
      );
    });

    for (final joins in [true, false]) {
      test('a connection given up while joining sends nothing, and does not '
          'touch the next one (joined: $joins)', () async {
        const booth = Device(
          name: 'Booth',
          host: kHotspotHost,
          hotspotSsid: 'PhotoFrame - 1A2B',
          hotspotPassword: 'p',
        );
        final joining = Completer<void>();
        final hotspot = FakeHotspotWifi()..gate = joining.future;
        provider = providerFor(frame, hotspotWifi: hotspot);
        final first = provider.connectToDevice(booth);
        final given = expectLater(
          first,
          throwsA(isA<ConnectionReplacedException>()),
        );
        await settle(); // until it is joining
        provider.disconnect();
        hotspot.gate = null;
        await provider.connectToDevice(frameDevice);
        final client = provider.apiClient;
        hotspot.joins = joins;
        joining.complete();
        await given;
        await settle();
        expect(provider.device, frameDevice);
        expect(provider.apiClient, same(client));
        expect(provider.hotspotJoinFailed, isFalse);
        expect(hotspot.calls, [
          'join PhotoFrame - 1A2B p',
          if (joins) 'leave PhotoFrame - 1A2B',
        ]);
        expect(
          frame.requests.where((r) => r.url.host == kHotspotHost),
          isEmpty,
        );
      });
    }

    test('a hotspot that could not be joined gets no request, and is not '
        'left', () async {
      final hotspot = FakeHotspotWifi()..joins = false;
      provider = providerFor(frame, hotspotWifi: hotspot);
      await expectLater(
        provider.connectToDevice(
          const Device(
            name: 'Booth',
            host: kHotspotHost,
            password: 'secret',
            hotspotSsid: 'PhotoFrame - 1A2B',
            hotspotPassword: 'p',
          ),
        ),
        throwsA(isA<HotspotJoinFailedException>()),
      );
      // Whatever is at the shared address may be another frame
      expect(frame.requests, isEmpty);
      expect(provider.hotspotJoinFailed, isTrue);
      provider.disconnect();
      await settle();
      expect(hotspot.calls, ['join PhotoFrame - 1A2B p']);
    });

    test('nothing is joined without the hotspot\'s password', () async {
      final hotspot = FakeHotspotWifi();
      provider = providerFor(frame, hotspotWifi: hotspot);
      await provider.connectToDevice(hotspotFrame);
      await provider.connectToDevice(frameDevice);
      expect(hotspot.calls, isEmpty);
    });

    test(
      'disposing a provider on a hotspot frame lets go of the binding',
      () async {
        final bindings = <bool>[];
        provider = providerFor(frame, wifiBindings: bindings);
        await provider.connectToDevice(hotspotFrame);
        provider.dispose();
        await settle();
        expect(bindings, [true, false]);
        provider = providerFor(frame); // for the tearDown
      },
    );

    test('a frame on a home network is left to the default network', () async {
      final bindings = <bool>[];
      provider = providerFor(frame, wifiBindings: bindings);
      await provider.connectToDevice(frameDevice);
      provider.disconnect();
      expect(bindings, isEmpty);
    });

    test('sets a hotspot frame\'s clock from the phone, once', () async {
      frame.config['wifi_mode'] = 'hotspot';
      provider = providerFor(frame, now: () => now);
      await provider.connectToDevice(hotspotFrame);
      await settle();
      await provider.refreshConfig();
      expect(frame.requestsTo('POST', '/api/time'), hasLength(1));
      expect(frame.clockSetTo, now.millisecondsSinceEpoch ~/ 1000);
    });

    test(
      'a clock that failed to set is tried again on the next refresh',
      () async {
        frame.config['wifi_mode'] = 'hotspot';
        frame.failures['POST /api/time'] = 500;
        provider = providerFor(frame, now: () => now);
        await provider.connectToDevice(hotspotFrame);
        await settle();
        expect(frame.clockSetTo, isNull);
        frame.failures.remove('POST /api/time');
        await provider.refreshConfig();
        expect(frame.clockSetTo, now.millisecondsSinceEpoch ~/ 1000);
      },
    );

    test('leaves the clock of a frame on a network alone', () async {
      provider = providerFor(frame, now: () => now);
      await provider.connectToDevice(frameDevice);
      await settle();
      expect(frame.requestsTo('POST', '/api/time'), isEmpty);
    });

    test('switches modes and says whether the frame restarts', () async {
      frame.config['wifi_mode'] = 'hotspot';
      provider = await connectedProvider(frame, device: hotspotFrame);
      expect(
        (await provider.switchWifiMode('sta', ssid: 'HomeNet'))!.restart,
        isTrue,
      );
      expect(frame.config['wifi_mode'], 'sta');
    });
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
      expect(provider.paletteSettings, frame.paletteSettings);
      expect(provider.config!.deviceName, 'Study');
    });

    test('a hotspot frame is not pinged while the app is away on the '
        'internet (esp32-photoframe #90)', () {
      fakeAsync((async) {
        frame.config['wifi_mode'] = 'hotspot';
        provider = providerFor(frame);
        provider.connectToDevice(
          const Device(name: 'Booth', host: kHotspotHost),
        );
        async.flushMicrotasks();
        final gate = Completer<void>();
        provider.wifiBinding.overInternet(() => gate.future);
        final pings = frame.requestsTo('POST', '/api/keep_alive').length;
        async.elapse(const Duration(seconds: 65));
        expect(frame.requestsTo('POST', '/api/keep_alive'), hasLength(pings));
        expect(provider.deviceOffline, isFalse);
        gate.complete();
        async.elapse(const Duration(seconds: 30));
        expect(
          frame.requestsTo('POST', '/api/keep_alive').length,
          greaterThan(pings),
        );
        provider.dispose();
        async.flushTimers(flushPeriodicTimers: false);
      });
      provider = providerFor(frame); // for tearDown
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

    group('while it draws a picture', () {
      void silent(
        Future<bool> Function(Device device) reportsUp,
        void Function(FakeAsync async) body,
      ) => fakeAsync((async) {
        frame.unreachable = false;
        provider = providerFor(frame)..reportsUp = reportsUp;
        provider.connectToDevice(frameDevice).ignore();
        async.flushMicrotasks();
        frame.unreachable = true;
        async.elapse(const Duration(seconds: 60));
        body(async);
        provider.dispose();
      });

      test('a frame that reported to be up is not offline', () {
        silent((_) async => true, (async) {
          expect(provider.deviceOffline, isFalse);
          frame.unreachable = false;
          async.elapse(const Duration(seconds: 30));
          frame.unreachable = true;
          async.elapse(const Duration(seconds: 60));
          expect(provider.deviceOffline, isFalse, reason: 'counted anew');
        });
      });

      test('it is offline when it stays silent for longer', () {
        silent((_) async => true, (async) {
          async.elapse(const Duration(seconds: 30));
          expect(provider.deviceOffline, isTrue);
        });
      });

      test('one that reported to sleep is offline as before', () {
        silent(
          (_) async => false,
          (_) => expect(provider.deviceOffline, isTrue),
        );
      });

      test('a server out of reach changes nothing', () {
        silent(
          (_) => throw Exception('signed out'),
          (_) => expect(provider.deviceOffline, isTrue),
        );
        silent((_) => Completer<bool>().future, (async) {
          expect(provider.deviceOffline, isFalse);
          async.elapse(const Duration(seconds: 5));
          expect(provider.deviceOffline, isTrue);
        });
      });

      test('one that answers while the server is asked stays online', () {
        final told = Completer<bool>();
        silent((_) => told.future, (async) {
          frame.unreachable = false;
          provider.refreshAll().ignore();
          async.flushMicrotasks();
          told.complete(false);
          async.flushMicrotasks();
          expect(provider.deviceOffline, isFalse);
        });
      });
    });

    group('during a firmware update', () {
      int asked() => frame.requestsTo('GET', '/api/ota/status').length;

      /// Opens the frame and has it start an update, noticed by [body].
      void updating(void Function(FakeAsync async) body) => fakeAsync((async) {
        provider = providerFor(frame);
        provider.connectToDevice(frameDevice).ignore();
        async.flushMicrotasks();
        expect(provider.firmwareUpdate, isNull);
        frame.otaStatus = [
          {'state': 'installing', 'progress_percent': 40},
        ];
        async.elapse(const Duration(seconds: 30));
        expect(provider.firmwareUpdate, const FirmwareUpdate(percent: 40));
        body(async);
        provider.dispose();
        expect(async.pendingTimers, isEmpty);
      });

      test('it is followed through the restart, however slow', () {
        updating((async) {
          frame.otaStatus = [
            {'state': 'installing', 'progress_percent': 70},
          ];
          async.elapse(const Duration(seconds: 2));
          expect(provider.firmwareUpdate, const FirmwareUpdate(percent: 70));

          frame.unreachable = true;
          async.elapse(const Duration(seconds: 2));
          // A single one may be lost
          expect(provider.firmwareUpdate, const FirmwareUpdate(percent: 70));
          async.elapse(const Duration(seconds: 2));
          expect(provider.firmwareUpdate?.restarting, isTrue);
          async.elapse(const Duration(seconds: 90));
          expect(provider.firmwareUpdate?.restarting, isTrue);
          expect(provider.deviceOffline, isFalse);

          frame
            ..unreachable = false
            ..systemInfo['version'] = 'v2.22.0'
            ..otaStatus = [
              {'state': 'idle'},
            ];
          async.elapse(const Duration(seconds: 2));
          expect(provider.firmwareUpdate, isNull);
          expect(provider.systemInfo?.firmwareVersion, 'v2.22.0');
          // Back to asking along with the keep-alive
          final before = asked();
          async.elapse(const Duration(seconds: 25));
          expect(asked() - before, lessThanOrEqualTo(1));
        });
      });

      test('a frame that does not come back is offline', () {
        updating((async) {
          frame.unreachable = true;
          async.elapse(const Duration(minutes: 1));
          expect(provider.deviceOffline, isFalse);
          async.elapse(const Duration(minutes: 2));
          expect(provider.firmwareUpdate, isNull);
          expect(provider.deviceOffline, isTrue);
        });
      });

      test('another frame at its address is not taken for it', () {
        updating((async) {
          frame.otaStatus = [
            {'state': 'idle', 'device_id': 'dd:ee:ff'},
          ];
          async.elapse(const Duration(seconds: 4));
          expect(provider.firmwareUpdate?.restarting, isTrue);
        });
      });

      test('a failed one is over', () {
        updating((async) {
          frame.otaStatus = [
            {'state': 'error', 'error_message': 'OTA update failed'},
          ];
          async.elapse(const Duration(seconds: 2));
          expect(provider.firmwareUpdate, isNull);
        });
      });

      test('a new password is not tried every two seconds', () {
        updating((async) {
          frame.password = 'set-elsewhere';
          async.elapse(const Duration(seconds: 2));
          expect(provider.firmwareUpdate, isNull);
          expect(provider.needsPassword, isTrue);
          final before = frame.requests.length;
          async.elapse(const Duration(minutes: 1));
          expect(frame.requests, hasLength(before));
        });
      });

      test('an answer after the periodic requests stopped is dropped', () {
        updating((async) {
          final client = provider.apiClient!;
          frame.password = 'set-elsewhere';
          async.elapse(const Duration(seconds: 2));
          expect(provider.needsPassword, isTrue);
          provider.noteFirmwareStatus(client, frame.otaStatus.first);
          expect(provider.firmwareUpdate, isNull);
          expect(async.pendingTimers, isEmpty);
        });
      });

      test('a login the server no longer takes is not a restart', () {
        fakeAsync((async) {
          var signedOut = false;
          provider = DeviceProvider(
            apiClientFactory: ({required baseUrl, required password}) =>
                ApiClient(
                  baseUrl: baseUrl,
                  password: password,
                  client: MockClient(
                    (request) => signedOut
                        ? throw const ServerSignedOutException()
                        : frame.handle(request),
                  ),
                ),
          );
          frame.otaStatus = [
            {'state': 'installing', 'progress_percent': 40},
          ];
          provider.connectToDevice(frameDevice).ignore();
          async.flushMicrotasks();
          expect(provider.firmwareUpdate, isNotNull);
          signedOut = true;
          async.elapse(const Duration(seconds: 2));
          expect(provider.firmwareUpdate, isNull);
          provider.dispose();
        });
      });

      test('the server saying it got no answer counts as none', () {
        updating((async) {
          frame.failures['GET /api/ota/status'] = 502;
          async.elapse(const Duration(seconds: 4));
          expect(provider.firmwareUpdate?.restarting, isTrue);
          frame.failures.clear();
        });
      });
    });

    test('firmware that tells nothing about updates is left alone', () {
      fakeAsync((async) {
        frame.failures['GET /api/ota/status'] = 404;
        provider = providerFor(frame);
        provider.connectToDevice(frameDevice).ignore();
        async.elapse(const Duration(seconds: 61));
        expect(provider.firmwareUpdate, isNull);
        expect(provider.deviceOffline, isFalse);
        expect(frame.requestsTo('GET', '/api/ota/status'), hasLength(3));
        provider.dispose();
      });
    });

    test('a hotspot frame\'s session stops when another frame answers in '
        'its place (esp32-photoframe #90)', () {
      fakeAsync((async) {
        frame.systemInfo['device_id'] = '907069115790';
        provider = providerFor(frame);
        provider
            .connectToDevice(
              const Device(
                name: 'Booth',
                host: kHotspotHost,
                hotspotSsid: 'PhotoFrame - 15790',
                hotspotPassword: 'p',
              ),
            )
            .ignore();
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 30));
        expect(provider.deviceOffline, isFalse);

        // The phone moved to another frame's hotspot
        frame.systemInfo['device_id'] = '9070691bbbbb';
        final keepAlives = frame.requestsTo('POST', '/api/keep_alive').length;
        async.elapse(const Duration(seconds: 30));
        expect(provider.deviceOffline, isTrue);
        expect(
          frame.requestsTo('POST', '/api/keep_alive'),
          hasLength(keepAlives),
        );
        expect(async.periodicTimerCount, 0);
        provider.dispose();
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
      expect(provider.picture, FakeFrame.pictureOf('Default/a.epdgz'));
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

    test('keeps the battery for the list of frames', () async {
      Future<FrameBattery?> kept() async => SavedDevices.battery(
        await SharedPreferences.getInstance(),
        provider.device!,
      );
      provider = await connectedProvider(frame);
      await provider.refreshAll();
      expect(provider.battery?.level, 80);
      expect((await kept())?.level, 80);
      // Now on USB alone
      frame.battery!['battery_connected'] = false;
      await provider.refreshBattery();
      expect(provider.battery, isNull);
      expect(await kept(), isNull);
      // Not known
      frame.battery!
        ..['battery_connected'] = true
        ..['battery_level'] = -1;
      await provider.refreshBattery();
      expect(provider.battery, isNull);
    });

    test('keeps the firmware version for the list of frames', () async {
      provider = await connectedProvider(frame);
      frame.systemInfo['version'] = 'v2.28.0';
      await provider.refreshAll();
      final prefs = await SharedPreferences.getInstance();
      expect(
        SavedDevices.firmware(prefs, provider.device!)?.version,
        'v2.28.0',
      );
    });

    test('the battery of one frame is not shown for the next', () async {
      provider = await connectedProvider(frame);
      await provider.refreshAll();
      expect(provider.battery?.level, 80);
      frame.battery = null;
      await provider.connectToDevice(
        const Device(name: 'Hall', host: 'frame', port: 8080),
      );
      expect(provider.battery, isNull);
      expect(provider.batteryInfo, isNull);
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
      expect(provider.error, 'injected failure');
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
      expect(provider.error, 'injected failure');
      expect(provider.config!.timezone, 'UTC0');
    });

    test('a change refused in part shows what the frame did take', () async {
      provider = await connectedProvider(frame);
      final error = await provider.updateConfig({
        'display_rotation_deg': 90,
        'timezone': 'CST-8',
      });
      expect('$error', 'Display rotation must be 0 or 180 degrees');
      expect(provider.config!.displayRotationDeg, 0);
      expect(provider.config!.timezone, 'CST-8');
    });

    test(
      'a frame opened again while it draws shows the picture then',
      () async {
        provider = await connectedProvider(frame);
        final drawn = Completer<void>();
        frame.drawn = drawn.future;
        final done = provider.rotateImage();
        provider.disconnect();
        await provider.connectToDevice(frameDevice);
        drawn.complete();
        await done;
        expect(provider.picture, FakeFrame.pictureOf('Default/b.epdgz'));
      },
    );

    test(
      'two pictures asked for, then left: the list learns of both',
      () async {
        provider = await connectedProvider(frame);
        final told = <Device>[];
        provider.redrawn.listen(told.add);
        final first = Completer<void>(), second = Completer<void>();
        frame.drawn = first.future;
        final one = provider.rotateImage();
        await pumpEventQueue();
        frame.drawn = second.future;
        final two = provider.rotateImage();
        await pumpEventQueue();
        provider.disconnect();
        // Another frame opened since is told nothing
        const other = Device(name: 'B', host: 'b.local');
        await provider.connectToDevice(other);
        second.complete();
        await two;
        first.complete();
        await one;
        await pumpEventQueue();
        expect(told, [frameDevice, frameDevice]);
        expect(
          (await FramePictures.load(frameDevice))?.picture,
          FakeFrame.pictureOf(frame.currentImage),
        );
        expect(provider.picture, isNull);
      },
    );

    test('leaving a hotspot frame ends what is sent to it', () async {
      final clients = <_ClosableClient>[];
      provider = DeviceProvider(
        wifiBinding: WifiBinding((_) async {}),
        hotspotWifi: FakeHotspotWifi(),
        apiClientFactory: ({required baseUrl, required password}) {
          final client = _ClosableClient(frame.client);
          clients.add(client);
          return ApiClient(
            baseUrl: baseUrl,
            password: password,
            client: client,
          );
        },
      );
      for (final (device, closed) in [
        (const Device(name: 'A', host: kHotspotHost), true),
        (frameDevice, false),
      ]) {
        await provider.connectToDevice(device);
        final drawn = Completer<void>();
        frame.drawn = drawn.future;
        final done = provider.rotateImage();
        await pumpEventQueue();
        final client = clients.last;
        provider.disconnect();
        expect(client.closed, closed, reason: device.name);
        drawn.complete();
        await done;
        expect(client.closed, isTrue);
      }
    });

    test('rotateImage advances the current image', () async {
      provider = await connectedProvider(frame);
      await provider.rotateImage();
      await provider.refreshPicture();
      final next = FakeFrame.pictureOf('Default/b.epdgz');
      expect(provider.picture, next);
      // For the list of frames, and for next time
      expect((await FramePictures.load(provider.device!))?.picture, next);
      frame.failures['POST /api/rotate'] = 503;
      await expectLater(provider.rotateImage(), throwsA(isA<ApiException>()));
      frame.failures['GET /api/current_image'] = 404;
      await provider.refreshPicture();
      expect(provider.picture, next);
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
      expect(provider.error, 'injected failure');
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
        frame.refusals['GET /api/config'] = 'no settings';
        await provider.refreshConfig();
        expect(provider.error, 'no settings');
        frame.refusals['GET /api/albums'] = 'no albums';
        await provider.refreshAlbums();
        expect(provider.error, 'no albums');
        // The battery is optional: its failure is swallowed.
        frame.refusals['GET /api/battery'] = 'no battery';
        await provider.refreshBattery();
        expect(provider.error, 'no albums');
        frame.refusals.clear();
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
    expect(provider.config, isNull);
    expect(provider.albums, isEmpty);
    expect(provider.picture, isNull);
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

  test('a frame opened while it draws the next picture does not bring back '
      'the last', () async {
    final next = Uint8List.fromList([1, 2, 3]);
    final now = DateTime.now();
    await FramePictures.save(
      frameDevice,
      next,
      at: now.subtract(const Duration(seconds: 20)),
    );
    final provider = await connectedProvider(frame);
    await provider.refreshAll();
    expect(provider.picture, next);
    expect((await FramePictures.load(frameDevice))?.picture, next);

    // Sent long ago, it is on the panel or was replaced there
    await FramePictures.save(
      frameDevice,
      next,
      at: now.subtract(const Duration(minutes: 5)),
    );
    await provider.refreshAll();
    final own = FakeFrame.pictureOf('Default/a.epdgz');
    expect(provider.picture, own);
    expect((await FramePictures.load(frameDevice))?.picture, own);
  });

  test('a frame never shows the picture of the one before', () async {
    resetStorage();
    final frame = FakeFrame();
    final provider = providerFor(frame);
    addTearDown(provider.dispose);
    await provider.connectToDevice(frameDevice);
    await provider.refreshPicture();
    expect(provider.picture, isNotNull);
    frame.failures['GET /api/current_image'] = 404;
    await provider.connectToDevice(const Device(name: 'B', host: 'b.local'));
    await provider.refreshPicture();
    expect(provider.picture, isNull);
  });
}

/// A client whose requests are never answered.
class _NeverClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      Completer<http.StreamedResponse>().future;
}

class _ClosableClient extends http.BaseClient {
  _ClosableClient(this._inner);

  final http.Client _inner;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _inner.send(request);

  @override
  void close() => closed = true;
}
