import 'package:esp32_photoframe_app/screens/app_settings_screen.dart';
import 'package:esp32_photoframe_app/services/frame_details.dart';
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

  testWidgets('sets what the list says of each frame', (tester) async {
    Future<void> openPage() async {
      await pumpScreen(
        tester,
        providerFor(FakeFrame()),
        AppSettingsScreen(key: UniqueKey(), bottomBar: const SizedBox()),
      );
      await tester.pumpAndSettle();
    }

    bool isOn(String title) => tester
        .widget<SwitchListTile>(find.widgetWithText(SwitchListTile, title))
        .value;

    await openPage();
    expect(isOn('Battery level'), isTrue);
    expect(isOn('Firmware version'), isTrue);
    await scrollToAndTap(tester, find.text('Firmware version'));
    expect(isOn('Firmware version'), isFalse);
    expect(await FrameDetail.shown(), {FrameDetail.battery});

    await openPage();
    expect(isOn('Battery level'), isTrue);
    expect(isOn('Firmware version'), isFalse);
    await scrollToAndTap(tester, find.text('Firmware version'));
    expect(await FrameDetail.shown(), FrameDetail.values.toSet());
  });

  testWidgets('says where the project is without a browser', (tester) async {
    browser.opens = false;
    await tapStar(tester);
    expect(find.text('See $project'), findsOneWidget);
  });
}
