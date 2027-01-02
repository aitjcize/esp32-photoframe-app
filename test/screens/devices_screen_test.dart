import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:esp32_photoframe_app/models/bluetooth_wake.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/devices_screen.dart';
import 'package:esp32_photoframe_app/screens/provisioning_screen.dart';
import 'package:esp32_photoframe_app/screens/server_screen.dart';
import 'package:esp32_photoframe_app/screens/wifi_qr_scan_screen.dart';
import 'package:esp32_photoframe_app/services/frame_details.dart';
import 'package:esp32_photoframe_app/services/frame_pictures.dart';
import 'package:esp32_photoframe_app/services/hotspot_wifi.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:esp32_photoframe_app/services/wifi_qr.dart';
import 'package:esp32_photoframe_app/widgets/frame_picture.dart';
import 'package:esp32_photoframe_app/widgets/frame_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_ble/universal_ble.dart';

import '../support/fake_ble.dart';
import '../support/fake_discovery.dart';
import '../support/fake_frame.dart';
import '../support/fake_server.dart';
import '../support/harness.dart';

void main() {
  late FakeFrame frame;
  late FakeDiscovery discovery;
  late DeviceProvider provider;
  ServerProvider? server;

  const discovered = Device(name: 'Frame', host: 'frame');

  setUp(() {
    resetStorage();
    server = null;
    frame = FakeFrame(deviceName: 'Living room');
    discovery = FakeDiscovery();
  });

  /// Saved frames, as an earlier session left them.
  void saved(List<Device> devices, {Map<String, String> passwords = const {}}) {
    resetStorage({
      'saved_devices': [for (final d in devices) jsonEncode(d.toJson())],
    });
    // A copy: the fake storage writes into it
    FlutterSecureStorage.setMockInitialValues({...passwords});
  }

  Future<void> open(WidgetTester tester, {HotspotWifi? hotspotWifi}) async {
    provider = providerFor(frame, hotspotWifi: hotspotWifi);
    await pumpScreen(
      tester,
      provider,
      DevicesScreen(createDiscovery: () => discovery),
      server: server,
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('with nothing found it offers manual entry', (tester) async {
    await open(tester);
    expect(discovery.scans, 1);
    expect(find.text('No frames here yet'), findsOneWidget);
    expect(find.text('Enter an address'), findsOneWidget);
    expect(find.text('Found nearby'), findsNothing);
  });

  testWidgets('lists discovered frames that are not saved yet', (tester) async {
    saved([const Device(name: 'Study', host: 'study.local')]);
    discovery.found = [
      const Device(name: 'Study', host: 'study.local'),
      const Device(name: 'Hall', host: 'hall.local', port: 8080),
    ];
    discovery.online = {'study.local'};
    await open(tester);
    expect(find.text('Found nearby'), findsOneWidget);
    expect(find.text('Study'), findsOneWidget); // once: saved, not repeated
    expect(find.text('hall.local:8080'), findsOneWidget);
    // The saved frame answered the online check.
    expect(find.text('Online'), findsOneWidget);
    expect(discovery.onlineChecks.single.single.host, 'study.local');
  });

  testWidgets('a frame found later shows up', (tester) async {
    await open(tester);
    discovery.announce(const Device(name: 'Late', host: 'late.local'));
    await tester.pumpAndSettle();
    expect(find.text('Late'), findsOneWidget);
  });

  testWidgets('a saved frame that does not answer shows as offline', (
    tester,
  ) async {
    saved([const Device(name: 'Study', host: 'study.local')]);
    await open(tester);
    expect(find.text('Asleep or offline'), findsOneWidget);
  });

  group('pictures', () {
    const study = Device(name: 'Study', host: 'study.local', id: 'aabbcc');
    final served = DateTime.utc(2026, 1, 1, 8);
    final sent = Uint8List.fromList([...tinyPng, 1]);
    late FakeServer fake;

    Uint8List? shown(WidgetTester tester, String name) =>
        tester.widget<FrameTile>(find.widgetWithText(FrameTile, name)).picture;

    setUp(() {
      saved([study]);
      fake = FakeServer()
        ..frames = [
          {
            'id': 4,
            'name': 'Study',
            'host': '10.0.0.4',
            'frame_id': 'aabbcc',
            // Finer than the time a file is kept with
            'picture_at': served
                .add(const Duration(milliseconds: 123, microseconds: 456))
                .toIso8601String(),
          },
        ]
        ..pictures = {4: sent};
    });

    Future<void> openSignedIn(WidgetTester tester) async {
      server = ServerProvider(client: fake.client, now: () => fake.now);
      await server!.connect('nas.local', 'admin', 'pw');
      await open(tester);
    }

    testWidgets('hang once a sleeping frame is added from the server', (
      tester,
    ) async {
      saved([]);
      frame.unreachable = true;
      fake.frames = [
        ...fake.frames,
        {'id': 5, 'name': 'Hall', 'host': 'hall.local:8080', 'frame_id': 'dd'},
        {'id': 6, 'name': 'Bath', 'host': 'bath.local'},
        // Found by itself, too
        {'id': 7, 'name': 'Frame', 'host': 'frame'},
      ];
      discovery = FakeDiscovery(found: const [discovered]);
      await openSignedIn(tester);
      expect(find.text('No frames here yet'), findsOne);
      expect(find.text('On your server'), findsOne);
      expect(find.text('Add'), findsNWidgets(3));
      await tapAndSettle(
        tester,
        find.descendant(
          of: find.widgetWithText(ListTile, 'Study'),
          matching: find.text('Add'),
        ),
      );
      expect(shown(tester, 'Study'), sent);
      expect(find.text('Add'), findsNWidgets(2));
      await tapAndSettle(tester, find.text('Add all'));
      expect(find.text('On your server'), findsNothing);
      expect(find.byType(FrameTile), findsNWidgets(3));
      final hall = (await SavedDevices.load()).firstWhere(
        (d) => d.name == 'Hall',
      );
      expect((hall.host, hall.port, hall.id), ('hall.local', 8080, 'dd'));
    });

    testWidgets('come with a notice while the server is out of reach', (
      tester,
    ) async {
      await openSignedIn(tester);
      final notice = find.textContaining("Can't reach your PhotoFrame server");
      expect(notice, findsNothing);
      fake.up = false;
      await expectLater(server!.frames(), throwsA(anything));
      await tester.pumpAndSettle();
      expect(notice, findsOneWidget);
      // Asked again by itself, also with a frame online
      discovery.online = {'study.local'};
      discovery.startOnlineCheck(const [study]);
      await tester.pumpAndSettle();
      expect(notice, findsOneWidget);
      await tapAndSettle(tester, notice);
      expect(find.byType(ServerScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      fake.up = true;
      discovery.startOnlineCheck(const [study]);
      await tester.pumpAndSettle();
      expect(notice, findsNothing);
    });

    testWidgets("are not offered from a server that isn't used any more", (
      tester,
    ) async {
      saved([]);
      await openSignedIn(tester);
      expect(find.text('On your server'), findsOne);
      await server!.disconnect();
      await tester.pumpAndSettle();
      expect(find.text('On your server'), findsNothing);
      fake.host = 'other.local';
      await server!.connect('other.local', 'admin', 'pw');
      await tester.pumpAndSettle();
      expect(find.text('On your server'), findsNothing);
    });

    testWidgets('take the shape of the panel, as the server knows it', (
      tester,
    ) async {
      double? shape() => tester
          .widget<FrameTile>(find.widgetWithText(FrameTile, 'Study'))
          .shape;
      fake.frames.single.addAll({
        'width': 800,
        'height': 480,
        'orientation': 'portrait',
      });
      await openSignedIn(tester);
      expect(shape(), 0.6);
      // Also when the server isn't there
      final prefs = await SharedPreferences.getInstance();
      expect(SavedDevices.shape(prefs, study), 0.6);
    });

    testWidgets('that were never seen are said to be missing', (tester) async {
      await open(tester);
      expect(find.text(noPictureYet), findsOneWidget);
    });

    testWidgets('of sleeping frames come from the server', (tester) async {
      await openSignedIn(tester);
      expect(shown(tester, 'Study'), sent);
      expect(find.text(noPictureYet), findsNothing);
      final kept = await FramePictures.load(study);
      expect(kept?.picture, sent);
      expect(kept?.at.toUtc(), served);
      // Not fetched again while the server has no newer one
      fake.calls.clear();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(fake.calls, ['GET /api/devices']);
    });

    testWidgets('seen since the server sent one stay', (tester) async {
      await FramePictures.save(
        study,
        tinyPng,
        at: served.add(const Duration(minutes: 1)),
      );
      await openSignedIn(tester);
      expect(shown(tester, 'Study'), tinyPng);
      expect(fake.calls, isNot(contains('GET /api/devices/4/picture')));
    });

    testWidgets('of the frame itself win over a late one from the server', (
      tester,
    ) async {
      final late = Completer<void>();
      fake.picturesGate = late.future;
      discovery.online = {'study.local'};
      final own = Completer<Uint8List>();
      discovery.pictures['study.local'] = own.future;
      await openSignedIn(tester);
      expect(fake.calls, contains('GET /api/devices/4/picture'));
      own.complete(tinyPng);
      await tester.pumpAndSettle();
      expect(shown(tester, 'Study'), tinyPng);
      late.complete();
      await tester.pumpAndSettle();
      expect(shown(tester, 'Study'), tinyPng);
      expect((await FramePictures.load(study))?.picture, tinyPng);
    });

    for (final frameFirst in [true, false]) {
      testWidgets('are not the last ones of a frame still drawing the next, '
          'told ${frameFirst ? 'before' : 'after'} the server', (tester) async {
        final at = DateTime.now().subtract(const Duration(seconds: 20));
        fake.frames.single['picture_at'] = at.toUtc().toIso8601String();
        final late = Completer<void>(), own = Completer<Uint8List>();
        fake.picturesGate = late.future;
        discovery.online = {'study.local'};
        discovery.pictures['study.local'] = own.future;
        await openSignedIn(tester);
        void tellOwn() => own.complete(tinyPng);
        for (final tell in [
          if (frameFirst) tellOwn,
          late.complete,
          if (!frameFirst) tellOwn,
        ]) {
          tell();
          await tester.pumpAndSettle();
        }
        expect(shown(tester, 'Study'), sent);
        expect((await FramePictures.load(study))?.picture, sent);
      });
    }

    testWidgets('are done without when the server fails', (tester) async {
      fake.failing.add('GET /api/devices');
      await openSignedIn(tester);
      expect(shown(tester, 'Study'), isNull);
      expect(tester.takeException(), isNull);
    });
  });

  group('the firmware version', () {
    const study = Device(name: 'Study', host: 'study.local', id: 'aabbcc');
    late FakeServer fake;

    setUp(() {
      saved([study]);
      fake = FakeServer();
    });

    DateTime ago(Duration time) => DateTime.now().subtract(time);

    Future<void> openSignedIn(
      WidgetTester tester,
      String version, {
      String when = 'seen_at',
    }) async {
      fake.frames = [
        {
          'id': 4,
          'name': 'Study',
          'host': '10.0.0.4',
          'frame_id': 'aabbcc',
          'firmware_version': version,
          when: ago(const Duration(hours: 1)).toUtc().toIso8601String(),
        },
      ];
      server = ServerProvider(client: fake.client, now: () => fake.now);
      await server!.connect('nas.local', 'admin', 'pw');
      await open(tester);
    }

    Future<String?> kept() async => SavedDevices.firmware(
      await SharedPreferences.getInstance(),
      study,
    )?.version;

    Future<void> keep(String version, Duration told) =>
        SavedDevices.rememberFirmware(
          study,
          FrameFirmware.of(version, ago(told))!,
        );

    testWidgets('of a frame that is up shows and is kept', (tester) async {
      discovery
        ..online = {'study.local'}
        ..versions['study.local'] = 'v2.28.0';
      await open(tester);
      expect(find.text('v2.28.0'), findsOne);
      expect(find.bySemanticsLabel(RegExp('Firmware v2.28.0')), findsOne);
      expect(await kept(), 'v2.28.0');
    });

    testWidgets('of one asleep is what it said last', (tester) async {
      await keep('v2.27.0', const Duration(days: 30));
      await open(tester);
      expect(find.text('v2.27.0'), findsOne);
    });

    testWidgets('of one asleep comes from the server', (tester) async {
      await keep('v2.27.0', const Duration(hours: 5));
      await openSignedIn(tester, 'v2.28.0');
      expect(find.text('v2.28.0'), findsOne);
      expect(await kept(), 'v2.28.0');
    });

    testWidgets('comes from a server that only dates the battery', (
      tester,
    ) async {
      await openSignedIn(tester, 'v2.28.0', when: 'battery_reported_at');
      expect(find.text('v2.28.0'), findsOne);
    });

    testWidgets('seen since beats the server', (tester) async {
      await keep('v2.28.0', const Duration(minutes: 5));
      await openSignedIn(tester, 'v2.27.0');
      expect(find.text('v2.28.0'), findsOne);
      expect(find.text('v2.27.0'), findsNothing);
    });

    testWidgets('the server does not know leaves the one kept', (tester) async {
      await keep('v2.27.0', const Duration(hours: 5));
      await openSignedIn(tester, '');
      expect(find.text('v2.27.0'), findsOne);
    });

    testWidgets('is on the right of the battery', (tester) async {
      await keep('v2.27.0', const Duration(hours: 5));
      await SavedDevices.rememberBattery(
        study,
        FrameBattery.of(60, false, ago(const Duration(hours: 5))),
      );
      await open(tester);
      final tile = tester.getRect(find.byType(FrameTile));
      final battery = tester.getRect(find.text('60%'));
      final version = tester.getRect(find.text('v2.27.0'));
      expect(version.center.dy, closeTo(battery.center.dy, 1));
      expect(version.left, greaterThan(battery.right));
      expect(version.right, closeTo(tile.right - 8, 1));
    });

    testWidgets('and the battery can each be left out', (tester) async {
      await keep('v2.27.0', const Duration(hours: 5));
      await SavedDevices.rememberBattery(
        study,
        FrameBattery.of(60, false, ago(const Duration(hours: 5))),
      );
      await FrameDetail.battery.show(false);
      await open(tester);
      expect(find.text('v2.27.0'), findsOne);
      expect(find.text('60%'), findsNothing);

      Future<void> comeBack() async {
        for (final active in [false, true]) {
          discovery = FakeDiscovery();
          await pumpScreen(
            tester,
            provider,
            DevicesScreen(active: active, createDiscovery: () => discovery),
          );
          await tester.pumpAndSettle();
        }
      }

      await FrameDetail.battery.show(true);
      await FrameDetail.firmware.show(false);
      await comeBack();
      expect(find.text('v2.27.0'), findsNothing);
      expect(find.text('60%'), findsOne);
    });

    testWidgets('a long one fits beside another in very large text', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      saved([study, const Device(name: 'Hall', host: 'hall.local')]);
      await keep('v2.28.0-12-gabcdef0-dirty', const Duration(hours: 5));
      await SavedDevices.rememberBattery(
        study,
        FrameBattery.of(100, false, ago(const Duration(hours: 5))),
      );
      await open(tester);
      // Opening sets a size of its own
      tester.view.physicalSize = const Size(320, 1400);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(FrameTile).first).width, lessThan(160));
      expect(find.text('v2.28.0-12-gabcdef0-dirty'), findsOne);
      expect(tester.takeException(), isNull);
    });
  });

  group('the battery', () {
    const study = Device(name: 'Study', host: 'study.local', id: 'aabbcc');
    late FakeServer fake;

    setUp(() {
      saved([study]);
      fake = FakeServer()
        ..frames = [
          {
            'id': 4,
            'name': 'Study',
            'host': '10.0.0.4',
            'frame_id': 'aabbcc',
            'battery_level': 40,
          },
        ];
    });

    DateTime ago(Duration time) => DateTime.now().subtract(time);

    Future<void> openSignedIn(WidgetTester tester, Duration told) async {
      fake.frames.single['battery_reported_at'] = ago(
        told,
      ).toUtc().toIso8601String();
      server = ServerProvider(client: fake.client, now: () => fake.now);
      await server!.connect('nas.local', 'admin', 'pw');
      await open(tester);
    }

    Future<FrameBattery?> kept() async =>
        SavedDevices.battery(await SharedPreferences.getInstance(), study);

    void tells(int level, {bool charging = false, bool connected = true}) {
      discovery.online = {'study.local'};
      discovery.batteries['study.local'] = BatteryInfo(
        voltage: 3900,
        level: level,
        charging: charging,
        usbConnected: charging,
        batteryConnected: connected,
      );
    }

    testWidgets('of a frame that is up shows and is kept', (tester) async {
      tells(85, charging: true);
      await open(tester);
      expect(find.text('85%'), findsOne);
      expect(find.byIcon(Icons.battery_charging_full), findsOne);
      expect(find.bySemanticsLabel(RegExp('Battery 85%, charging')), findsOne);
      expect((await kept())?.level, 85);
    });

    testWidgets('of one asleep is what it said last, no longer charging', (
      tester,
    ) async {
      await SavedDevices.rememberBattery(
        study,
        FrameBattery.of(60, true, ago(const Duration(hours: 5))),
      );
      await open(tester);
      expect(find.text('60%'), findsOne);
      expect(find.byIcon(Icons.battery_charging_full), findsNothing);
      expect(find.byIcon(Icons.battery_5_bar), findsOne);
    });

    testWidgets('of one asleep comes from the server', (tester) async {
      await SavedDevices.rememberBattery(
        study,
        FrameBattery.of(60, false, ago(const Duration(hours: 5))),
      );
      await openSignedIn(tester, const Duration(hours: 1));
      expect(find.text('40%'), findsOne);
      expect((await kept())?.level, 40);
    });

    testWidgets('that the frame told since beats the server', (tester) async {
      tells(55);
      await openSignedIn(tester, const Duration(hours: 1));
      expect(find.text('55%'), findsOne);
      expect((await kept())?.level, 55);
    });

    testWidgets('the server was told before this phone changes nothing', (
      tester,
    ) async {
      await SavedDevices.rememberBattery(
        study,
        FrameBattery.of(60, false, ago(const Duration(minutes: 5))),
      );
      await openSignedIn(tester, const Duration(hours: 1));
      expect(find.text('60%'), findsOne);
      expect((await kept())?.level, 60);
    });

    testWidgets('fits beside another frame in very large text', (tester) async {
      tester.view.physicalSize = const Size(320, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      saved([study, const Device(name: 'Hall', host: 'hall.local')]);
      tells(100);
      await open(tester);
      expect(find.text('100%'), findsOne);
      expect(tester.takeException(), isNull);
    });

    testWidgets('taken out is forgotten', (tester) async {
      await SavedDevices.rememberBattery(
        study,
        FrameBattery.of(60, false, ago(const Duration(hours: 5))),
      );
      tells(0, connected: false);
      await open(tester);
      expect(find.textContaining('%'), findsNothing);
      expect(await kept(), isNull);
    });

    testWidgets('taken out does not come back from the server', (tester) async {
      final late = Completer<void>();
      fake.framesGate = late.future;
      tells(0, connected: false);
      await openSignedIn(tester, const Duration(hours: 1));
      late.complete();
      await tester.pumpAndSettle();
      expect(fake.calls, contains('GET /api/devices'));
      expect(find.textContaining('%'), findsNothing);
      expect(await kept(), isNull);
    });

    testWidgets('of last week says nothing about now', (tester) async {
      await openSignedIn(tester, const Duration(days: 8));
      expect(find.textContaining('%'), findsNothing);
    });

    testWidgets('is not there on a frame without one', (tester) async {
      tells(0, connected: false);
      await open(tester);
      expect(find.text('Online'), findsOne);
      expect(find.textContaining('%'), findsNothing);
    });

    testWidgets('running low stands out', (tester) async {
      tells(15);
      await open(tester);
      final text = tester.widget<Text>(find.text('15%'));
      final context = tester.element(find.text('15%'));
      expect(text.style?.color, Theme.of(context).colorScheme.error);
    });
  });

  testWidgets('upright pictures hang as wide as the others, and taller', (
    tester,
  ) async {
    Future<Uint8List> png(int width, int height) async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(Colors.teal, BlendMode.src);
      final image = await recorder.endRecording().toImage(width, height);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    }

    const names = ['Wide', 'Upright', 'Tall', 'A name that takes two lines'];
    saved([for (final n in names) Device(name: n, host: '$n.local')]);
    final pngs = (await tester.runAsync(
      () => Future.wait([
        png(500, 300),
        png(300, 400),
        png(300, 500),
        png(500, 300),
      ]),
    ))!;
    for (final (i, n) in names.indexed) {
      await FramePictures.save(
        Device(name: n, host: '$n.local'),
        pngs[i],
        at: DateTime.now(),
      );
    }
    await open(tester);
    await tester.runAsync(() async {
      for (final e in find.byType(Image).evaluate()) {
        await precacheImage((e.widget as Image).image, e);
      }
    });
    await tester.pumpAndSettle();
    Rect framed(String name) => tester.getRect(
      find
          .descendant(
            of: find.descendant(
              of: find.widgetWithText(FrameTile, name),
              matching: find.byType(FramePicture),
            ),
            matching: find.byType(Container),
          )
          .first,
    );
    final wide = framed('Wide'), upright = framed('Upright');
    expect(upright.width, closeTo(wide.width, 1));
    expect(upright.height, greaterThan(wide.height * 1.8));
    expect(upright.top, wide.top);
    // Not without end
    expect(framed('Tall').height, lessThan(wide.width * 1.4));
    // Each hangs right below the one above it
    expect(framed('Tall').left, closeTo(wide.left, 40));
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a found frame connects, saves it under its own name '
      'and opens the gallery', (tester) async {
    discovery.found = [discovered];
    await open(tester);
    final answer = Completer<void>();
    frame.gate = answer.future;
    await tester.tap(find.text('Frame'));
    await tester.pump();
    expect(find.text('Connecting…'), findsOneWidget);
    answer.complete();
    await tester.pumpAndSettle();
    expect(find.text(routeMarker('/frame')), findsOneWidget);
    expect(provider.isConnected, isTrue);
    final saved = await SavedDevices.load();
    expect(saved.single.name, 'Living room');
    expect(saved.single.host, 'frame');
  });

  testWidgets(
    'a frame left while it draws shows the picture in the list then',
    (tester) async {
      saved([const Device(name: 'Study', host: 'frame')]);
      discovery.online = {'frame'};
      await open(tester);
      await tapAndSettle(tester, find.text('Study'));
      final drawn = Completer<void>();
      frame.drawn = drawn.future;
      unawaited(provider.rotateImage());
      await tester.pump();
      discovery = FakeDiscovery()..online = {'frame'};
      GoRouter.of(tester.element(find.text(routeMarker('/frame')))).pop();
      await tester.pumpAndSettle();
      expect(provider.device, isNull);
      Uint8List? shown() =>
          tester.widget<FrameTile>(find.byType(FrameTile)).picture;
      final next = FakeFrame.pictureOf('Default/b.epdgz');
      expect(shown(), isNot(next));
      drawn.complete();
      await tester.pumpAndSettle();
      expect(shown(), next);
    },
  );

  testWidgets('a frame with no name keeps the advertised one', (tester) async {
    frame.systemInfo['device_name'] = '';
    discovery.found = [discovered];
    await open(tester);
    await tapAndSettle(tester, find.text('Frame'));
    expect((await SavedDevices.load()).single.name, 'Frame');
  });

  testWidgets('a frame seen before names the button that wakes it', (
    tester,
  ) async {
    frame.systemInfo['wakeup_key_name'] = 'Green Button';
    discovery.found = [discovered];
    await open(tester);
    await tapAndSettle(tester, find.text('Frame'));
    final device = (await SavedDevices.load()).single;
    expect(device.wakeKey, 'Green Button');
    await tester.pumpWidget(const SizedBox());

    saved([device]);
    discovery = FakeDiscovery();
    frame.unreachable = true;
    await open(tester);
    await tapAndSettle(tester, find.text('Living room'));
    expect(find.text("Living room doesn't answer"), findsOneWidget);
    expect(find.textContaining('(Green Button)'), findsOneWidget);
    frame.unreachable = false;
    await tapAndSettle(tester, find.text('Try again'));
    expect(provider.device, device);
  });

  testWidgets('an unreachable frame says so and stays', (tester) async {
    frame.unreachable = true;
    discovery.found = [discovered];
    await open(tester);
    await tapAndSettle(tester, find.text('Frame'));
    expect(
      find.textContaining('asleep or not on your network'),
      findsOneWidget,
    );
    expect(find.text('Connecting…'), findsNothing);
    expect(provider.device, isNull);
    expect(await SavedDevices.load(), isEmpty);
  });

  testWidgets('a hotspot frame opened stays one entry, its hotspot kept '
      '(esp32-photoframe #90)', (tester) async {
    saved(
      [
        const Device(
          name: 'Booth',
          host: kHotspotHost,
          hotspotSsid: 'PhotoFrame - 15790',
        ),
      ],
      passwords: {'hotspot_password:$kHotspotHost:80:PhotoFrame - 15790': 'p'},
    );
    await open(tester);
    await tapAndSettle(tester, find.text('Booth'));
    final devices = await SavedDevices.load();
    expect(devices, hasLength(1));
    expect(
      (devices.single.hotspotSsid, devices.single.hotspotPassword),
      ('PhotoFrame - 15790', 'p'),
    );
  });

  group('a hotspot frame the app could not join (esp32-photoframe #90)', () {
    late FakeHotspotWifi hotspot;
    const booth = Device(
      name: 'Booth',
      host: kHotspotHost,
      hotspotSsid: 'PhotoFrame - 15790',
    );

    setUp(() {
      WifiQrScanScreen.testScanner = (_) => const SizedBox();
      hotspot = FakeHotspotWifi()..joins = false;
      frame.unreachable = true;
      saved(
        [booth],
        passwords: {
          'hotspot_password:$kHotspotHost:80:PhotoFrame - 15790': 'old',
        },
      );
    });
    tearDown(() => WifiQrScanScreen.testScanner = null);

    Future<void> scanned(WidgetTester tester, WifiQr qr) async {
      await open(tester, hotspotWifi: hotspot);
      await tapAndSettle(tester, find.text('Booth'));
      expect(find.text("Couldn't join the frame's hotspot"), findsOneWidget);
      await tapAndSettle(tester, find.text('Scan QR code'));
      Navigator.of(tester.element(find.byType(WifiQrScanScreen))).pop(qr);
      await tester.pumpAndSettle();
    }

    testWidgets('takes its new password from the QR code on its screen', (
      tester,
    ) async {
      await open(tester, hotspotWifi: hotspot);
      await tapAndSettle(tester, find.text('Booth'));
      expect(hotspot.calls, ['join PhotoFrame - 15790 old']);
      await tapAndSettle(tester, find.text('Scan QR code'));
      // Joined with the scanned password, the frame answers
      hotspot.joins = true;
      frame.unreachable = false;
      Navigator.of(tester.element(find.byType(WifiQrScanScreen))).pop(
        const WifiQr(ssid: 'PhotoFrame - 15790', password: 'new', type: 'WPA'),
      );
      await tester.pumpAndSettle();
      expect(hotspot.calls.last, 'join PhotoFrame - 15790 new');
      expect(provider.isConnected, isTrue);
      final devices = await SavedDevices.load();
      expect(devices.single.hotspotPassword, 'new');
    });

    testWidgets('an unnamed entry rescanned becomes the named one, not a '
        'second entry', (tester) async {
      saved([const Device(name: 'Booth', host: kHotspotHost)]);
      await open(tester, hotspotWifi: hotspot);
      await tapAndSettle(tester, find.text('Booth'));
      await tapAndSettle(tester, find.text('Scan QR code'));
      hotspot.joins = true;
      frame.unreachable = false;
      Navigator.of(tester.element(find.byType(WifiQrScanScreen))).pop(
        const WifiQr(ssid: 'PhotoFrame - 15790', password: 'new', type: 'WPA'),
      );
      await tester.pumpAndSettle();
      final devices = await SavedDevices.load();
      expect(devices.map((d) => d.hotspotSsid), ['PhotoFrame - 15790']);
    });

    testWidgets('refuses another frame\'s QR code', (tester) async {
      await scanned(
        tester,
        const WifiQr(ssid: 'PhotoFrame - AAAAA', password: 'x', type: 'WPA'),
      );
      expect(find.textContaining('That QR code is for'), findsOneWidget);
      expect((await SavedDevices.load()).single.hotspotPassword, 'old');
    });

    testWidgets('backing out changes nothing', (tester) async {
      await open(tester, hotspotWifi: hotspot);
      await tapAndSettle(tester, find.text('Booth'));
      await tapAndSettle(tester, find.text('Cancel'));
      expect(find.byType(WifiQrScanScreen), findsNothing);
      expect(provider.device, isNull);
    });
  });

  testWidgets('a hotspot frame saved without its hotspot learns it from its '
      'id (set up from an iPhone)', (tester) async {
    frame.systemInfo['device_id'] = '907069115790';
    saved([const Device(name: 'Booth', host: kHotspotHost)]);
    await open(tester);
    await tapAndSettle(tester, find.text('Booth'));
    expect(
      (await SavedDevices.load()).single.hotspotSsid,
      'PhotoFrame - 15790',
    );
  });

  testWidgets('the phone on another hotspot frame says so, not connecting', (
    tester,
  ) async {
    frame.systemInfo['device_id'] = '907069115790';
    saved(
      [
        const Device(
          name: 'Hall',
          host: kHotspotHost,
          hotspotSsid: 'PhotoFrame - BBBBB',
        ),
      ],
      passwords: {'hotspot_password:$kHotspotHost:80:PhotoFrame - BBBBB': 'b'},
    );
    await open(tester);
    await tapAndSettle(tester, find.text('Hall'));
    expect(
      find.textContaining('The phone is on "PhotoFrame - 15790"'),
      findsOneWidget,
    );
    expect(provider.device, isNull);
  });

  testWidgets('a hotspot frame hiding its id behind its password is still '
      'listed beside a saved one', (tester) async {
    saved([
      const Device(
        name: 'Booth',
        host: kHotspotHost,
        hotspotSsid: 'PhotoFrame - AAAAA',
      ),
    ]);
    discovery.found = [const Device(name: 'PhotoFrame', host: kHotspotHost)];
    await open(tester);
    expect(find.text('PhotoFrame'), findsOneWidget);
  });

  testWidgets('a second hotspot frame is discovered beside a saved one', (
    tester,
  ) async {
    saved([
      const Device(
        name: 'Booth',
        host: kHotspotHost,
        hotspotSsid: 'PhotoFrame - AAAAA',
      ),
    ]);
    discovery.found = [
      const Device(
        name: 'Hall',
        host: kHotspotHost,
        hotspotSsid: 'PhotoFrame - BBBBB',
      ),
    ];
    await open(tester);
    expect(find.text('Hall'), findsOneWidget);
  });

  testWidgets('a hotspot frame joined but not answering is shown by its '
      'hotspot, and says to wake it (esp32-photoframe #90)', (tester) async {
    frame.unreachable = true;
    saved(
      [
        const Device(
          name: 'Booth',
          host: kHotspotHost,
          hotspotSsid: 'PhotoFrame - 1A2B',
        ),
      ],
      passwords: {'hotspot_password:$kHotspotHost:80:PhotoFrame - 1A2B': 'p'},
    );
    await open(tester);
    await tapAndSettle(tester, find.byTooltip('Options for Booth'));
    expect(find.text('PhotoFrame - 1A2B'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tapAndSettle(tester, find.text('Booth'));
    expect(find.textContaining('Press its button to wake it'), findsOneWidget);
  });

  testWidgets('a lockout says to wait instead of calling it offline', (
    tester,
  ) async {
    frame.failures['GET /api/system-info'] = 429;
    discovery.found = [discovered];
    await open(tester);
    await tapAndSettle(tester, find.text('Frame'));
    expect(find.textContaining('refusing requests'), findsOneWidget);
    expect(find.textContaining('Wait, then try again.'), findsOneWidget);
  });

  group('password', () {
    setUp(() => frame.password = 'pw');

    testWidgets('a protected frame asks for its password, then connects', (
      tester,
    ) async {
      discovery.found = [discovered];
      await open(tester);
      await tapAndSettle(tester, find.text('Frame'));
      expect(find.text('Password required'), findsOneWidget);
      expect(find.textContaining('Frame is password-protected'), findsOne);
      await tester.enterText(find.byType(TextField), 'pw');
      await tapAndSettle(tester, find.text('Connect'));
      expect(find.text(routeMarker('/frame')), findsOneWidget);
      expect((await SavedDevices.load()).single.password, 'pw');
    });

    testWidgets('a wrong password asks again, saying it was rejected', (
      tester,
    ) async {
      discovery.found = [discovered];
      await open(tester);
      await tapAndSettle(tester, find.text('Frame'));
      await tester.enterText(find.byType(TextField), 'nope');
      await tapAndSettle(tester, find.text('Connect'));
      expect(find.textContaining('Frame rejected the password'), findsOne);
      // Submitting from the keyboard works too.
      await tester.enterText(find.byType(TextField), 'pw');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text(routeMarker('/frame')), findsOneWidget);
    });

    testWidgets('cancelling the prompt leaves the frame', (tester) async {
      discovery.found = [discovered];
      await open(tester);
      await tapAndSettle(tester, find.text('Frame'));
      await tapAndSettle(tester, find.text('Cancel'));
      expect(provider.device, isNull);
      expect(find.text('Frame'), findsOneWidget);
    });

    testWidgets('a saved frame connects with its saved password', (
      tester,
    ) async {
      saved(
        [const Device(name: 'Study', host: 'frame')],
        passwords: {'frame_password:frame:80': 'pw'},
      );
      await open(tester);
      await tapAndSettle(tester, find.text('Study'));
      expect(find.text('Password required'), findsNothing);
      expect(find.text(routeMarker('/frame')), findsOneWidget);
    });

    testWidgets('typing a saved frame\'s address reuses its password', (
      tester,
    ) async {
      saved(
        [const Device(name: 'Study', host: 'frame')],
        passwords: {'frame_password:frame:80': 'pw'},
      );
      // A discovered frame hides the manual entry; none here.
      await open(tester);
      await tapAndSettle(tester, find.text('Enter an address'));
      await tester.enterText(find.byType(TextField), ' frame ');
      await tapAndSettle(tester, find.text('Connect'));
      expect(find.text('Password required'), findsNothing);
      expect(provider.device!.password, 'pw');
    });

    testWidgets('typing the address hotspot frames share picks none of them', (
      tester,
    ) async {
      const study = Device(
        name: 'Study',
        host: kHotspotHost,
        hotspotSsid: 'PhotoFrame - AAAAA',
      );
      saved(
        [study],
        passwords: {
          'frame_password:$kHotspotHost:80:${study.hotspotSsid}': 'pw',
        },
      );
      await open(tester);
      await tapAndSettle(tester, find.text('Enter an address'));
      await tester.enterText(find.byType(TextField), kHotspotHost);
      await tapAndSettle(tester, find.text('Connect'));
      expect(
        frame.requests.map((r) => r.headers['authorization']),
        everyElement(isNot(FakeFrame.authHeader('pw'))),
      );
      expect(frame.requests, isNotEmpty);
      expect(provider.device?.hotspotSsid, isNot(study.hotspotSsid));
    });
  });

  testWidgets('manual entry connects to the typed address', (tester) async {
    await open(tester);
    await tapAndSettle(tester, find.text('Enter an address'));
    expect(find.text('Enter its address'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'frame');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text(routeMarker('/frame')), findsOneWidget);
    expect(provider.device!.host, 'frame');
  });

  testWidgets('manual entry with nothing typed does nothing', (tester) async {
    await open(tester);
    await tapAndSettle(tester, find.text('Enter an address'));
    await tapAndSettle(tester, find.text('Connect'));
    expect(frame.requests, isEmpty);
    await tapAndSettle(tester, find.text('Enter an address'));
    await tapAndSettle(tester, find.text('Cancel'));
    expect(frame.requests, isEmpty);
  });

  testWidgets('removing a saved frame forgets it and its password', (
    tester,
  ) async {
    saved(
      [
        const Device(name: 'Study', host: 'study.local'),
        const Device(name: 'Hall', host: 'hall.local'),
      ],
      passwords: {'frame_password:study.local:80': 'pw'},
    );
    await open(tester);
    await tapAndSettle(tester, find.byTooltip('Options for Study'));
    await tapAndSettle(tester, find.text('Remove from this app'));
    expect(find.text('Study'), findsNothing);
    expect(find.text('Hall'), findsOneWidget);
    expect((await SavedDevices.load()).map((d) => d.host), ['hall.local']);
    // The online check now covers what is left.
    expect(discovery.onlineChecks.last.map((d) => d.host), ['hall.local']);
  });

  testWidgets('saved hotspot details can be recovered without connecting', (
    tester,
  ) async {
    await SavedDevices.save([
      const Device(
        name: 'Booth',
        host: kHotspotHost,
        hotspotSsid: 'PhotoFrame - 01ABC',
        hotspotPassword: 'hotspot-secret',
      ),
    ]);
    await open(tester);
    expect(find.text('hotspot-secret'), findsNothing);
    await tapAndSettle(tester, find.byTooltip('Options for Booth'));
    await tapAndSettle(tester, find.text('Show hotspot details'));
    expect(find.text('hotspot-secret'), findsOneWidget);
    expect(frame.requests, isEmpty);
  });

  testWidgets('+ opens setup for a new frame', (tester) async {
    // Setup scans for hotspots straight away; the phone here cannot.
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('wifi_scan'),
      (_) async => 0,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('wifi_scan'),
        null,
      ),
    );
    await open(tester);
    await tapAndSettle(tester, find.byTooltip('Set up a frame'));
    expect(find.byType(ProvisioningScreen), findsOneWidget);

    // A frame setup saved (a standalone hotspot one) is listed on return
    await SavedDevices.addDevice(
      const Device(name: 'Booth', host: kHotspotHost),
    );
    Navigator.of(tester.element(find.byType(ProvisioningScreen))).pop();
    await tester.pumpAndSettle();
    expect(find.text('Booth'), findsOneWidget);
  });

  group('a frame just set up', () {
    Future<void> setUpFrame(WidgetTester tester, String name) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('wifi_scan'),
        (_) async => 0,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('wifi_scan'),
          null,
        ),
      );
      await open(tester);
      await tapAndSettle(tester, find.byTooltip('Set up a frame'));
      tester
          .widget<ProvisioningScreen>(find.byType(ProvisioningScreen))
          .onConfigured!(name, 'PhotoFrame - 1A2B3');
      Navigator.of(tester.element(find.byType(ProvisioningScreen))).pop();
      // The spinner never settles
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    const hall = Device(name: 'Hall', host: 'hall.local');
    final info = SystemInfo.fromJson({
      'device_name': 'Hall',
      'device_id': 'aabbccd1a2b3',
      'bt_wake': {'mode': 'link', 'name': 'Frame 1A2B3'},
    });

    testWidgets('shows as starting, then is saved with how to wake it', (
      tester,
    ) async {
      await setUpFrame(tester, 'Hall');
      expect(discovery.awaited, [('Hall', 'PhotoFrame - 1A2B3')]);
      expect(discovery.searches, 1);
      expect(find.text('Hall'), findsOneWidget);
      expect(find.textContaining('Joining your WiFi'), findsOneWidget);

      discovery.announce(hall);
      discovery.frameUp.complete((device: hall, info: info));
      await tester.pumpAndSettle();
      expect(find.textContaining('Joining your WiFi'), findsNothing);
      // On the wall, not among those found nearby
      expect(find.widgetWithText(FrameTile, 'Hall'), findsOneWidget);
      expect(find.text('hall.local'), findsNothing);
      final kept = (await SavedDevices.load()).single;
      expect((kept.name, kept.id), ('Hall', 'aabbccd1a2b3'));
      expect(
        await SavedDevices.hasWakeAssociation(hall, 'aabbccd1a2b3'),
        isTrue,
      );
    });

    testWidgets('leads to one question about a PhotoFrame server', (
      tester,
    ) async {
      const question = 'Do you have a PhotoFrame server?';
      final fake = FakeServer()
        ..frames = [
          {'id': 5, 'name': 'Den', 'host': 'den.local'},
        ];
      server = ServerProvider(client: fake.client, now: () => fake.now);
      await setUpFrame(tester, 'Hall');
      expect(find.text(question), findsNothing);
      discovery.frameUp.complete((device: hall, info: info));
      await tester.pumpAndSettle();
      expect(find.text(question), findsOneWidget);
      expect(await server!.shouldAsk(), isFalse);
      await tapAndSettle(tester, find.text('Connect'));
      expect(find.byType(ServerScreen), findsOneWidget);
      for (final (label, text) in [
        ('Server address', 'nas.local'),
        ('Username', 'admin'),
        ('Password', 'pw'),
      ]) {
        await tester.enterText(find.widgetWithText(TextField, label), text);
      }
      await tapAndSettle(tester, find.widgetWithText(FilledButton, 'Sign in'));
      await tapAndSettle(tester, find.text('Add to app'));
      await tester.pageBack();
      await tester.pumpAndSettle();
      // Hangs there at once
      expect(find.widgetWithText(FrameTile, 'Den'), findsOneWidget);
      expect(find.text('On your server'), findsNothing);
    });

    testWidgets('does not ask about a server it is connected to', (
      tester,
    ) async {
      server = ServerProvider(client: FakeServer().client);
      await server!.connect('nas.local', 'admin', 'pw');
      await setUpFrame(tester, 'Hall');
      discovery.frameUp.complete((device: hall, info: info));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('that was saved before keeps its password', (tester) async {
      saved([hall], passwords: {'frame_password:hall.local:80': 'secret'});
      await setUpFrame(tester, 'Hall');
      discovery.frameUp.complete((device: hall, info: info));
      await tester.pumpAndSettle();
      expect((await SavedDevices.load()).single.password, 'secret');
    });

    testWidgets('hidden by a password is only listed as discovered', (
      tester,
    ) async {
      await setUpFrame(tester, 'Hall');
      discovery.announce(hall);
      discovery.frameUp.complete((device: hall, info: null));
      await tester.pumpAndSettle();
      expect(await SavedDevices.load(), isEmpty);
      expect(find.text('hall.local'), findsOneWidget);
    });

    testWidgets('that stays away is reported', (tester) async {
      await setUpFrame(tester, 'Hall');
      discovery.frameUp.complete(null);
      await tester.pumpAndSettle();
      expect(find.textContaining('Hall is not online yet'), findsOneWidget);
      expect(find.text('No frames here yet'), findsOneWidget);
      expect(discovery.searches, 2);
    });

    testWidgets('again under the same name is not ended by the first wait', (
      tester,
    ) async {
      await setUpFrame(tester, 'Hall');
      final first = discovery.frameUp;
      await tester.tap(find.byTooltip('Set up a frame'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      tester
          .widget<ProvisioningScreen>(find.byType(ProvisioningScreen))
          .onConfigured!('Hall', 'PhotoFrame - 1A2B3');
      Navigator.of(tester.element(find.byType(ProvisioningScreen))).pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      first.complete(null);
      await tester.pump();
      expect(find.textContaining('Joining your WiFi'), findsOneWidget);
      expect(find.textContaining('not online yet'), findsNothing);
      discovery.frameUp.complete((device: hall, info: info));
      await tester.pumpAndSettle();
      expect(find.textContaining('Joining your WiFi'), findsNothing);
    });

    testWidgets('keeping a name the app does not know is only searched for', (
      tester,
    ) async {
      await setUpFrame(tester, '');
      expect(discovery.awaited, isEmpty);
      expect(discovery.searches, 1);
    });
  });

  group('a frame that is set up but not saved, found over Bluetooth', () {
    late FakeBle ble;
    const ssid = 'PhotoFrame - 1A2B3';
    const hall = Device(name: 'Hall', host: 'frame', id: 'aabbccd1a2b3');
    const asleep = 'Asleep, tap to wake';

    setUp(() {
      ble = FakeBle()
        ..granted = true
        ..named = {'radio-1': 'Frame 1A2B3'};
      UniversalBle.setInstance(ble);
    });
    tearDown(() => UniversalBle.setInstance(FakeBle()));

    // Long enough for a search or a wake to end; the scan's stream only
    // cancels in real time
    Future<void> search(WidgetTester tester) async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() async {});
        await tester.pump(const Duration(seconds: 1));
      }
    }

    testWidgets('is listed, woken, opened and saved', (tester) async {
      ble.onPress = (_) => discovery.awake[ssid] = hall;
      await open(tester);
      expect(find.text('Frame 1A2B3'), findsOneWidget);
      expect(find.text(asleep), findsOneWidget);

      await tester.tap(find.text('Frame 1A2B3'));
      await search(tester);
      expect(ble.calls.where((c) => c.endsWith(' 1')), hasLength(1));
      expect(ble.calls, contains('connect radio-1'));
      // The search gave way before the wake
      expect(
        ble.calls.indexOf('stop'),
        lessThan(ble.calls.indexOf('connect radio-1')),
      );
      expect((await SavedDevices.load()).single.host, 'frame');
    });

    testWidgets('gets no signal when it is up already', (tester) async {
      await open(tester);
      discovery.awake[ssid] = hall;
      await tester.tap(find.text('Frame 1A2B3'));
      await search(tester);
      expect(ble.calls.where((c) => c.startsWith('connect')), isEmpty);
      expect((await SavedDevices.load()).single.host, 'frame');
    });

    testWidgets('is listed once when WiFi finds it too, and woken if it has '
        'gone to sleep', (tester) async {
      discovery.found = [hall];
      ble.onPress = (_) => discovery.awake[ssid] = hall;
      await open(tester);
      expect(find.text('Hall'), findsOneWidget);
      expect(find.text('Frame 1A2B3'), findsNothing);
      await tester.tap(find.text('Hall'));
      await search(tester);
      expect(ble.calls, contains('connect radio-1'));
      expect((await SavedDevices.load()).single.host, 'frame');
    });

    testWidgets('is not listed when it is saved', (tester) async {
      saved([const Device(name: 'Hall', host: 'frame')]);
      await SavedDevices.cacheWakeRadio(hall, 'aabbccd1a2b3', (
        mac: null,
        name: 'Frame 1A2B3',
        mode: WakeMode.pulse,
      ));
      await open(tester);
      expect(find.text('Frame 1A2B3'), findsNothing);
      await search(tester);
    });

    testWidgets('that this phone just missed is woken by the server at once', (
      tester,
    ) async {
      saved([const Device(name: 'Hall', host: 'frame', id: 'aabbccd1a2b3')]);
      await SavedDevices.cacheWakeRadio(hall, 'aabbccd1a2b3', (
        mac: null,
        name: 'Frame 1A2B3',
        mode: WakeMode.pulse,
      ));
      ble.named = {};
      final fake = FakeServer()
        ..frames = [
          {
            'id': 4,
            'name': 'Hall',
            'host': 'frame',
            'frame_id': 'aabbccd1a2b3',
            'bt_wake_ready': true,
          },
        ];
      fake.onWake = () => discovery.online = {'frame'};
      final signedIn = server = ServerProvider(
        client: fake.client,
        now: () => fake.now,
      );
      await signedIn.connect('nas.local', 'admin', 'pw');
      await open(tester);
      await search(tester);
      expect(ble.calls.where((c) => c == 'scan'), hasLength(1));
      await tester.tap(find.text('Hall'));
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(() async {});
        await tester.pump(const Duration(milliseconds: 250));
      }
      expect(fake.calls, contains('POST /api/devices/4/wake'));
      expect(ble.calls.where((c) => c == 'scan'), hasLength(1));
      await search(tester);
    });

    // Added from the server while it slept, it never told how to wake it
    testWidgets('makes a saved frame one that can be woken', (tester) async {
      saved([const Device(name: 'Hall', host: 'frame', id: 'aabbccd1a2b3')]);
      ble.onPress = (_) => discovery.online = {'frame'};
      await open(tester);
      expect(find.text(asleep), findsOneWidget);
      await tester.tap(find.text('Hall'));
      await search(tester);
      expect(ble.calls, contains('connect radio-1'));
    });

    group('out of range, a saved frame', () {
      late FakeServer fake;

      Future<void> openWith(
        WidgetTester tester,
        Map<String, Object?> frame,
      ) async {
        saved([const Device(name: 'Hall', host: 'frame', id: 'aabbccd1a2b3')]);
        ble.named = {};
        fake = FakeServer()
          ..frames = [
            {
              'id': 4,
              'name': 'Hall',
              'host': 'frame',
              'frame_id': 'aabbccd1a2b3',
              'bt_wake_ready': true,
              ...frame,
            },
          ]
          ..onWake = () => discovery.online = {'frame'};
        final signedIn = server = ServerProvider(
          client: fake.client,
          now: () => fake.now,
        );
        await signedIn.connect('nas.local', 'admin', 'pw');
        await open(tester);
      }

      Future<WakeTarget?> kept() async =>
          SavedDevices.wakeTarget(await SharedPreferences.getInstance(), hall);

      testWidgets('can be woken by the server, while that says so', (
        tester,
      ) async {
        await openWith(tester, {});
        expect(find.text(asleep), findsOneWidget);
        // Only the frame itself tells what is saved
        expect(await kept(), isNull);
        await tester.tap(find.text('Hall'));
        await search(tester);
        expect(fake.calls, contains('POST /api/devices/4/wake'));
        expect(ble.calls.where((c) => c.startsWith('connect')), isEmpty);
      });

      testWidgets('has no radio to pick when the server gives up', (
        tester,
      ) async {
        await openWith(tester, {});
        fake.frames.single['bt_wake_ready'] = false;
        await tester.tap(find.text('Hall'));
        await search(tester);
        expect(find.textContaining('can no longer wake'), findsOneWidget);
        expect(find.text('Scan nearby'), findsNothing);
        await tapAndSettle(tester, find.text('Cancel'));
      });

      testWidgets('is not taken for another of its name', (tester) async {
        await openWith(tester, {'host': 'other', 'frame_id': 'ffbbccd4d5e6'});
        expect(find.text(asleep), findsNothing);
        await search(tester);
      });
    });

    testWidgets('is not listed when it is saved by its hotspot', (
      tester,
    ) async {
      saved([
        const Device(name: 'Hall', host: kHotspotHost, hotspotSsid: ssid),
      ]);
      await open(tester);
      expect(find.text('Hall'), findsOneWidget);
      expect(find.text('Frame 1A2B3'), findsNothing);
      await search(tester);
    });

    testWidgets('tapped twice opens once', (tester) async {
      ble.onPress = (_) => discovery.awake[ssid] = hall;
      await open(tester);
      // While the search is still ending
      await tester.tap(find.text('Frame 1A2B3'));
      await tester.tap(find.text('Frame 1A2B3'));
      await search(tester);
      expect(ble.calls.where((c) => c.startsWith('connect')), hasLength(1));
    });

    testWidgets('is not searched for unasked without permission', (
      tester,
    ) async {
      ble.granted = ble.permission = false;
      await open(tester);
      expect(ble.calls, isEmpty);
      await tapAndSettle(tester, find.text('Find sleeping frames'));
      expect(ble.calls, ['permissions']);
      expect(find.textContaining('Allow Bluetooth access'), findsOneWidget);

      ble.permission = true;
      await tapAndSettle(tester, find.text('Find sleeping frames'));
      expect(find.text('Frame 1A2B3'), findsOneWidget);
      await search(tester);
    });

    testWidgets('disappears once out of range, and other radios are ignored', (
      tester,
    ) async {
      ble.named['radio-2'] = 'PF-4D5E6';
      await open(tester);
      expect(find.text('PF-4D5E6'), findsNothing);
      await search(tester);
      expect(find.text('Frame 1A2B3'), findsOneWidget);
      ble.named = {};
      await tapAndSettle(tester, find.text('Find sleeping frames'));
      await search(tester);
      expect(find.text('Frame 1A2B3'), findsNothing);
    });
  });

  testWidgets('returning to the app searches again', (tester) async {
    await open(tester);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
    expect(discovery.searches, 1);
  });

  testWidgets('leaving the screen stops discovery', (tester) async {
    await open(tester);
    await tester.pumpWidget(const SizedBox());
    expect(discovery.disposed, isTrue);
  });
}
