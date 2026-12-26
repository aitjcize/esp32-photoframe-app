import 'dart:async';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/services/api_client.dart';
import 'package:esp32_photoframe_app/services/frame_http_client.dart';
import 'package:esp32_photoframe_app/services/server_client.dart';
import 'package:esp32_photoframe_app/services/wifi_binding.dart';
import 'package:esp32_photoframe_app/widgets/now_showing.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import 'support/fake_frame.dart';
import 'support/fake_server.dart';
import 'support/harness.dart';

const _route = 'http://nas.local:9607/api/devices/7/frame';

void main() {
  late FakeFrame frame;
  late FakeServer server;
  late ServerProvider signedIn;

  /// Whether the phone is on the frame's network
  late bool home;

  /// Who has the frame's address there: the frame, or something else
  late Future<http.Response> Function(http.Request) atAddress;

  /// What went to that address
  late List<http.Request> direct;

  Future<void> signIn() async {
    signedIn = ServerProvider(client: server.client);
    addTearDown(signedIn.dispose);
    await signedIn.connect('nas.local:9607', 'admin', 'pw');
    server.calls.clear();
  }

  setUp(() async {
    resetStorage();
    frame = FakeFrame(password: 'pw');
    home = false;
    atAddress = frame.handle;
    direct = [];
    server = FakeServer()
      ..frames = [
        {'id': 7, 'name': 'Study', 'host': 'frame', 'frame_id': 'aa:bb:cc'},
      ]
      ..reaches = {
        // With the password it keeps for the frame
        7: (r) => frame.handle(r..headers.addAll(frameAuthHeaders('pw'))),
      };
    await signIn();
  });

  http.Client phone() => MockClient((request) async {
    if (request.url.host != 'frame') {
      return http.Response.fromStream(await server.client.send(_copy(request)));
    }
    if (!home) throw NotConnectedException('no route', request.url);
    direct.add(request);
    return atAddress(request);
  });

  DeviceProvider provider() {
    final provider = DeviceProvider(
      apiClientFactory: ({required baseUrl, required password}) =>
          ApiClient(baseUrl: baseUrl, password: password, client: phone()),
      wifiBinding: WifiBinding((_) async {}),
      hotspotWifi: FakeHotspotWifi(),
    )..findServerRoute = signedIn.routeTo;
    addTearDown(provider.dispose);
    return provider;
  }

  const saved = Device(
    name: 'Study',
    host: 'frame',
    password: 'pw',
    id: 'aa:bb:cc',
  );

  Iterable<String> passedOn() =>
      server.calls.where((c) => c.contains('/frame/'));

  test('at home the frame is reached directly', () async {
    home = true;
    final p = provider();
    await p.connectToDevice(saved);
    await settle();
    expect(p.throughServer, isFalse);
    expect(p.frameHost, 'frame');
    expect(p.apiClient!.baseUrl, 'http://frame:80');
    expect(passedOn(), isEmpty);
  });

  test('away from home it is reached through the server', () async {
    final p = provider();
    final info = await p.connectToDevice(saved);
    await settle();
    expect(info.deviceId, 'aa:bb:cc');
    expect(p.throughServer, isTrue);
    expect(p.frameHost, isEmpty, reason: "the server's is not the frame's");
    expect(p.apiClient!.baseUrl, _route);
    expect(p.config, isNotNull);
    expect(p.needsPassword, isFalse);

    await p.apiClient!.uploadImage('Trips', Uint8List.fromList([1]), 'a.png');
    expect(frame.uploads.single.album, 'Trips');
    expect(p.apiClient!.getImageUrl('Trips/a.png'), startsWith('$_route/api/'));
    expect(
      p.apiClient!.imageHeaders['authorization'],
      startsWith('Bearer '),
      reason: 'the image widgets fetch from the server too',
    );
  });

  test('with no server, nothing is asked beyond the request itself', () async {
    home = true;
    final p = provider()..findServerRoute = (_) => null;
    await p.connectToDevice(saved);
    expect(
      direct.first.headers['authorization'],
      isNotNull,
      reason: 'no probe before it',
    );
  });

  test('a frame that nobody reaches is not connected to', () async {
    server.reaches = {};
    final p = provider();
    await expectLater(
      p.connectToDevice(saved),
      throwsA(isA<NotConnectedException>()),
    );
    expect(p.throughServer, isFalse);
  });

  test('an older server passes nothing on', () async {
    server.passesOn = false;
    await expectLater(
      provider().connectToDevice(saved),
      throwsA(isA<NotConnectedException>()),
    );
  });

  test('a frame the server does not know is not looked for there', () async {
    const other = Device(name: 'Hall', host: 'frame', id: 'dd:ee:ff');
    await expectLater(
      provider().connectToDevice(other),
      throwsA(isA<NotConnectedException>()),
    );
    expect(passedOn(), isEmpty);
  });

  test("the server's wrong password is said, not asked for here", () async {
    server.reaches = {
      7: (_) async => http.Response('{"error":"its password"}', 409),
    };
    final p = provider();
    await expectLater(
      p.connectToDevice(saved),
      throwsA(
        isA<ApiException>().having((e) => e.message, 'text', 'its password'),
      ),
    );
    expect(p.needsPassword, isFalse);
  });

  test('something else at its address elsewhere gets no password', () async {
    home = true;
    for (final answer in [
      http.Response('<html>Router</html>', 200),
      http.Response('{"device_id":"99:99:99"}', 200),
      http.Response('no', 404),
      http.Response('{}', 200),
      http.Response('<html>Sign in to your router</html>', 401),
    ]) {
      atAddress = (_) async => answer;
      final p = provider();
      await p.connectToDevice(saved);
      expect(p.throughServer, isTrue);
    }
    expect(direct, isNotEmpty);
    expect(direct.every((r) => r.headers['authorization'] == null), isTrue);
  });

  test('nor does another frame there while this one sleeps', () async {
    home = true;
    server
      ..reaches = {}
      ..frames = [
        {'id': 7, 'name': 'S', 'host': 'frame', 'frame_id': 'own'},
      ];
    atAddress = FakeFrame().handle;
    final p = provider();
    await expectLater(
      p.connectToDevice(
        const Device(name: 'S', host: 'frame', password: 'pw', id: 'own'),
      ),
      throwsA(isA<NotConnectedException>()),
    );
    expect(direct.every((r) => r.headers['authorization'] == null), isTrue);
  });

  test('a new frame at the address of an old one is taken', () async {
    // Neither here nor on the server is the old one left
    home = true;
    final info = await provider().connectToDevice(
      const Device(name: 'Old', host: 'frame', password: 'pw', id: 'old'),
    );
    expect(info.deviceId, 'aa:bb:cc');
  });

  test('a saved login that is still being read is waited for', () async {
    final starting = ServerProvider(client: server.client);
    addTearDown(starting.dispose);
    expect(starting.isConnected, isFalse);
    final p = provider()..findServerRoute = starting.routeTo;
    final listed = starting.reachable([saved]);
    await p.connectToDevice(saved);
    expect(p.throughServer, isTrue);
    expect(await listed, {saved});
  });

  test('leaving home, the next request goes through the server', () async {
    home = true;
    final p = provider();
    await p.connectToDevice(saved);
    await settle();
    home = false;
    await p.apiClient!.rotate();
    expect(p.throughServer, isTrue);
    expect(frame.requestsTo('POST', '/api/rotate'), hasLength(1));
  });

  test('the frame stays online, and is reached directly once home again', () {
    fakeAsync((async) {
      signIn();
      async.elapse(const Duration(seconds: 1));
      home = true;
      final p = provider();
      p.connectToDevice(saved);
      async.elapse(const Duration(seconds: 1));
      home = false;
      async.elapse(const Duration(minutes: 2));
      expect(p.throughServer, isTrue);
      expect(p.deviceOffline, isFalse);
      home = true;
      async.elapse(const Duration(seconds: 31));
      expect(p.throughServer, isFalse);
      expect(p.deviceOffline, isFalse);
      p.disconnect();
    });
  });

  test('a request keeps to the credentials of where it goes', () async {
    final seen = <http.Request>[];
    final api =
        ApiClient(
            baseUrl: 'http://frame',
            password: 'pw',
            client: MockClient((r) async {
              seen.add(r);
              return http.Response('{}', 200);
            }),
          )
          ..route = ServerRoute(
            baseUrl: _route,
            headers: () => {'authorization': 'Bearer login'},
          );
    expect(api.throughServer, isFalse);
    await api.rotate();
    api.baseUrl = _route;
    expect(api.throughServer, isTrue);
    await api.rotate();
    // Still known, for a request that set out before
    api.baseUrl = 'http://frame';
    await api.rotate();
    expect(
      [for (final r in seen) r.headers['authorization']!.split(' ').first],
      ['Basic', 'Bearer', 'Basic'],
    );
    expect(seen[1].followRedirects, isFalse);
  });

  test('a login that ended is not a refused frame password', () async {
    final p = provider();
    await p.connectToDevice(saved);
    await settle();
    server.tokens.clear();
    await expectLater(
      p.apiClient!.rotate(),
      throwsA(isA<ServerSignedOutException>()),
    );
    expect(p.needsPassword, isFalse);
  });

  test('changing the password through the server keeps both in step', () async {
    var kept = 'pw';
    server.reaches = {
      7: (r) async {
        final answer = await frame.handle(
          r..headers.addAll(frameAuthHeaders(kept)),
        );
        kept = frame.password;
        return answer;
      },
    };
    final p = provider();
    await p.connectToDevice(saved);
    await settle();
    await p.changeFramePassword('new');
    expect(frame.password, 'new');
    expect(p.device!.password, 'new');
    expect(p.throughServer, isTrue);
    home = true;
    await p.connectToDevice(p.device!);
    expect(p.throughServer, isFalse);
  });

  test('a password change without an answer is not taken for done', () async {
    server.reaches = {
      7: (r) async {
        if (r.method == 'PATCH') throw http.ClientException('gone');
        return frame.handle(r..headers.addAll(frameAuthHeaders('pw')));
      },
    };
    final p = provider();
    await p.connectToDevice(saved);
    await settle();
    await expectLater(
      p.changeFramePassword('new'),
      throwsA(isA<FramePasswordException>()),
    );
    expect(p.device!.password, 'pw');
  });

  testWidgets('the frame page says that it goes through the server', (
    tester,
  ) async {
    late DeviceProvider p;
    await tester.runAsync(() async {
      p = provider();
      await p.connectToDevice(saved);
    });
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: p,
        child: MaterialApp(
          home: Scaffold(body: NowShowing(onNext: () {}, busy: false)),
        ),
      ),
    );
    expect(find.text('On the frame now, through your server'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    p.disconnect();
  });

  test('the server tells which frames it reaches', () async {
    const hall = Device(name: 'Hall', host: 'hall', id: 'dd:ee:ff');
    const lost = Device(name: 'Lost', host: 'lost', id: '11:22:33');
    server.frames = [
      ...server.frames,
      {'id': 8, 'name': 'Hall', 'host': 'hall', 'frame_id': 'dd:ee:ff'},
    ];
    expect(await signedIn.reachable([saved, hall, lost]), {saved});
    await signedIn.disconnect();
    expect(await signedIn.reachable([saved]), isEmpty);
    expect(signedIn.routeTo(saved), isNull);
  });
}

http.Request _copy(http.Request r) => http.Request(r.method, r.url)
  ..headers.addAll(r.headers)
  ..bodyBytes = r.bodyBytes;
