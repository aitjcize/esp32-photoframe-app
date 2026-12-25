import 'dart:async';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/main.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/bluetooth_wake_dialog.dart';
import 'package:esp32_photoframe_app/screens/frame_screen.dart';
import 'package:esp32_photoframe_app/screens/gallery_screen.dart';
import 'package:esp32_photoframe_app/screens/provisioning_screen.dart';
import 'package:esp32_photoframe_app/screens/settings_screen.dart';
import 'package:esp32_photoframe_app/services/frame_pictures.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:esp32_photoframe_app/widgets/frame_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:universal_ble/universal_ble.dart';

import '../support/fake_ble.dart';
import '../support/fake_discovery.dart';
import '../support/fake_frame.dart';
import '../support/harness.dart';

/// The list of frames and an open frame, under the app's own routes.
void main() {
  late FakeFrame frame;
  late DeviceProvider provider;
  late List<FakeDiscovery> searches;
  late Map<String, FutureOr<Uint8List>> pictures;

  setUp(() {
    resetStorage();
    frame = FakeFrame(deviceName: 'Study');
    searches = [];
    pictures = {};
  });

  Future<void> openList(WidgetTester tester) async {
    await SavedDevices.save([frameDevice]);
    provider = providerFor(frame);
    // For its size and image cache
    await pumpScreen(tester, provider, const SizedBox());
    await tester.pumpWidget(const SizedBox());
    provider = providerFor(frame);
    final router = buildRouter(
      createDiscovery: () {
        searches.add(
          FakeDiscovery(online: {'frame'})..pictures.addAll(pictures),
        );
        return searches.last;
      },
    );
    provider.wakePrompt = wakePromptOn(router.routerDelegate.navigatorKey);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<DeviceProvider>(create: (_) => provider),
          ChangeNotifierProvider(create: (_) => ServerProvider()),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  /// Setup scans for hotspots straight away; the phone here cannot.
  void mockWifiScan(WidgetTester tester) {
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
  }

  Future<void> openFrame(WidgetTester tester) async {
    await openList(tester);
    await tap(tester, find.text('Study'));
    expect(find.byType(FrameScreen), findsOneWidget);
  }

  testWidgets('back leads to the list and disconnects', (tester) async {
    await openFrame(tester);
    expect(provider.device, isNotNull);
    // As Android's back button and gesture do
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // The frame stays filled in while it slides away
    expect(provider.device, isNotNull);
    await tester.pumpAndSettle();
    expect(find.byType(FrameScreen), findsNothing);
    expect(find.widgetWithText(AppBar, 'Frames'), findsOneWidget);
    expect(provider.device, isNull);
  });

  testWidgets('the list looks for no frames while one is open', (tester) async {
    await openFrame(tester);
    expect(searches, hasLength(1));
    expect(searches.single.disposed, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(searches.single.searches, 0);

    await tap(tester, find.byType(BackButton));
    expect(searches, hasLength(2));
    expect(searches.last.onlineChecks.last, [frameDevice]);
    expect(find.text('Online'), findsOneWidget);
  });

  testWidgets('a frame can be opened again right after', (tester) async {
    await openFrame(tester);
    await tester.tap(find.byType(BackButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // Not by a tap, which the picture on its way back would catch
    tester.widget<FrameTile>(find.byType(FrameTile)).onTap!();
    await tester.pumpAndSettle();
    expect(find.byType(FrameScreen), findsOneWidget);
    expect(provider.isConnected, isTrue);
  });

  testWidgets('the gallery keeps its place while the settings show', (
    tester,
  ) async {
    await openFrame(tester);
    await tap(tester, find.text('Trips'));
    expect(find.byType(SettingsScreen, skipOffstage: false), findsNothing);
    await tap(tester, find.text('Settings'));
    expect(find.byType(SettingsScreen), findsOneWidget);
    await tap(tester, find.text('Gallery'));
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Trips'))
          .selected,
      isTrue,
    );
  });

  testWidgets('putting the frame to sleep closes it with its settings', (
    tester,
  ) async {
    await openFrame(tester);
    await tap(tester, find.text('Settings'));
    await openSettingsPage(tester, 'Power');
    await tap(tester, find.text('Put the frame to sleep'));
    await tap(tester, find.widgetWithText(FilledButton, 'Sleep'));
    expect(find.widgetWithText(AppBar, 'Frames'), findsOneWidget);
    expect(find.byType(FrameScreen, skipOffstage: false), findsNothing);
  });

  testWidgets('a frame that restarts for an update keeps the settings open', (
    tester,
  ) async {
    await openFrame(tester);
    await tap(tester, find.text('Settings'));
    frame.unreachable = true;
    for (var i = 0; i < 70; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(provider.deviceOffline, isTrue);
    expect(find.byType(FrameScreen), findsOneWidget);
    // Back in the gallery it leads to the list, as ever
    await tester.tap(find.text('Gallery'));
    await tester.pumpAndSettle();
    expect(find.byType(FrameScreen), findsNothing);
    expect(find.text('The frame went offline'), findsOneWidget);
  });

  testWidgets('settings wake a frame that slept before it told them', (
    tester,
  ) async {
    final ble = FakeBle()..onPress = (_) => frame.unreachable = false;
    UniversalBle.setInstance(ble);
    frame.systemInfo.addAll(fakeRadioInfo);
    frame.failures['GET /api/config'] = 500;
    await openFrame(tester);
    expect(provider.config, isNull);
    frame.failures.clear();
    frame.unreachable = true;
    await tester.tap(find.text('Settings'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(provider.config, isNotNull);
  });

  testWidgets('back ends a selection first', (tester) async {
    await openFrame(tester);
    await tester.longPress(
      find
          .descendant(
            of: find.byType(SliverGrid),
            matching: find.byType(GestureDetector),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsNothing);
    expect(find.byType(FrameScreen), findsOneWidget);
  });

  testWidgets('removing a frame forgets its picture', (tester) async {
    await openFrame(tester);
    await tap(tester, find.byType(BackButton));
    expect(await FramePictures.load(frameDevice), isNotNull);
    await tap(tester, find.byTooltip('Options for Study'));
    await tap(tester, find.text('Remove from this app'));
    expect(await FramePictures.load(frameDevice), isNull);
    expect(find.text('No frames here yet'), findsOneWidget);
  });

  testWidgets('a frame on its way out leaves alone what opened meanwhile', (
    tester,
  ) async {
    await openFrame(tester);
    final gallery = tester.element(find.byType(GalleryScreen));
    final navigator = Navigator.of(gallery);
    await tester.tap(find.byType(BackButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(builder: (_) => const Text('another page')),
      ),
    );
    await tester.pump();
    // As the gallery does when its frame goes offline
    leaveFrame(gallery);
    await tester.pumpAndSettle();
    expect(find.text('another page'), findsOneWidget);
    expect(provider.device, isNull);
  });

  testWidgets('setup waits until the frame left is let go', (tester) async {
    mockWifiScan(tester);
    await openFrame(tester);
    await tester.tap(find.byType(BackButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byTooltip('Set up a frame'));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (find.byType(ProvisioningScreen).evaluate().isNotEmpty) break;
    }
    expect(find.byType(ProvisioningScreen), findsOneWidget);
    expect(provider.device, isNull);
  });

  testWidgets('a frame online shows its picture', (tester) async {
    pictures['frame'] = tinyPng;
    await openList(tester);
    expect((await FramePictures.load(frameDevice))?.picture, tinyPng);
  });

  testWidgets('a frame reset and set up again starts without a picture', (
    tester,
  ) async {
    mockWifiScan(tester);
    pictures['frame'] = tinyPng;
    await openFrame(tester);
    // As a factory reset does, after which it shows nothing
    pictures.clear();
    await SavedDevices.removeDevice(frameDevice);
    await tap(tester, find.byType(BackButton));
    expect(find.byType(FrameTile), findsNothing);

    await tap(tester, find.byTooltip('Set up a frame'));
    await SavedDevices.addDevice(frameDevice);
    Navigator.of(tester.element(find.byType(ProvisioningScreen))).pop();
    await tester.pumpAndSettle();
    expect(tester.widget<FrameTile>(find.byType(FrameTile)).picture, isNull);
  });

  testWidgets('a late picture does not replace the one seen in the frame', (
    tester,
  ) async {
    final late = Completer<Uint8List>();
    pictures['frame'] = late.future;
    await openFrame(tester);
    late.complete(tinyPng);
    await tester.pumpAndSettle();
    expect(
      (await FramePictures.load(frameDevice))?.picture,
      FakeFrame.pictureOf(frame.currentImage),
    );
  });

  testWidgets('a late picture does not come back after its frame was removed', (
    tester,
  ) async {
    final late = Completer<Uint8List>();
    pictures['frame'] = late.future;
    await openList(tester);
    await tap(tester, find.byTooltip('Options for Study'));
    await tap(tester, find.text('Remove from this app'));
    late.complete(tinyPng);
    await tester.pumpAndSettle();
    expect(await FramePictures.load(frameDevice), isNull);
  });

  test('pictures of frames on one address are told apart', () async {
    const one = Device(name: 'A', host: kHotspotHost, hotspotSsid: 'P - 1');
    const two = Device(name: 'B', host: kHotspotHost, hotspotSsid: 'P - 2');
    await FramePictures.save(one, tinyPng, at: DateTime.now());
    expect((await FramePictures.load(one))?.picture, tinyPng);
    expect(await FramePictures.load(two), isNull);
  });
}
