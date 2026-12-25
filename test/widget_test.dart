import 'package:esp32_photoframe_app/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_discovery.dart';
import 'support/harness.dart';

void main() {
  testWidgets('the app opens on the frames', (tester) async {
    resetStorage();
    await tester.pumpWidget(
      PhotoFrameApp(router: buildRouter(createDiscovery: FakeDiscovery.new)),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Frames'), findsOneWidget);
    expect(find.text('No frames here yet'), findsOneWidget);
  });
}
