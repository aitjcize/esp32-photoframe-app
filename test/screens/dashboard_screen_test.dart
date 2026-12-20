import 'dart:async';

import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/screens/dashboard_screen.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_frame.dart';
import '../support/harness.dart';

void main() {
  late FakeFrame frame;

  setUp(() {
    resetStorage();
    frame = FakeFrame(deviceName: 'Living room');
  });

  Future<DeviceProvider> open(WidgetTester tester) async {
    final provider = await connectedProvider(
      frame,
      device: const Device(name: 'frame', host: 'frame'),
    );
    // Wide enough for the longest info row in the test font, whose glyphs
    // are all em-square.
    await pumpScreen(
      tester,
      provider,
      const DashboardScreen(),
      size: const Size(800, 900),
    );
    await tester.pumpAndSettle();
    return provider;
  }

  /// The value shown next to [label] in an info row.
  String row(WidgetTester tester, String label) {
    final r = tester.widget<Row>(
      find.ancestor(of: find.text(label), matching: find.byType(Row)).first,
    );
    return (r.children.last as Text).data!;
  }

  testWidgets('shows the frame, its storage and its status', (tester) async {
    await open(tester);
    expect(find.text('Living room'), findsNWidgets(2)); // title and Name row
    expect(row(tester, 'Board'), 'reTerminal E1002');
    expect(row(tester, 'Firmware'), 'v2.21.0');
    expect(row(tester, 'Display'), '800 x 480');
    expect(row(tester, 'Storage'), '1024 / 4096 KB');
    // The frame reports millivolts.
    expect(row(tester, 'Battery'), '80% (3.90V)');
    expect(find.text('Currently displaying'), findsOneWidget);
    // The current image is fetched with the frame's credentials.
    expect(imageLoads.loads.single.$1, contains('filepath=Default%2Fa.epdgz'));
    await tester.scrollUntilVisible(find.text('Deep Sleep'), 200);
    expect(row(tester, 'Auto Rotate'), 'On');
    expect(row(tester, 'Schedule'), 'Rotate every 12 hours, every day');
    expect(row(tester, 'Source'), 'Storage');
    expect(row(tester, 'Deep Sleep'), 'Enabled');
  });

  testWidgets('a charging battery and URL source say so', (tester) async {
    frame.battery!['charging'] = true;
    frame.config
      ..['rotation_mode'] = 'url'
      ..['auto_rotate'] = false
      ..['deep_sleep_enabled'] = false;
    await open(tester);
    expect(row(tester, 'Battery'), endsWith(' - Charging'));
    await tester.scrollUntilVisible(find.text('Deep Sleep'), 200);
    expect(row(tester, 'Source'), 'URL');
    expect(row(tester, 'Auto Rotate'), 'Off');
    expect(row(tester, 'Deep Sleep'), 'Disabled');
  });

  testWidgets('every schedule\'s source is listed', (tester) async {
    frame.config['rotate_schedules'] = [
      {
        'id': '00000000',
        'cron': ['0 8 *'],
        'source': 'url',
      },
      {
        'id': '00000001',
        'cron': ['0 9 *'],
        'source': 'storage',
      },
    ];
    await open(tester);
    await tester.scrollUntilVisible(find.text('Deep Sleep'), 200);
    expect(row(tester, 'Source'), 'Storage, URL');
  });

  testWidgets('no battery, no battery row; no image, no image card', (
    tester,
  ) async {
    frame.battery = null;
    frame.currentImage = '';
    await open(tester);
    expect(find.text('Battery'), findsNothing);
    expect(find.text('Currently displaying'), findsNothing);
  });

  testWidgets('the saved device takes the frame\'s own name', (tester) async {
    await open(tester);
    expect((await SavedDevices.load()).single.name, 'Living room');
  });

  testWidgets('Next Image rotates the frame', (tester) async {
    final provider = await open(tester);
    await tester.tap(find.text('Next Image'));
    await tester.pumpAndSettle();
    expect(frame.requestsTo('POST', '/api/rotate'), hasLength(1));
    expect(provider.currentImage, 'Default/b.epdgz');
  });

  testWidgets('refresh reloads from the frame', (tester) async {
    await open(tester);
    frame.systemInfo['version'] = 'v3.0.0';
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pumpAndSettle();
    expect(row(tester, 'Firmware'), 'v3.0.0');
  });

  for (final (label, route) in [
    ('Gallery', '/gallery'),
    ('Settings', '/settings'),
  ]) {
    testWidgets('the $label tab opens $route', (tester) async {
      await open(tester);
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
      expect(find.text(routeMarker(route)), findsOneWidget);
    });
  }

  testWidgets('the Gallery button opens the gallery', (tester) async {
    await open(tester);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Gallery'));
    await tester.pumpAndSettle();
    expect(find.text(routeMarker('/gallery')), findsOneWidget);
  });

  testWidgets('back disconnects and returns to the device list', (
    tester,
  ) async {
    final provider = await open(tester);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(provider.device, isNull);
    expect(find.text(routeMarker('/devices')), findsOneWidget);
  });

  group('a frame that does not answer', () {
    Future<DeviceProvider> openUnreachable(WidgetTester tester) async {
      frame.unreachable = true;
      final provider = providerFor(frame);
      await expectLater(
        provider.connectToDevice(frameDevice),
        throwsA(anything),
      );
      await pumpScreen(
        tester,
        provider,
        const DashboardScreen(),
        size: const Size(800, 900),
      );
      await tester.pumpAndSettle();
      return provider;
    }

    testWidgets('shows the failure with a retry', (tester) async {
      await openUnreachable(tester);
      expect(find.text('Connection failed'), findsOneWidget);
      expect(find.textContaining('connection refused'), findsOneWidget);

      frame.unreachable = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Connection failed'), findsNothing);
      expect(row(tester, 'Firmware'), 'v2.21.0');
    });

    testWidgets('back from the failure returns to the list', (tester) async {
      final provider = await openUnreachable(tester);
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(provider.device, isNull);
      expect(find.text(routeMarker('/devices')), findsOneWidget);
    });

    testWidgets('shows a spinner while loading', (tester) async {
      final provider = providerFor(frame);
      final answer = Completer<void>();
      frame.gate = answer.future;
      provider.connectToDevice(frameDevice).ignore();
      await pumpScreen(
        tester,
        provider,
        const DashboardScreen(),
        size: const Size(800, 900),
      );
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      answer.complete();
      await tester.pumpAndSettle();
      expect(find.text('Currently displaying'), findsOneWidget);
    });
  });
}
