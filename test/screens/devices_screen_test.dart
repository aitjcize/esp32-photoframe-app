import 'dart:async';
import 'dart:convert';

import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/screens/devices_screen.dart';
import 'package:esp32_photoframe_app/screens/provisioning_screen.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_discovery.dart';
import '../support/fake_frame.dart';
import '../support/harness.dart';

void main() {
  late FakeFrame frame;
  late FakeDiscovery discovery;
  late DeviceProvider provider;

  const discovered = Device(name: 'Frame', host: 'frame');

  setUp(() {
    resetStorage();
    frame = FakeFrame(deviceName: 'Living room');
    discovery = FakeDiscovery();
  });

  /// Saved frames, as an earlier session left them.
  void saved(List<Device> devices, {Map<String, String> passwords = const {}}) {
    resetStorage({
      'saved_devices': [for (final d in devices) jsonEncode(d.toJson())],
    });
    FlutterSecureStorage.setMockInitialValues(passwords);
  }

  Future<void> open(WidgetTester tester) async {
    provider = providerFor(frame);
    await pumpScreen(
      tester,
      provider,
      DevicesScreen(createDiscovery: () => discovery),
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
    expect(find.text('No new devices found.'), findsOneWidget);
    expect(find.text('Enter IP address manually'), findsOneWidget);
    expect(find.text('Devices'), findsNothing);
  });

  testWidgets('lists discovered frames that are not saved yet', (tester) async {
    saved([const Device(name: 'Study', host: 'study.local')]);
    discovery.found = [
      const Device(name: 'Study', host: 'study.local'),
      const Device(name: 'Hall', host: 'hall.local', port: 8080),
    ];
    discovery.online = {'study.local'};
    await open(tester);
    expect(find.text('Devices'), findsOneWidget);
    expect(find.text('Study'), findsOneWidget); // once: saved, not repeated
    expect(find.text('hall.local:8080'), findsOneWidget);
    // The saved frame answered the online check.
    expect(tester.widget<Icon>(find.byIcon(Icons.wifi)).color, Colors.green);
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
    expect(find.byIcon(Icons.wifi_off), findsOneWidget);
  });

  testWidgets('tapping a found frame connects, saves it under its own name '
      'and opens the gallery', (tester) async {
    discovery.found = [discovered];
    await open(tester);
    final answer = Completer<void>();
    frame.gate = answer.future;
    await tester.tap(find.text('Frame'));
    await tester.pump();
    expect(find.text('Connecting...'), findsOneWidget);
    answer.complete();
    await tester.pumpAndSettle();
    expect(find.text(routeMarker('/gallery')), findsOneWidget);
    expect(provider.isConnected, isTrue);
    final saved = await SavedDevices.load();
    expect(saved.single.name, 'Living room');
    expect(saved.single.host, 'frame');
  });

  testWidgets('a frame with no name keeps the advertised one', (tester) async {
    frame.systemInfo['device_name'] = '';
    discovery.found = [discovered];
    await open(tester);
    await tapAndSettle(tester, find.text('Frame'));
    expect((await SavedDevices.load()).single.name, 'Frame');
  });

  testWidgets('an unreachable frame says so and stays', (tester) async {
    frame.unreachable = true;
    discovery.found = [discovered];
    await open(tester);
    await tapAndSettle(tester, find.text('Frame'));
    expect(find.text('Device is offline or unreachable'), findsOneWidget);
    expect(find.text('Connecting...'), findsNothing);
    expect(provider.device, isNull);
    expect(await SavedDevices.load(), isEmpty);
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
      expect(find.text('Password Required'), findsOneWidget);
      expect(find.textContaining('Frame is password-protected'), findsOne);
      await tester.enterText(find.byType(TextField), 'pw');
      await tapAndSettle(tester, find.text('Connect'));
      expect(find.text(routeMarker('/gallery')), findsOneWidget);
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
      expect(find.text(routeMarker('/gallery')), findsOneWidget);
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
      expect(find.text('Password Required'), findsNothing);
      expect(find.text(routeMarker('/gallery')), findsOneWidget);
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
      await tapAndSettle(tester, find.text('Enter IP address manually'));
      await tester.enterText(find.byType(TextField), ' frame ');
      await tapAndSettle(tester, find.text('Connect'));
      expect(find.text('Password Required'), findsNothing);
      expect(provider.device!.password, 'pw');
    });
  });

  testWidgets('manual entry connects to the typed address', (tester) async {
    await open(tester);
    await tapAndSettle(tester, find.text('Enter IP address manually'));
    expect(find.text('Manual Connection'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'frame');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text(routeMarker('/gallery')), findsOneWidget);
    expect(provider.device!.host, 'frame');
  });

  testWidgets('manual entry with nothing typed does nothing', (tester) async {
    await open(tester);
    await tapAndSettle(tester, find.text('Enter IP address manually'));
    await tapAndSettle(tester, find.text('Connect'));
    expect(frame.requests, isEmpty);
    await tapAndSettle(tester, find.text('Enter IP address manually'));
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
    await tapAndSettle(tester, find.byTooltip('Remove').first);
    expect(find.text('Study'), findsNothing);
    expect(find.text('Hall'), findsOneWidget);
    expect((await SavedDevices.load()).map((d) => d.host), ['hall.local']);
    // The online check now covers what is left.
    expect(discovery.onlineChecks.last.map((d) => d.host), ['hall.local']);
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
    await tapAndSettle(tester, find.byTooltip('Set up new device'));
    expect(find.byType(ProvisioningScreen), findsOneWidget);
  });

  testWidgets('leaving the screen stops discovery', (tester) async {
    await open(tester);
    await tester.pumpWidget(const SizedBox());
    expect(discovery.disposed, isTrue);
  });
}
