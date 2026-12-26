import 'package:esp32_photoframe_app/screens/app_settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import '../support/fake_browser.dart';
import '../support/fake_frame.dart';
import '../support/harness.dart';

void main() {
  const project = 'https://github.com/aitjcize/esp32-photoframe';
  late FakeBrowser browser;

  setUp(() {
    resetStorage();
    UrlLauncherPlatform.instance = browser = FakeBrowser();
  });

  Future<void> tapStar(WidgetTester tester) async {
    await pumpScreen(
      tester,
      providerFor(FakeFrame()),
      const AppSettingsScreen(bottomBar: SizedBox()),
    );
    await tester.pumpAndSettle();
    await scrollToAndTap(tester, find.text('Star on GitHub'));
  }

  testWidgets('leads to the project, to star it', (tester) async {
    await tapStar(tester);
    expect(browser.opened, [project]);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('says where the project is without a browser', (tester) async {
    browser.opens = false;
    await tapStar(tester);
    expect(find.text('See $project'), findsOneWidget);
  });
}
