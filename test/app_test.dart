import 'package:esp32_photoframe_app/main.dart';
import 'package:esp32_photoframe_app/screens/devices_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_discovery.dart';
import 'support/harness.dart';

void main() {
  setUp(resetStorage);

  testWidgets('the app follows the system dark mode', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpWidget(
      PhotoFrameApp(router: buildRouter(createDiscovery: FakeDiscovery.new)),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(DevicesScreen));
    expect(Theme.of(context).brightness, Brightness.dark);
  });
}
