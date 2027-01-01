import 'dart:async';

import 'package:esp32_photoframe_app/models/bluetooth_wake.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/models/server.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/bluetooth_wake_dialog.dart';
import 'package:esp32_photoframe_app/screens/server_screen.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:esp32_photoframe_app/services/server_client.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_ble/universal_ble.dart';

import 'support/fake_ble.dart';
import 'support/fake_frame.dart';
import 'support/fake_server.dart';
import 'support/harness.dart';

const _mac = 'AA:BB:CC:DD:EE:FF';
const _hall = Device(name: 'Hall', host: 'hall.local', id: 'aabbccd1a2b3');

void main() {
  late FakeServer server;

  setUp(() {
    resetStorage();
    server = FakeServer();
  });

  ServerProvider create() =>
      ServerProvider(client: server.client, now: () => server.now);

  Future<ServerProvider> connected() async {
    final provider = create();
    await provider.connect('nas.local', 'admin', 'pw');
    server.calls.clear();
    return provider;
  }

  Matcher fails(String message) => throwsA(
    isA<ServerException>().having((e) => e.message, 'message', message),
  );

  test('addresses as people type them', () {
    String? parsed(String typed) => parseServerAddress(typed)?.toString();
    expect(parsed(' homeassistant.local '), 'http://homeassistant.local:9607');
    expect(parsed('192.168.0.2:9608'), 'http://192.168.0.2:9608');
    expect(parsed('http://nas.local/'), 'http://nas.local');
    expect(parsed('https://frames.example/pf/'), 'https://frames.example/pf');
    for (final bad in [
      '',
      'http://',
      'ftp://nas',
      'my nas',
      'http://a:b@nas',
    ]) {
      expect(parsed(bad), isNull, reason: bad);
    }
  });

  test('frames are matched by ID, and by address only without one', () {
    const a = ServerFrame(id: 1, name: 'A', host: '10.0.0.1', frameId: 'a');
    const old = ServerFrame(id: 2, name: 'Old', host: 'Hall.local:80');
    int? match(List<ServerFrame> frames, String id, String host) =>
        matchServerFrame(frames, frameId: id, host: host)?.id;
    expect(match([old, a], 'a', 'hall.local'), 1);
    expect(match([old, a], 'b', 'hall.local'), 2);
    expect(match([a], '', '10.0.0.1'), 1);
    // Another frame has the address now
    expect(match([a], 'b', '10.0.0.1'), isNull);
    expect(match([old, old], '', 'hall.local'), isNull);
    expect(
      match([const ServerFrame(id: 3, name: '', host: '')], '', ''),
      isNull,
    );
  });

  test('a name tells a frame only without an ID or address in its way', () {
    const known = ServerFrame(id: 1, name: 'Hall', host: '10.0.0.1');
    const other = ServerFrame(id: 2, name: 'Den', host: '10.0.0.2');
    const named = ServerFrame(id: 3, name: 'Hall', host: 'x', frameId: 'c');
    int? match(List<ServerFrame> frames, {String id = '', String? name}) =>
        matchServerFrame(
          frames,
          frameId: id,
          host: 'hall.local',
          name: name ?? 'Hall',
        )?.id;
    expect(match([known, other]), 1);
    expect(match([known, other], name: ''), isNull);
    expect(match([known, named]), isNull);
    expect(match([other, named]), 3);
    expect(match([other, named], id: 'a'), isNull);
    expect(match([known, other], id: 'a'), 1);
  });

  test('the picture last sent to a frame is read, if one was kept', () async {
    server.frames = [
      {'id': 1, 'name': 'A', 'host': 'a', 'picture_at': '2027-01-01T08:00:00Z'},
      {'id': 2, 'name': 'B', 'host': 'b'},
    ];
    server.pictures = {
      1: [1, 2, 3],
    };
    final provider = await connected();
    final [a, b] = await provider.frames();
    expect(a.pictureAt, DateTime.utc(2027, 1, 1, 8));
    expect(b.pictureAt, isNull);
    expect(await provider.use((c) => c.picture(a)), [1, 2, 3]);
    expect(await provider.use((c) => c.picture(b)), isNull);
    server.tokens.clear();
    await expectLater(
      provider.use((c) => c.picture(a)),
      throwsA(isA<ServerSignedOutException>()),
    );
    expect(provider.needsSignIn, isTrue);
  });

  test('signing in is remembered, the token in secure storage only', () async {
    final provider = await connected();
    expect(provider.isConnected, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('server_address'), 'http://nas.local:9607');
    for (final key in prefs.getKeys()) {
      expect('${prefs.get(key)}', isNot(contains(server.tokens.single)));
    }
    final next = create();
    await next.ready;
    expect((next.isConnected, next.username), (true, 'admin'));
    expect(await next.frames(), isEmpty);
  });

  test('a failed sign-in says why and keeps nothing', () async {
    final provider = create();
    await expectLater(
      provider.connect('nas.local', 'admin', 'no'),
      fails('Wrong username or password.'),
    );
    await expectLater(
      provider.connect('nope.local', 'admin', 'pw'),
      fails("Can't reach your PhotoFrame server at nope.local:9607."),
    );
    server.initialized = false;
    await expectLater(
      provider.connect('nas.local', 'admin', 'pw'),
      throwsA(
        isA<ServerException>().having(
          (e) => e.message,
          'message',
          contains('This server is new'),
        ),
      ),
    );
    expect(provider.address, isNull);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
  });

  test('a login is refreshed once a day, and saved', () async {
    final provider = await connected();
    await provider.frames();
    expect(server.calls, ['GET /api/devices']);

    server.now = server.now.add(const Duration(days: 2));
    server.calls.clear();
    await Future.wait([provider.frames(), provider.frames()]);
    expect(server.calls.where((c) => c.endsWith('refresh')), hasLength(1));
    expect(
      await const FlutterSecureStorage().read(key: 'server_token'),
      server.tokens.last,
    );
  });

  test('a server that cannot refresh still works', () async {
    final provider = await connected();
    server.refreshes = false;
    server.now = server.now.add(const Duration(days: 2));
    expect(await provider.frames(), isEmpty);
    expect(provider.isConnected, isTrue);
  });

  test('an ended login asks to sign in again, at the same address', () async {
    final provider = await connected();
    server.tokens.clear();
    await expectLater(
      provider.frames(),
      throwsA(isA<ServerSignedOutException>()),
    );
    expect((provider.isConnected, provider.needsSignIn), (false, true));
    expect(provider.address.toString(), 'http://nas.local:9607');
    // Nothing more is sent with it
    server.calls.clear();
    await expectLater(provider.frames(), throwsA(isA<ServerException>()));
    expect(server.calls, isEmpty);
  });

  test('an account of the server that ended is not our login', () async {
    final provider = await connected();
    server.remoteError = (401, 'Session expired.');
    await expectLater(
      provider.use(
        (c) => c.remoteAlbums(
          const ServerConnection(id: 3, source: 'immich', name: ''),
        ),
      ),
      throwsA(
        isA<ServerException>()
            .having((e) => e is ServerSignedOutException, 'ours', isFalse)
            .having((e) => e.message, 'message', 'Session expired.'),
      ),
    );
    expect(provider.isConnected, isTrue);
    server.tokens.clear();
    await expectLater(
      provider.use((c) => c.syncStatus(3)),
      throwsA(isA<ServerSignedOutException>()),
    );
  });

  test('an ended login is still ended after a restart', () async {
    final provider = await connected();
    server.tokens.clear();
    await expectLater(provider.frames(), throwsA(anything));
    final next = create();
    await next.ready;
    expect(next.needsSignIn, isTrue);
  });

  test('a sign-in finishing after the server was forgotten changes '
      'nothing', () async {
    final provider = create();
    final gate = Completer<void>();
    server.loginGate = gate.future;
    final late = provider.connect('nas.local', 'admin', 'pw');
    await provider.disconnect();
    gate.complete();
    await late;
    expect(provider.address, isNull);
    final next = create();
    await next.ready;
    expect(next.address, isNull);
  });

  test('signing out does not extend the login first', () async {
    final provider = await connected();
    server.now = server.now.add(const Duration(days: 2));
    await provider.disconnect();
    expect(server.calls, ['DELETE /api/auth/sessions/7']);
  });

  test('a server that is down does not end the login', () async {
    final provider = await connected();
    server.up = false;
    await expectLater(provider.frames(), throwsA(isA<ServerException>()));
    expect(provider.isConnected, isTrue);
  });

  test('says while the server is out of reach, and tells it once', () async {
    final provider = await connected();
    var told = 0;
    provider.addListener(() => told++);
    expect(provider.unreachable, isNull);
    server.up = false;
    for (var i = 0; i < 2; i++) {
      await expectLater(
        provider.frames(),
        throwsA(isA<ServerUnreachableException>()),
      );
    }
    expect(provider.unreachable?.advice, contains('Away from home'));
    expect(told, 1);
    // A refusal is an answer
    server
      ..up = true
      ..wakeError = (504, 'the radio was not found');
    await expectLater(
      provider.use((c) => c.wake(const ServerFrame(id: 1, name: '', host: ''))),
      throwsA(isA<ServerException>()),
    );
    expect((provider.unreachable, told), (null, 2));
    server.up = false;
    await expectLater(provider.frames(), throwsA(isA<ServerException>()));
    await provider.disconnect();
    expect(provider.unreachable, isNull);
  });

  test('a late failure does not count once the server has answered', () async {
    final late = Completer<http.Response>();
    var requests = 0;
    ServerUnreachableException? failure;
    final client = ServerClient(
      address: Uri.parse('http://nas.tail1234.ts.net:9607'),
      client: MockClient(
        (_) async => requests++ == 0 ? late.future : http.Response('[]', 200),
      ),
      onReach: (f) => failure = f,
    );
    final first = expectLater(
      client.frames(),
      throwsA(
        isA<ServerUnreachableException>().having(
          (e) => e.advice,
          'advice',
          contains('Tailscale is on'),
        ),
      ),
    );
    await client.frames();
    late.completeError(http.ClientException('gone'));
    await first;
    expect(failure, isNull);
  });

  test('waiting for a frame does not mean the server is out of reach', () {
    const frame = ServerFrame(id: 1, name: '', host: '');
    fakeAsync((async) {
      Object? error, failure;
      bool? answers;
      final client = ServerClient(
        address: Uri.parse('http://nas.local:9607'),
        client: MockClient((_) => Completer<http.Response>().future),
        onReach: (f) => failure = f,
      );
      client.wake(frame).catchError((Object e) => error = e);
      client.answers(frame).then((up) => answers = up);
      async.elapse(const Duration(minutes: 2));
      expect('$error', 'Your PhotoFrame server took too long.');
      expect(answers, isFalse);
      expect(failure, isNull);
      // Its own list needs nobody else
      client.frames().ignore();
      async.elapse(const Duration(minutes: 1));
      expect(failure, isA<ServerUnreachableException>());
    });
  });

  test('knows which frames said they are up, without asking them', () async {
    const study = Device(name: 'Study', host: '10.0.0.8');
    const old = Device(name: 'Old', host: '10.0.0.7');
    server.frames = [
      {'id': 4, 'name': 'Hall', 'host': _hall.host, 'online': true},
      {'id': 5, 'name': 'Study', 'host': study.host, 'online': false},
      {'id': 6, 'name': 'Old', 'host': old.host},
    ];
    final provider = await connected();
    expect(await provider.reported([_hall, study, old]), {_hall});
    expect(server.calls.where((c) => c.contains('/frame/')), isEmpty);
    await provider.disconnect();
    expect(await provider.reported([_hall]), isEmpty);
  });

  test('signing out forgets the server and ends the session there', () async {
    final provider = await connected();
    await provider.disconnect();
    expect(server.calls, ['DELETE /api/auth/sessions/7']);
    expect(provider.address, isNull);
    expect(
      await const FlutterSecureStorage().read(key: 'server_token'),
      isNull,
    );
    final next = create();
    await next.ready;
    expect(next.address, isNull);
  });

  group('waking a frame', () {
    late FakeBle ble;
    var awake = false;
    var picked = <String>[];

    setUp(() {
      awake = false;
      picked = [];
      ble = FakeBle()..onPress = (_) => awake = true;
      UniversalBle.setInstance(ble);
      server.frames = [
        {
          'id': 4,
          'name': 'Hall',
          'host': '10.0.0.9',
          'frame_id': _hall.id,
          'bt_wake_ready': true,
        },
      ];
      server.onWake = () => awake = true;
    });

    Future<List<bool?>> open(
      WidgetTester tester, {
      String mac = _mac,
      WakeMode mode = WakeMode.pulse,
      ServerProvider? by,
      String name = '',
      bool outOfRange = false,
    }) async {
      final results = <bool?>[];
      final target = (
        frameId: _hall.id,
        mac: mac,
        localId: '',
        mode: mode,
        name: name,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => results.add(
                await showDialog<bool>(
                  context: context,
                  builder: (_) => BluetoothWakeDialog(
                    device: _hall,
                    target: target,
                    isReachable: () async => awake,
                    onWoken: (id) async => picked.add(id),
                    wakeByServer: serverWakeFor(by, _hall, target),
                    outOfRange: outOfRange,
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      return results;
    }

    final wakes = contains('POST /api/devices/4/wake');

    /// The end of a search needs real time too
    Future<void> pass(WidgetTester tester, int seconds) async {
      for (var i = 0; i < seconds * 4; i++) {
        await tester.pump(const Duration(milliseconds: 250));
        await tester.runAsync(() async {});
      }
    }

    testWidgets('uses the phone first, and leaves the server out', (
      tester,
    ) async {
      final provider = await connected();
      expect(await open(tester, by: provider), [true]);
      expect(server.calls, isEmpty);
      expect(picked, [_mac]);
    });

    testWidgets('asks the server when out of range', (tester) async {
      final provider = await connected();
      ble.gone = {_mac};
      expect(await open(tester, by: provider), [true]);
      expect(server.calls, wakes);
      // The phone's radio ID proved nothing
      expect(picked, isEmpty);
    });

    testWidgets('gives a radio four seconds to answer before asking', (
      tester,
    ) async {
      final provider = await connected();
      ble.far = {_mac};
      final results = await open(tester, name: 'Frame 1A2B3', by: provider);
      await tester.pump(const Duration(milliseconds: 1900));
      expect(server.calls, isNot(wakes));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(server.calls, wakes);
      expect(ble.calls, isNot(contains('scan')));
      expect(results, [true]);
    });

    testWidgets('and to be found by its name', (tester) async {
      final provider = await connected();
      await open(tester, mac: '', name: 'Frame 1A2B3', by: provider);
      expect(ble.calls, contains('scan'));
      expect(server.calls, isNot(wakes));
      await pass(tester, 4);
      expect(server.calls, wakes);
      expect(awake, isTrue);
    });

    testWidgets('asks at once when the radio was just listened for in vain', (
      tester,
    ) async {
      final provider = await connected();
      expect(
        await open(tester, name: 'Frame 1A2B3', by: provider, outOfRange: true),
        [true],
      );
      expect(server.calls, wakes);
      expect(ble.calls, isEmpty);
    });

    testWidgets('has the phone try for longer when the server cannot', (
      tester,
    ) async {
      final provider = await connected();
      server.frames.single['bt_wake_ready'] = false;
      final results = await open(
        tester,
        mac: '',
        name: 'Frame 1A2B3',
        by: provider,
      );
      await pass(tester, 5);
      expect(ble.calls.where((c) => c == 'scan'), hasLength(2));
      // Heard at last, long after a brief search has ended
      await pass(tester, 6);
      ble.updateScanResult(BleDevice(deviceId: 'late', name: 'Frame 1A2B3'));
      await pass(tester, 4);
      expect(picked, ['late']);
      expect(results, [true]);
      expect(server.calls, isNot(wakes));
    });

    testWidgets('asks the server with Bluetooth off or refused', (
      tester,
    ) async {
      final provider = await connected();
      ble.on = false;
      expect(await open(tester, by: provider), [true]);
      expect(server.calls, wakes);
    });

    testWidgets('asks the server when this phone has no radio to try', (
      tester,
    ) async {
      final provider = await connected();
      expect(await open(tester, mac: '', by: provider), [true]);
      expect(server.calls, wakes);
      expect(ble.calls, isEmpty);
    });

    testWidgets('never asks it after the phone has signalled the frame', (
      tester,
    ) async {
      final provider = await connected();
      ble.onPress = null;
      ble.losePress = true;
      ble.releaseErrors = 2;
      expect(await open(tester, by: provider), isEmpty);
      expect(ble.calls, contains('withResponse 1'));
      expect(server.calls, isEmpty, reason: 'a second press is a power off');
    });

    // Connecting is the signal there, and may have been made for a moment
    testWidgets('gives a frame woken by its link time to start before '
        'asking', (tester) async {
      final provider = await connected();
      ble.gone = {_mac};
      final results = await open(tester, mode: WakeMode.link, by: provider);
      expect(find.text('Checking if it is starting…'), findsOneWidget);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(server.calls, isEmpty);
      awake = true;
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(results, [true]);
      expect(server.calls, isEmpty);
    });

    testWidgets('asks for a frame its link did not reach', (tester) async {
      final provider = await connected();
      ble.gone = {_mac};
      final results = await open(tester, mode: WakeMode.link, by: provider);
      for (var i = 0; i < 25; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(server.calls, wakes);
      expect(results, [true]);
    });

    testWidgets('has a radio picked when the server cannot wake it', (
      tester,
    ) async {
      final provider = await connected();
      server.frames = [];
      await open(tester, mac: '', by: provider);
      expect(find.text('Scan nearby'), findsOneWidget);
      final wake = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(wake.onPressed, isNull);
    });

    testWidgets('says why neither could', (tester) async {
      final provider = await connected();
      ble.on = false;
      server.wakeError = (504, 'the radio was not found');
      await open(tester, by: provider);
      expect(
        find.text(
          'Turn on Bluetooth and try again.\n\nYour PhotoFrame server could '
          'not wake it either: the radio was not found',
        ),
        findsOneWidget,
      );
      expect(find.text('Try again'), findsOneWidget);
    });

    testWidgets('says first that the server is out of reach', (tester) async {
      final provider = await connected();
      ble.on = false;
      server.up = false;
      await open(tester, by: provider);
      expect(
        find.text(
          "Can't reach your PhotoFrame server at nas.local:9607. Away from "
          'home, use an address that works there, such as its Tailscale name.'
          '\n\nThis phone could not wake the frame by Bluetooth: Turn on '
          'Bluetooth and try again.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('server could not wake'), findsNothing);
    });

    testWidgets('and with no radio to try, just that', (tester) async {
      final provider = await connected();
      server.up = false;
      await open(tester, mac: '', by: provider);
      expect(find.textContaining("Can't reach your"), findsOneWidget);
      expect(find.textContaining('Bluetooth:'), findsNothing);
    });

    testWidgets('is as before for a frame the server cannot wake', (
      tester,
    ) async {
      final provider = await connected();
      server.frames.single['bt_wake_ready'] = false;
      ble.on = false;
      await open(tester, by: provider);
      expect(find.text('Turn on Bluetooth and try again.'), findsOneWidget);
      expect(server.calls, isNot(wakes));
    });

    test(
      'is not offered for a frame in hotspot mode or without a server',
      () async {
        final provider = await connected();
        const target = (
          frameId: '',
          mac: _mac,
          localId: '',
          mode: WakeMode.pulse,
          name: '',
        );
        const hotspot = Device(name: 'H', host: kHotspotHost);
        expect(serverWakeFor(provider, hotspot, target), isNull);
        expect(serverWakeFor(null, _hall, target), isNull);
        expect(serverWakeFor(create(), _hall, target), isNull);
      },
    );
  });

  group('the server screen', () {
    Future<ServerProvider> show(
      WidgetTester tester,
      ServerProvider provider,
    ) async {
      await pumpScreen(
        tester,
        providerFor(FakeFrame()),
        const ServerScreen(),
        server: provider,
      );
      await tester.pumpAndSettle();
      return provider;
    }

    testWidgets('signs in, and shows which frames the server knows', (
      tester,
    ) async {
      await SavedDevices.save([
        _hall.copyWith(password: 'secret'),
        const Device(name: 'Study', host: 'study.local'),
        const Device(name: 'Garden', host: kHotspotHost),
      ]);
      server.frames = [
        {'id': 1, 'name': 'Study', 'host': 'study.local'},
      ];
      await show(tester, create());
      Finder field(String label) => find.widgetWithText(TextField, label);
      await tester.enterText(field('Server address'), 'nas.local');
      await tester.enterText(field('Username'), 'admin');
      await tester.enterText(field('Password'), 'wrong');
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await tester.pumpAndSettle();
      expect(find.text('Wrong username or password.'), findsOneWidget);
      await tester.enterText(field('Password'), 'pw');
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await tester.pumpAndSettle();

      expect(find.text('Signed in as admin'), findsOneWidget);
      expect(find.text('On this server'), findsOneWidget);
      expect(find.text('Not on this server'), findsOneWidget);
      // Out of the server's reach
      expect(find.text('Garden'), findsNothing);

      await tester.tap(find.text('Add to server'));
      await tester.pumpAndSettle();
      final added = server.bodies.whereType<Map>().last;
      expect(added, {'host': 'hall.local', 'http_password': 'secret'});
    });

    testWidgets('says what to do with a frame the server did not reach', (
      tester,
    ) async {
      await SavedDevices.save([_hall]);
      server.unreachedFrames = true;
      await show(tester, await connected());
      await tester.tap(find.text('Add to server'));
      await tester.pumpAndSettle();
      expect(find.textContaining('choose Read its settings'), findsOneWidget);
      // Where it says
      await tester.tap(find.text('On this server'));
      await tester.pumpAndSettle();
      expect(find.text('Read its settings'), findsOneWidget);
    });

    testWidgets('suggests the add-on when it answers', (tester) async {
      server = FakeServer(host: 'homeassistant.local');
      await show(tester, create());
      expect(find.text('homeassistant.local:9607'), findsWidgets);
      final address = tester.widget<TextField>(find.byType(TextField).first);
      expect(address.controller!.text, 'homeassistant.local:9607');
    });

    testWidgets('asks to sign in again when the login has ended', (
      tester,
    ) async {
      final provider = await connected();
      server.tokens.clear();
      await show(tester, provider);
      expect(find.textContaining('login to the server has ended'), findsOne);
      final address = tester.widget<TextField>(find.byType(TextField).first);
      expect(address.controller!.text, 'http://nas.local:9607');
      await tester.tap(find.text('Forget this server'));
      await tester.pumpAndSettle();
      expect(provider.address, isNull);
    });
  });
}
