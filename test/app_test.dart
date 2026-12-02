import 'package:esp32_photoframe_app/main.dart';
import 'package:esp32_photoframe_app/screens/devices_screen.dart';
import 'package:esp32_photoframe_app/screens/splash_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_discovery.dart';
import 'support/harness.dart';

void main() {
  setUp(resetStorage);

  testWidgets('the splash screen hands over to the device list', (
    tester,
  ) async {
    final discovery = FakeDiscovery();
    await tester.pumpWidget(
      PhotoFrameApp(router: buildRouter(createDiscovery: () => discovery)),
    );
    expect(find.byType(SplashScreen), findsOneWidget);
    expect(
      find.text('Companion app for the ESP32 PhotoFrame Project'),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(DevicesScreen), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.byType(DevicesScreen), findsOneWidget);
    expect(discovery.scans, 1);
  });

  testWidgets('routes can start past the splash screen', (tester) async {
    await tester.pumpWidget(
      PhotoFrameApp(
        router: buildRouter(
          initialLocation: '/devices',
          createDiscovery: FakeDiscovery.new,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('ESP32 PhotoFrame'), findsOneWidget);
    expect(find.text('No new devices found.'), findsOneWidget);
  });

  testWidgets('the app follows the system dark mode', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpWidget(
      PhotoFrameApp(
        router: buildRouter(
          initialLocation: '/devices',
          createDiscovery: FakeDiscovery.new,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(DevicesScreen));
    expect(Theme.of(context).brightness, Brightness.dark);
  });
}
