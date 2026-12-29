import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/services/api_client.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fake_frame.dart';

/// One endpoint of the frame's API: the call, and the request it must send.
class _Endpoint {
  const _Endpoint(
    this.name,
    this.call,
    this.method,
    this.path, {
    this.query = const {},
    this.body,
  });

  final String name;
  final Future<Object?> Function(ApiClient api) call;
  final String method;
  final String path;
  final Map<String, String> query;

  /// The JSON body it must carry, or null for none.
  final Object? body;
}

final _endpoints = <_Endpoint>[
  _Endpoint(
    'getSystemInfo',
    (a) => a.getSystemInfo(),
    'GET',
    '/api/system-info',
  ),
  _Endpoint('getBattery', (a) => a.getBattery(), 'GET', '/api/battery'),
  _Endpoint('getSensor', (a) => a.getSensor(), 'GET', '/api/sensor'),
  _Endpoint('sleep', (a) => a.sleep(), 'POST', '/api/sleep'),
  _Endpoint('keepAlive', (a) => a.keepAlive(), 'POST', '/api/keep_alive'),
  _Endpoint('getConfig', (a) => a.getConfig(), 'GET', '/api/config'),
  _Endpoint(
    'setTime',
    (a) => a.setTime(DateTime.fromMillisecondsSinceEpoch(1796957956500)),
    'POST',
    '/api/time',
    body: {'timestamp': 1796957956},
  ),
  _Endpoint('getDebugLog', (a) => a.getDebugLog(), 'GET', '/api/debug/log'),
  _Endpoint(
    'clearDebugLog',
    (a) => a.clearDebugLog(),
    'DELETE',
    '/api/debug/log',
  ),
  _Endpoint('clearCrash', (a) => a.clearCrash(), 'POST', '/api/crash/clear'),
  _Endpoint(
    'setPanel',
    (a) => a.setPanel('gdem075f52'),
    'POST',
    '/api/panel',
    body: {'panel': 'gdem075f52'},
  ),
  _Endpoint(
    'trustCertificate',
    (a) => a.trustCertificate('https://nas.home/pic'),
    'POST',
    '/api/trust-certificate',
    body: {'url': 'https://nas.home/pic'},
  ),
  _Endpoint(
    'formatStorage',
    (a) => a.formatStorage(),
    'POST',
    '/api/format-storage',
  ),
  _Endpoint('scanWifi', (a) => a.scanWifi(), 'GET', '/api/wifi/scan'),
  _Endpoint(
    'setWifiMode to the hotspot',
    (a) => a.setWifiMode('hotspot'),
    'POST',
    '/api/wifi/mode',
    body: {'mode': 'hotspot'},
  ),
  _Endpoint(
    'setWifiMode to a network',
    (a) => a.setWifiMode('sta', ssid: 'HomeNet', password: 'hunter22'),
    'POST',
    '/api/wifi/mode',
    body: {'mode': 'sta', 'ssid': 'HomeNet', 'password': 'hunter22'},
  ),
  _Endpoint(
    'updateConfig',
    (a) => a.updateConfig({'device_name': 'Hall', 'auto_rotate': false}),
    'PATCH',
    '/api/config',
    body: {'device_name': 'Hall', 'auto_rotate': false},
  ),
  _Endpoint(
    'displayByPath',
    (a) => a.displayByPath('Trips/c.epdgz'),
    'POST',
    '/api/display',
    body: {'filepath': 'Trips/c.epdgz'},
  ),
  _Endpoint(
    'getCurrentImage',
    (a) => a.getCurrentImage(),
    'GET',
    '/api/current_image',
  ),
  _Endpoint('rotate', (a) => a.rotate(), 'POST', '/api/rotate'),
  _Endpoint('getAlbums', (a) => a.getAlbums(), 'GET', '/api/albums'),
  _Endpoint(
    'createAlbum',
    (a) => a.createAlbum('New one'),
    'POST',
    '/api/albums',
    body: {'name': 'New one'},
  ),
  _Endpoint(
    'deleteAlbum',
    (a) => a.deleteAlbum('Trips'),
    'DELETE',
    '/api/albums',
    query: {'name': 'Trips'},
  ),
  _Endpoint(
    'setAlbumEnabled',
    (a) => a.setAlbumEnabled('Trips', false),
    'PUT',
    '/api/albums/enabled',
    query: {'name': 'Trips'},
    body: {'enabled': false},
  ),
  _Endpoint(
    'getImages',
    (a) => a.getImages('Trips'),
    'GET',
    '/api/images',
    query: {'album': 'Trips'},
  ),
  _Endpoint(
    'deleteImage',
    (a) => a.deleteImage('Default/a.epdgz'),
    'POST',
    '/api/delete',
    body: {'filepath': 'Default/a.epdgz'},
  ),
  _Endpoint(
    'moveImage',
    (a) => a.moveImage('Default/a.epdgz', 'Trips'),
    'POST',
    '/api/move',
    body: {'filepath': 'Default/a.epdgz', 'album': 'Trips'},
  ),
  _Endpoint('getOtaStatus', (a) => a.getOtaStatus(), 'GET', '/api/ota/status'),
  _Endpoint(
    'setOtaChannel',
    (a) => a.setOtaChannel('dev'),
    'PUT',
    '/api/ota/channel',
    body: {'channel': 'dev'},
  ),
  _Endpoint(
    'checkOtaUpdate',
    (a) => a.checkOtaUpdate(),
    'POST',
    '/api/ota/check',
  ),
  _Endpoint(
    'startOtaUpdate',
    (a) => a.startOtaUpdate(),
    'POST',
    '/api/ota/update',
  ),
  _Endpoint(
    'getProcessingSettings',
    (a) => a.getProcessingSettings(),
    'GET',
    '/api/settings/processing',
  ),
  _Endpoint(
    'getPaletteSettings',
    (a) => a.getPaletteSettings(),
    'GET',
    '/api/settings/palette',
  ),
  _Endpoint('getRawConfig', (a) => a.getRawConfig(), 'GET', '/api/config'),
  _Endpoint(
    'setRawConfig',
    (a) => a.setRawConfig({'timezone': 'CET-1'}),
    'POST',
    '/api/config',
    body: {'timezone': 'CET-1'},
  ),
  _Endpoint(
    'factoryReset',
    (a) => a.factoryReset(),
    'POST',
    '/api/factory-reset',
  ),
];

void main() {
  group('a client that is disposed', () {
    late _FrameClient inner;
    late ApiClient api;
    setUp(() {
      inner = _FrameClient();
      api = ApiClient(baseUrl: 'http://frame', client: inner);
    });

    test('closes at once when idle', () {
      api.dispose();
      expect(inner.closed, isTrue);
    });

    test('lets work finish first, also its later requests', () async {
      final first = Completer<void>(), second = Completer<void>();
      final done = api.finish(() async {
        await first.future;
        await api.rotate();
        await second.future;
      });
      api.dispose();
      first.complete();
      await pumpEventQueue();
      expect(inner.requests, ['/api/rotate']);
      expect(inner.closed, isFalse);
      second.complete();
      await done;
      expect(inner.closed, isTrue);
    });

    test('closes after work that failed', () async {
      final work = Completer<void>();
      final done = expectLater(
        api.finish(() => work.future),
        throwsA(isA<StateError>()),
      );
      api.dispose();
      work.completeError(StateError('refused'));
      await done;
      expect(inner.closed, isTrue);
    });

    test('does not wait without end', () {
      fakeAsync((async) {
        final asked = Completer<void>();
        Object? error;
        api
            .finish(() => asked.future)
            .then(
              (_) {},
              onError: (Object e) {
                error = e;
              },
            );
        api.dispose();
        async.elapse(const Duration(seconds: 90));
        expect(inner.closed, isFalse);
        async.elapse(const Duration(minutes: 1));
        expect(inner.closed, isTrue);
        // As closing does to its request
        asked.completeError(http.ClientException('Connection closed'));
        async.flushMicrotasks();
        expect('$error', 'It did not answer.');
      });
    });

    test('closes at once when the app ends', () {
      fakeAsync((async) {
        unawaited(api.finish(() => Completer<void>().future));
        api.dispose();
        api.dispose(now: true);
        expect(inner.closed, isTrue);
        expect(async.pendingTimers, isEmpty);
      });
    });
  });

  for (final action in ['channel', 'check', 'install']) {
    testWidgets('a timed out $action request aborts before delayed delivery', (
      tester,
    ) async {
      final delivery = Completer<void>();
      var committed = false;
      var cancelled = false;
      final transport = MockClient.streaming((request, stream) async {
        await stream.drain<void>();
        if (request is http.AbortableRequest) {
          request.abortTrigger!.then((_) => cancelled = true);
        }
        await delivery.future;
        if (cancelled) throw http.RequestAbortedException(request.url);
        committed = true;
        return http.StreamedResponse(
          Stream.value(utf8.encode('{"status":"success"}')),
          200,
        );
      });
      final api = ApiClient(baseUrl: 'http://frame.local', client: transport);
      final outcome = expectLater(switch (action) {
        'channel' => api.setOtaChannel('dev'),
        'check' => api.checkOtaUpdate(),
        _ => api.startOtaUpdate(),
      }, throwsA(isA<TimeoutException>()));
      await tester.pump();
      await tester.pump(Duration(seconds: action == 'check' ? 61 : 11));
      delivery.complete();
      await tester.pump();
      await outcome;
      expect(cancelled, isTrue);
      expect(committed, isFalse);
    });
  }

  late FakeFrame frame;
  late ApiClient api;

  setUp(() {
    // In hotspot mode, the one that takes the client's clock
    frame = FakeFrame(config: {'wifi_mode': 'hotspot'});
    api = ApiClient(baseUrl: 'http://frame:8080', client: frame.client);
  });

  group('WiFi (esp32-photoframe #90)', () {
    test('scanWifi reads the networks and skips nameless ones', () async {
      frame.networks = [
        {'ssid': 'HomeNet', 'rssi': -48, 'auth': 'WPA2'},
        {'ssid': '', 'rssi': -50, 'auth': 'Open'},
      ];
      final networks = await api.scanWifi();
      expect(networks.map((n) => (n.ssid, n.rssi, n.auth)), [
        ('HomeNet', -48, 'WPA2'),
      ]);
    });

    test('setWifiMode says whether the frame restarts', () async {
      expect((await api.setWifiMode('hotspot')).restart, isFalse); // already
      final sta = await api.setWifiMode('sta', ssid: 'Cafe');
      expect(sta.restart, isTrue);
      expect(sta.hotspotPassword, isNull);
    });

    test('setWifiMode gives up on a frame that stops answering', () async {
      final slow = ApiClient(
        baseUrl: 'http://frame',
        client: MockClient((_) => Completer<http.Response>().future),
      );
      ApiClient.wifiModeTimeout = const Duration(milliseconds: 10);
      addTearDown(
        () => ApiClient.wifiModeTimeout = const Duration(seconds: 45),
      );
      await expectLater(
        slow.setWifiMode('sta', ssid: 'HomeNet'),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('setWifiMode names the hotspot and its new password', () async {
      frame.config['wifi_mode'] = 'sta';
      final result = await api.setWifiMode('hotspot');
      expect(result.restart, isTrue);
      expect(result.hotspotSsid, 'PhotoFrame - 1A2B');
      expect(result.hotspotPassword, 'newpassword1');
    });

    test('setWifiMode sends no password when none is typed', () async {
      await api.setWifiMode('sta', ssid: 'HomeNet', password: '');
      expect(jsonDecode(frame.requests.last.body), {
        'mode': 'sta',
        'ssid': 'HomeNet',
      });
    });
  });

  group('every endpoint', () {
    for (final e in _endpoints) {
      test('${e.name} sends ${e.method} ${e.path}', () async {
        await e.call(api);
        final request = frame.requests.single;
        expect(request.method, e.method);
        expect(request.url.host, 'frame');
        expect(request.url.port, 8080);
        expect(request.url.path, e.path);
        expect(request.url.queryParameters, e.query);
        if (e.body == null) {
          expect(request.body, isEmpty);
        } else {
          expect(
            request.headers['content-type'],
            startsWith('application/json'),
          );
          expect(jsonDecode(request.body), e.body);
        }
      });

      test('${e.name} throws the status and body of a refusal', () async {
        frame.failures['${e.method} ${e.path}'] = 500;
        await expectLater(
          e.call(api),
          throwsA(
            isA<ApiException>()
                .having((x) => x.statusCode, 'statusCode', 500)
                .having((x) => x.body, 'body', contains('injected failure'))
                .having((x) => x.isUnauthorized, 'isUnauthorized', isFalse)
                .having((x) => x.isRateLimited, 'isRateLimited', isFalse),
          ),
        );
      });
    }
  });

  test('OTA actions surface a JSON error even with HTTP 200', () async {
    final client = ApiClient(
      baseUrl: 'http://frame',
      client: MockClient(
        (_) async =>
            http.Response('{"status":"error","message":"Check again."}', 200),
      ),
    );
    for (final action in [
      client.checkOtaUpdate,
      () => client.setOtaChannel('dev'),
      () => client.startOtaUpdate(
        target: (channel: 'dev', version: 'dev-42ba790'),
      ),
    ]) {
      await expectLater(
        action(),
        throwsA(
          isA<ApiException>().having((e) => e.body, 'body', 'Check again.'),
        ),
      );
    }
  });

  group('replies are parsed', () {
    test('system info', () async {
      frame = FakeFrame(displayType: 'gc16', width: 1200, height: 825);
      api = ApiClient(baseUrl: 'http://frame', client: frame.client);
      final info = await api.getSystemInfo();
      expect(info.deviceName, 'Study');
      expect(info.firmwareVersion, 'v2.21.0');
      expect(info.board, 'reTerminal E1002');
      expect((info.displayWidth, info.displayHeight), (1200, 825));
      expect(info.isGrayscale, isTrue);
      expect(info.storageUsedPercent, closeTo(0.25, 1e-9));
    });

    test('battery and sensor', () async {
      final battery = await api.getBattery();
      expect(battery.voltage, 3900);
      expect(battery.level, 80);
      expect(battery.batteryConnected, isTrue);
      final sensor = await api.getSensor();
      expect(sensor!.temperature, 21.5);
      expect(sensor.humidity, 40.0);
    });

    test('albums keep their order and enabled flag', () async {
      frame.albumEnabled['Trips'] = false;
      final albums = await api.getAlbums();
      expect(albums.map((a) => (a.name, a.enabled)), [
        ('Default', true),
        ('Trips', false),
      ]);
    });

    test('images carry album, filename and thumbnail', () async {
      final images = await api.getImages('Default');
      expect(images.map((i) => i.filepath), [
        'Default/a.epdgz',
        'Default/b.epdgz',
      ]);
      expect(images.first.thumbnail, 'a.jpg');
    });

    test('the current image is the picture itself', () async {
      expect(
        await api.getCurrentImage(),
        FakeFrame.pictureOf('Default/a.epdgz'),
      );
    });

    test('config, OTA status and settings come back as sent', () async {
      expect((await api.getConfig()).deviceName, 'Study');
      expect((await api.getRawConfig())['wifi_ssid'], 'HomeNet');
      expect((await api.getOtaStatus())['state'], 'idle');
      expect((await api.getProcessingSettings())['toneMode'], 'contrast');
      frame.paletteSettings = {'black_y': 0.01};
      expect((await api.getPaletteSettings())['black_y'], 0.01);
    });

    test('a body that is not JSON surfaces as a FormatException', () async {
      api = ApiClient(
        baseUrl: 'http://frame',
        client: MockClient((_) async => http.Response('<html>', 200)),
      );
      await expectLater(api.getSystemInfo(), throwsFormatException);
    });
  });

  group('multipart', () {
    final image = Uint8List.fromList(List.generate(300, (i) => i % 256));
    final thumb = Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9]);

    test('upload sends the image and thumbnail to the album', () async {
      await api.uploadImage(
        'Trips',
        image,
        'x.epdgz',
        thumbnailBytes: thumb,
        thumbnailFilename: 'x.jpg',
      );
      final upload = frame.uploads.single;
      expect(upload.album, 'Trips');
      expect(upload.part('image').filename, 'x.epdgz');
      expect(upload.part('image').bytes, image);
      expect(upload.part('thumbnail').filename, 'x.jpg');
      expect(upload.part('thumbnail').bytes, thumb);
      expect(frame.albums['Trips'], contains('x.epdgz'));
    });

    test('a thumbnail without a name is named after the image', () async {
      await api.uploadImage('Default', image, 'y.epdgz', thumbnailBytes: thumb);
      expect(frame.uploads.single.part('thumbnail').filename, 'thumb_y.epdgz');
    });

    test('display-image sends the image alone when no thumbnail', () async {
      await api.displayImage(image, 'now.epdgz');
      final upload = frame.uploads.single;
      expect(upload.album, isNull);
      expect(upload.parts.map((p) => p.field), ['image']);
      expect(upload.part('image').bytes, image);
    });

    test('display-image names a thumbnail after the image', () async {
      await api.displayImage(image, 'now.epdgz', thumbnailBytes: thumb);
      expect(
        frame.uploads.single.part('thumbnail').filename,
        'thumb_now.epdgz',
      );
      await api.displayImage(
        image,
        'now.epdgz',
        thumbnailBytes: thumb,
        thumbnailFilename: 't.jpg',
      );
      expect(frame.uploads.last.part('thumbnail').filename, 't.jpg');
    });

    for (final (name, call) in [
      ('upload', (ApiClient a) => a.uploadImage('Default', image, 'z')),
      ('display-image', (ApiClient a) => a.displayImage(image, 'z')),
    ]) {
      test('a refused $name throws', () async {
        frame.failures[name == 'upload'
                ? 'POST /api/upload'
                : 'POST /api/display-image'] =
            507;
        await expectLater(
          call(api),
          throwsA(isA<ApiException>().having((e) => e.statusCode, 'code', 507)),
        );
      });
    }
  });

  group('errors', () {
    test('a 429 carries the Retry-After the frame sent', () async {
      api = ApiClient(
        baseUrl: 'http://frame',
        client: MockClient(
          (_) async => http.Response(
            '{"error":"locked"}',
            429,
            headers: {'retry-after': '120'},
          ),
        ),
      );
      await expectLater(
        api.keepAlive(),
        throwsA(
          isA<ApiException>()
              .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
              .having((e) => e.retryAfter, 'retryAfter', Duration(minutes: 2)),
        ),
      );
    });

    test('a 401 from a frame with a password is unauthorized', () async {
      frame.password = 'pw';
      await expectLater(
        api.getConfig(),
        throwsA(
          isA<ApiException>().having((e) => e.isUnauthorized, '401', true),
        ),
      );
      final authed = ApiClient(
        baseUrl: 'http://frame',
        password: 'pw',
        client: frame.client,
      );
      expect((await authed.getConfig()).deviceName, 'Study');
    });

    test('a transport failure propagates unchanged', () async {
      frame.unreachable = true;
      await expectLater(
        api.getSystemInfo(),
        throwsA(isA<http.ClientException>()),
      );
    });

    test('a frame that never answers is left to the caller to time out', () {
      final never = Completer<http.Response>();
      api = ApiClient(
        baseUrl: 'http://frame',
        client: MockClient((_) => never.future),
      );
      expect(
        api.keepAlive().timeout(const Duration(milliseconds: 10)),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('2xx statuses other than 200 are success', () async {
      for (final status in [201, 204, 299]) {
        final ok = ApiClient(
          baseUrl: 'http://frame',
          client: MockClient((_) async => http.Response('', status)),
        );
        await ok.rotate();
      }
      for (final status in [199, 300, 404]) {
        final bad = ApiClient(
          baseUrl: 'http://frame',
          client: MockClient((_) async => http.Response('', status)),
        );
        await expectLater(bad.rotate(), throwsA(isA<ApiException>()));
      }
    });

    for (final (body, message) in [
      // Settings and actions
      ('{"status":"error","message":"Bad zone"}', 'Bad zone'),
      // The password gate and WiFi modes
      ('{"error":"authentication required"}', 'authentication required'),
      // The web server's own refusals
      ('Invalid JSON', 'Invalid JSON'),
      ('', 'the frame answered with HTTP 418'),
      ('{"status":"error"}', 'the frame answered with HTTP 418'),
      ('{"message":"","error":"Why"}', 'Why'),
      ('<html>Teapot</html>', 'the frame answered with HTTP 418'),
      ('[1]', '[1]'),
    ]) {
      test('a refusal with "$body" says "$message"', () {
        expect(ApiException(418, body).toString(), message);
      });
    }
  });

  group('parseRetryAfter', () {
    for (final (input, expected) in [
      ('30', const Duration(seconds: 30)),
      (' 5 ', const Duration(seconds: 5)),
      ('0', Duration.zero),
      ('-1', null),
      ('Wed, 21 Oct 2015 07:28:00 GMT', null),
      ('', null),
      (null, null),
    ]) {
      test('"$input" -> $expected', () {
        expect(parseRetryAfter(input), expected);
      });
    }
  });

  group('URLs', () {
    test('image URLs encode the file path as a query parameter', () {
      expect(
        api.getImageUrl('My Album/a b.jpg'),
        'http://frame:8080/api/image?filepath=My+Album%2Fa+b.jpg',
      );
    });

    test('dispose closes the underlying client', () async {
      var closed = false;
      final inner = _ClosingClient(() => closed = true);
      ApiClient(baseUrl: 'http://frame', client: inner).dispose();
      expect(closed, isTrue);
      closed = false;
      ApiClient(
        baseUrl: 'http://frame',
        password: 'pw',
        client: inner,
      ).dispose();
      expect(closed, isTrue);
    });
  });
}

class _ClosingClient extends http.BaseClient {
  _ClosingClient(this.onClose);

  final void Function() onClose;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      throw UnimplementedError();

  @override
  void close() => onClose();
}

/// Like a real one, it sends nothing once closed.
class _FrameClient extends http.BaseClient {
  final requests = <String>[];
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (closed) throw http.ClientException('Client is already closed.');
    requests.add(request.url.path);
    return http.StreamedResponse(Stream.value(utf8.encode('{}')), 200);
  }

  @override
  void close() => closed = true;
}
